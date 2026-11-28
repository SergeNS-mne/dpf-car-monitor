#!/usr/bin/env python3
"""Проверка двуязычия: у каждой строки интерфейса есть английский перевод.

Запуск из ios/DPFProbe:  python3 -I scripts/check_l10n.py
1. xcodebuild -exportLocalizations собирает из кода все строки интерфейса (как их видит Xcode);
2. каждая должна быть в Localizable.xcstrings приложения или виджета, с переводом en и ru;
3. %@ / %lld / %.0f в переводе — те же и в том же порядке, что в ключе.
Новую строку добавить в оба языка: ключ — русский текст, en — перевод, ru — тот же текст.
"""
import json
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CATALOGS = ["DPFProbe/Localizable.xcstrings", "DPFProbeWidget/Localizable.xcstrings"]
SPEC = re.compile(r"%(?:\d+\$)?(?:\.\d+)?(?:lld|ld|d|@|lf|f)")
NS = "{urn:oasis:names:tc:xliff:document:1.2}"


def exported_keys(tmp: Path) -> dict[str, set[str]]:
    r = subprocess.run(["xcodebuild", "-exportLocalizations", "-project", "DPFProbe.xcodeproj",
                        "-localizationPath", str(tmp), "-exportLanguage", "en"],
                       cwd=ROOT, capture_output=True, text=True)
    if r.returncode != 0:
        sys.exit("xcodebuild -exportLocalizations не прошёл:\n" + r.stdout[-3000:] + r.stderr[-3000:])
    keys: dict[str, set[str]] = {}
    tree = ET.parse(tmp / "en.xcloc" / "Localized Contents" / "en.xliff")
    for f in tree.getroot().iter(NS + "file"):
        keys[f.get("original")] = {u.get("id") for u in f.iter(NS + "trans-unit")}
    return keys


def main() -> int:
    problems = []
    with tempfile.TemporaryDirectory() as t:
        code_keys = exported_keys(Path(t))
    for cat in CATALOGS:
        strings = json.loads((ROOT / cat).read_text())["strings"]
        for key in sorted(code_keys.get(cat, set()) - {""}):
            loc = strings.get(key, {}).get("localizations", {})
            for lang in ("en", "ru"):
                value = loc.get(lang, {}).get("stringUnit", {}).get("value")
                if value is None:
                    problems.append(f"{cat}: нет «{lang}» для {key!r}")
                elif SPEC.findall(value) != SPEC.findall(key):
                    problems.append(f"{cat}: {lang} — другие %-подстановки: {key!r} → {value!r}")
        unused = sorted(set(strings) - code_keys.get(cat, set()))
        if unused:
            print(f"{cat}: в коде больше нет {len(unused)} строк(и) — можно удалить: {unused[:5]}…")
    for p in problems:
        print(p)
    print("Двуязычие: OK" if not problems else f"Проблем: {len(problems)}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
