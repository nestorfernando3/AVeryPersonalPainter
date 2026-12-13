#!/usr/bin/env python3
"""Generate es/en `Localizable.strings` from the single source of truth `Localizable.xcstrings`.

SwiftPM builds with the Command Line Tools do not compile String Catalogs, so the app also ships
plain `.strings` tables. They are generated artifacts: edit only `Localizable.xcstrings`.

Usage:
    scripts/sync-localization.py          # rewrite es.lproj / en.lproj tables
    scripts/sync-localization.py --check  # exit 1 if the tables drift from the catalog (CI)
"""
import json
import sys
from pathlib import Path

RESOURCES = Path(__file__).resolve().parent.parent / "apps/macos/Sources/AVeryPersonalPainterCore/Resources"
CATALOG = RESOURCES / "Localizable.xcstrings"
LANGS = ("es", "en")
HEADER = "/* Generated from Resources/Localizable.xcstrings by scripts/sync-localization.py. Do not edit. */\n\n"


def escape(text: str) -> str:
    return text.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def render(strings: dict, lang: str) -> str:
    lines = []
    for key in sorted(strings):
        unit = strings[key].get("localizations", {}).get(lang, {}).get("stringUnit")
        if unit is None:
            raise SystemExit(f"missing '{lang}' translation for key: {key!r}")
        lines.append(f'"{escape(key)}" = "{escape(unit["value"])}";')
    return HEADER + "\n".join(lines) + "\n"


def main() -> int:
    check = "--check" in sys.argv[1:]
    strings = json.loads(CATALOG.read_text(encoding="utf-8"))["strings"]
    drift = []
    for lang in LANGS:
        target = RESOURCES / f"{lang}.lproj" / "Localizable.strings"
        expected = render(strings, lang)
        current = target.read_text(encoding="utf-8") if target.exists() else ""
        if current != expected:
            drift.append(str(target.relative_to(RESOURCES.parent.parent.parent.parent.parent)))
            if not check:
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(expected, encoding="utf-8")
    if check and drift:
        print("Localizable.strings out of sync with Localizable.xcstrings:", *drift, sep="\n  ")
        print("Run scripts/sync-localization.py and commit the result.")
        return 1
    print("localization tables " + ("in sync" if check else f"written ({len(strings)} keys)"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
