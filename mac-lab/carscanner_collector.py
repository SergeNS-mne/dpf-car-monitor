#!/usr/bin/env python3
"""Сборщик профиля из Car Scanner — без машины (02.12.2026).

Car Scanner на iPhone подключается по Wi-Fi к Mac вместо адаптера. Mac — эмулятор ELM327 (пакет
ELM327-emulator, сценарий `car`) с одной добавкой: на КАЖДЫЙ заводской запрос `22xxxx` к любому блоку
он отвечает своей «меткой» — порядковым номером кода (1, 2, 3…). По экрану Car Scanner видно, какой датчик
какой код спрашивает. Раунды меняют, в каком байте стоит метка и какие ещё байты заполнены, — по ним видна
формула датчика (что делает Car Scanner с байтами A, B, C…).

В машину ничего не отправляется: Mac отвечает сам, ни адаптера, ни машины нет.

Запуск (из обычного Терминала, из папки проекта):
    mac-lab/.emulator-venv/bin/python mac-lab/carscanner_collector.py --name l405-2013-448dt

Car Scanner: Настройки → Адаптер → Wi-Fi, адрес Mac в этой сети (печатается при запуске), порт 35000.

Раунды переключаются строкой в файле $TMPDIR/cs-collector.cmd (или командой `round N` из второго Терминала:
    echo "round 2" > "$TMPDIR/cs-collector.cmd"
Раунды (по 8 байт ответа, i — метка кода):
    1  A=i, остальное 0          — какой датчик какой код (формулы от A: A, A−40, A·100/255…)
    2  A=0, B=i                  — использует ли датчик второй байт и с каким весом (A·256+B)
    3  A=i+100, остальное 0      — сдвиг и масштаб: сравнить с раундом 1
    4  A=B=C=D=0, E=i … (C, D, E, F по очереди: раунды 4–7) — датчики на дальних байтах (поправки форсунок и т. п.)
В каждом раунде — снимки экрана Car Scanner со всеми датчиками профиля (по ним формулы восстанавливаются).

Запись: captures/collector-<имя>-<дата>.jsonl (вне git) — каждая строка: время, блок, запрос, метка, раунд, ответ.
Метки: captures/collector-<имя>-<дата>-labels.json — номер метки → блок и код.
Дальше: `python3 mac-lab/collector_to_profile.py <запись.jsonl> …` → файл-кандидат профиля.
"""
import argparse
import datetime
import json
import os
import pathlib
import socket
import subprocess
import sys
import threading
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
CAPTURES = ROOT / "captures"
CMD_FILE = pathlib.Path(os.environ.get("TMPDIR", "/tmp")) / "cs-collector.cmd"
LEN = 8

# Раунд → функция (метка) → байты ответа.
ROUNDS = {
    1: ("A=i", lambda i: [i] + [0] * (LEN - 1)),
    2: ("B=i", lambda i: [0, i] + [0] * (LEN - 2)),
    3: ("A=i+100", lambda i: [min(255, i + 100)] + [0] * (LEN - 1)),
    4: ("C=i", lambda i: [0, 0, i] + [0] * (LEN - 3)),
    5: ("D=i", lambda i: [0, 0, 0, i] + [0] * (LEN - 4)),
    6: ("E=i", lambda i: [0, 0, 0, 0, i] + [0] * (LEN - 5)),
    7: ("F=i", lambda i: [0, 0, 0, 0, 0, i] + [0] * (LEN - 6)),
}


class Collector:
    def __init__(self, name: str):
        stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
        CAPTURES.mkdir(exist_ok=True)
        self.capture = CAPTURES / f"collector-{name}-{stamp}.jsonl"
        self.labels_file = CAPTURES / f"collector-{name}-{stamp}-labels.json"
        self.labels: dict[tuple[str, str], int] = {}
        self.round = 1
        self.lock = threading.Lock()
        self.f = open(self.capture, "a", encoding="utf-8")
        self.write({"event": "start", "name": name, "round": self.round, "rounds": {k: v[0] for k, v in ROUNDS.items()}})

    def write(self, obj: dict) -> None:
        obj = {"ts": datetime.datetime.now().isoformat(timespec="milliseconds"), **obj}
        self.f.write(json.dumps(obj, ensure_ascii=False) + "\n")
        self.f.flush()

    def label(self, header: str, did: str) -> int:
        key = (header, did)
        with self.lock:
            if key not in self.labels:
                self.labels[key] = min(len(self.labels) + 1, 155)   # +100 в раунде 3 должно уложиться в байт
                self.labels_file.write_text(json.dumps(
                    {str(v): {"header": h, "did": d} for (h, d), v in sorted(self.labels.items(), key=lambda x: x[1])},
                    ensure_ascii=False, indent=1), encoding="utf-8")
                print(f"[сборщик] новый код: блок {header} · 22{did} → метка {self.labels[key]}")
            return self.labels[key]

    def answer(self, header: str, cmd: str) -> str:
        did = cmd[2:6]
        i = self.label(header, did)
        data = ROUNDS[self.round][1](i)
        self.write({"event": "request", "header": header, "cmd": cmd[:6], "label": i, "round": self.round,
                    "answer": "".join(f"{b:02X}" for b in data)})
        return "<pos_answer>" + " ".join(f"{b:02X}" for b in data) + "</pos_answer>"

    def set_round(self, n: int) -> None:
        if n not in ROUNDS:
            print(f"[сборщик] нет раунда {n}; есть: {', '.join(map(str, ROUNDS))}")
            return
        self.round = n
        self.write({"event": "round", "round": n, "pattern": ROUNDS[n][0]})
        print(f"[сборщик] раунд {n}: {ROUNDS[n][0]} — сделайте снимки экрана Car Scanner со всеми датчиками")

    def watch_cmd_file(self) -> None:
        while True:
            try:
                if CMD_FILE.exists():
                    text = CMD_FILE.read_text().strip().lower()
                    CMD_FILE.unlink()
                    if text.startswith("round"):
                        self.set_round(int(text.split()[1]))
            except Exception as e:   # битая команда — не валим эмулятор
                print(f"[сборщик] команда не понята: {e}")
            time.sleep(0.5)


def wifi_ip() -> str | None:
    """Адрес Mac в Wi-Fi-сети (en0/en1). Не «маршрут по умолчанию»: при включённом VPN он ведёт в туннель."""
    for iface in ("en0", "en1"):
        try:
            ip = subprocess.run(["ipconfig", "getifaddr", iface], capture_output=True, text=True, timeout=3).stdout.strip()
        except Exception:
            ip = ""
        if ip:
            return ip
    return None


def local_ip() -> str:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))   # документационный адрес, пакет не уходит — только узнать свой интерфейс
        return s.getsockname()[0]
    except OSError:
        return "?"
    finally:
        s.close()


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--name", required=True, help="короткое имя перехвата: l405-2013-448dt, l494-2016-306dt …")
    ap.add_argument("--port", default="35000")
    ap.add_argument("--ip", help="адрес Mac в Wi-Fi-сети (по умолчанию — en0/en1)")
    args = ap.parse_args()

    from elm import obd_message
    from elm.interpreter import main as elm_main

    col = Collector(args.name)

    def footer(emulator, cmd, pid, attrib):
        header = (emulator.counters.get("cmd_set_header") or "7E0").upper()
        return col.answer(header, cmd.upper())

    # Любой заводской запрос 22xxxx к любому блоку — метка (выше остальных записей сценария).
    obd_message.ObdMessage["car"]["COLLECTOR_MARK_22"] = {
        "Request": r"^22[0-9A-F]{4}" + obd_message.ELM_FOOTER,
        "Descr": "COLLECTOR MARK",
        "Priority": 1,
        "ResponseFooter": footer,
    }
    threading.Thread(target=col.watch_cmd_file, daemon=True).start()
    try:
        CMD_FILE.unlink()
    except FileNotFoundError:
        pass
    ip = args.ip or wifi_ip() or local_ip()
    print(f"Сборщик: Car Scanner → Настройки → Адаптер → Wi-Fi, адрес {ip}, порт {args.port}.")
    print("iPhone и Mac — в одной Wi-Fi-сети. Если macOS спросит про входящие подключения для Python — разрешить.")
    print(f"Запись: {col.capture}")
    print(f"Раунд 1: {ROUNDS[1][0]}. Сменить: echo \"round 2\" > \"{CMD_FILE}\"")
    # -i: слушать адрес Wi-Fi, иначе эмулятор доступен только самому Mac (127.0.0.1) и iPhone не подключится.
    sys.argv = [sys.argv[0], "-n", args.port, "-i", ip, "-s", "car"]
    elm_main()


if __name__ == "__main__":
    main()
