#!/usr/bin/env python3
"""Настоящие ответы «Состояния» из журналов приложения → список пар [команда, hex] для сверки профиля.

Запуск (из ios/DPFProbe):
    python3 -I scripts/profile_replay_pairs.py <папка с журналами> <выходной.json>
    PROFILE_REPLAY_JSON=<выходной.json> swift test --package-path ProbeCore --filter testRealResponsesFromOwnersLogs

Журналы (`*.jsonl`, `*.jsonl.gz`) — с телефона владельца, в git не попадают. Берутся события `poll` (главный экран: команда и `data_hex`) и `health_group`:
каждая команда группы записана сырыми байтами ответа (или `no_data` / `neg` / причиной отказа).
Печатает, сколько раз каждая команда ответила и не ответила — это же основание для отметки «проверено».
"""
import collections
import gzip
import json
import pathlib
import sys


def lines(path: pathlib.Path):
    opener = gzip.open if path.suffix == ".gz" else open
    with opener(path, "rt", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                continue


def main() -> None:
    src, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    pairs = set()
    answered = collections.Counter()
    failed = collections.Counter()
    files = sorted(list(src.rglob("*.jsonl")) + list(src.rglob("*.jsonl.gz")))
    for p in files:
        for j in lines(p):
            if j.get("event") == "poll" and j.get("ok") and isinstance(j.get("data_hex"), str) and j.get("cmd"):
                k = str(j["cmd"]).upper()
                pairs.add((k, j["data_hex"].upper()))
                answered[k] += 1
                continue
            if j.get("event") != "health_group":
                continue
            for k, v in j.items():
                if not (len(k) >= 4 and (k.startswith("22") or k.startswith("01"))):
                    continue
                if isinstance(v, str) and v and all(ch in "0123456789ABCDEFabcdef" for ch in v) and len(v) % 2 == 0:
                    pairs.add((k, v.upper()))
                    answered[k] += 1
                else:
                    failed[k] += 1
    out.write_text(json.dumps(sorted(pairs)), encoding="utf-8")
    print(f"файлов журналов: {len(files)}; разных пар команда/ответ: {len(pairs)}")
    for k in sorted(set(answered) | set(failed)):
        print(f"  {k}: ответов {answered[k]}, без ответа {failed[k]}")


if __name__ == "__main__":
    main()
