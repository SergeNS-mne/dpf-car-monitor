#!/usr/bin/env python3
"""Перехват Car Scanner → файл-кандидат профиля (02.12.2026).

Берёт запись сборщика (`captures/collector-*.jsonl`, см. `carscanner_collector.py`) или старый журнал
ELM327-emulator (`captures/emulator_carscanner_*.log`, строки «Handling: '22xxxx', header '7E0'») и делает
файл профиля в формате приложения (`ProbeCore/Sources/ProbeCore/Resources/Profiles/*.json`):
группы по блокам, все команды — кандидаты: без отметки `verified`, на экран приложение их не выводит.

Формулы и названия датчиков — из файла `--formulas` (JSON), который заполняется по снимкам экрана
Car Scanner в раундах сборщика:
    {"7E0 061F": {"name": "DPF Soot", "signals": [{"id": "sootG", "fmt": {"len": 16, "div": 655.36}}],
                  "source": "Car Scanner «Range Rover 2013-2016 V8 4.4 Diesel», раунды 1–3"}}
Команды без формулы попадают в профиль с пустым списком сигналов — их видно, но считать нечего.

Пример:
    python3 -I mac-lab/collector_to_profile.py captures/collector-l405-2013-448dt-….jsonl \\
        --id jlr-l405-2013-448dt --model L405 --from 2013 --to 2016 --engine 448DT \\
        --name-ru "Range Rover L405 2013–2016, дизель 448DT (4.4 V8)" \\
        --name-en "Range Rover L405 2013–2016, 448DT diesel (4.4 V8)" \\
        --carscanner "Range Rover 2013-2016 V8 4.4 Diesel" -o candidate.json

Только чтение: в профиль попадают лишь запросы `22xxxx` (чтение по номеру). Белый список приложения всё равно
проверяет каждую команду (тест `VehicleProfileTests`).
"""
import argparse
import collections
import json
import pathlib
import re
import sys

HANDLING = re.compile(r"Handling: '(22[0-9A-F]{4})[0-9A-F]?', header '([0-9A-F]{3,8})'")
GROUP_NAMES = {"7E0": "engine", "7E1": "gearbox", "710": "suspension", "751": "tyres"}


def read_requests(path: pathlib.Path) -> list[tuple[str, str]]:
    """Список (блок, команда 22xxxx) в порядке первого появления."""
    seen: dict[tuple[str, str], int] = {}
    counts = collections.Counter()
    text = path.read_text(encoding="utf-8", errors="replace")
    if path.suffix == ".jsonl":
        for line in text.splitlines():
            try:
                j = json.loads(line)
            except json.JSONDecodeError:
                continue
            if j.get("event") == "request" and str(j.get("cmd", "")).startswith("22"):
                key = (j["header"].upper(), j["cmd"][:6].upper())
                seen.setdefault(key, len(seen))
                counts[key] += 1
    else:
        for m in HANDLING.finditer(text):
            key = (m.group(2).upper(), m.group(1).upper())
            seen.setdefault(key, len(seen))
            counts[key] += 1
    return [k for k, _ in sorted(seen.items(), key=lambda x: x[1])], counts


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("capture")
    ap.add_argument("--id", required=True)
    ap.add_argument("--model", required=True)
    ap.add_argument("--from", dest="year_from", type=int, required=True)
    ap.add_argument("--to", dest="year_to", type=int, required=True)
    ap.add_argument("--engine", required=True)
    ap.add_argument("--name-ru", required=True)
    ap.add_argument("--name-en", required=True)
    ap.add_argument("--carscanner", default="", help="как профиль называется в Car Scanner")
    ap.add_argument("--formulas", help="JSON с формулами по снимкам Car Scanner")
    ap.add_argument("-o", "--out", required=True)
    args = ap.parse_args()

    reqs, counts = read_requests(pathlib.Path(args.capture))
    if not reqs:
        sys.exit("в перехвате нет запросов 22xxxx")
    formulas = json.loads(pathlib.Path(args.formulas).read_text(encoding="utf-8")) if args.formulas else {}

    groups: dict[str, dict] = {}
    for hdr, cmd in reqs:
        g = groups.setdefault(hdr, {"id": GROUP_NAMES.get(hdr, f"ecu_{hdr.lower()}"), "hdr": hdr, "commands": []})
        f = formulas.get(f"{hdr} {cmd[2:]}", {})
        c = {"cmd": cmd,
             "source": f.get("source") or f"Car Scanner «{args.carscanner}» (перехват {pathlib.Path(args.capture).name}), не проверено в машине",
             "signals": f.get("signals", [])}
        if f.get("name"):
            c["name"] = f["name"]
        g["commands"].append(c)

    profile = {
        "schema": 1,
        "id": args.id,
        "name": {"ru": args.name_ru, "en": args.name_en},
        "vehicles": [{"model": args.model, "from": args.year_from, "to": args.year_to}],
        "engines": [args.engine],
        "candidate": True,
        "carScannerProfile": args.carscanner,
        "groups": list(groups.values()),
    }
    pathlib.Path(args.out).write_text(json.dumps(profile, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    with_formula = sum(1 for g in groups.values() for c in g["commands"] if c["signals"])
    print(f"кандидат: {args.out}")
    print(f"  блоков {len(groups)}, команд {len(reqs)}, с формулой {with_formula}, без формулы {len(reqs) - with_formula}")
    for hdr, g in groups.items():
        print(f"  {hdr} ({g['id']}): " + " ".join(f"{c['cmd'][2:]}×{counts[(hdr, c['cmd'])]}" for c in g["commands"]))


if __name__ == "__main__":
    main()
