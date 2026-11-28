#!/usr/bin/env python3
"""Вернуть порядок ключей Localizable.xcstrings как в HEAD (Xcode при сборке их переставляет, и diff раздувается).

Новые ключи — в конце, удалённые из рабочей копии — убираются, значения — из рабочей копии.
Запуск из ios/DPFProbe: python3 scripts/xcstrings_keep_head_order.py [путь к каталогу]
"""
import collections
import json
import subprocess
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "DPFProbe/Localizable.xcstrings"
rel = subprocess.run(["git", "ls-files", "--full-name", path], capture_output=True, text=True).stdout.strip()
head = subprocess.run(["git", "show", f"HEAD:{rel}"], capture_output=True, text=True).stdout
if not head:
    sys.exit(f"нет {rel} в HEAD")
cur = json.loads(open(path, encoding="utf-8").read(), object_pairs_hook=collections.OrderedDict)
out = json.loads(head, object_pairs_hook=collections.OrderedDict)
S, C = out["strings"], cur["strings"]
for k in list(S):
    if k in C:
        S[k] = C[k]
    else:
        S.pop(k)
for k in C:
    if k not in S:
        S[k] = C[k]
for k in cur:
    if k != "strings":
        out[k] = cur[k]
text = json.dumps(out, ensure_ascii=False, indent=2, separators=(",", " : "))
if head.endswith("\n"):
    text += "\n"
open(path, "w", encoding="utf-8").write(text)
print(f"{path}: порядок ключей как в HEAD")
