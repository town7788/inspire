#!/usr/bin/env python3
"""本地化审计：缺译 / 占位符不匹配。

用法：python3 scripts/audit-localization.py [--strict]

- 扫描 Sources 里所有 `L10n.t("…")` 的键；
- 逐个语言比对 .lproj/Localizable.strings；
- 占位符（%@ / %ld / %d）数量或种类不一致直接报错——这类错会在
  `String(format:)` 运行时崩溃，不能等实机才发现。

`--strict` 时缺译也算失败（发布前应打开）；默认只报告不失败。
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
SOURCES = ROOT / "Sources" / "InspireApp"
RESOURCES = SOURCES / "Resources"
LANGS = ["zh-Hans", "zh-Hant", "en", "ja", "ko"]
PLACEHOLDER = re.compile(r'%(?:\d+\$)?[-+ #0]*[\d.]*(?:ld|lu|d|u|@|f|\.\df)')

KEY_PATTERN = re.compile(r'L10n\.t\("((?:[^"\\]|\\.)*)"\)')


def collect_keys() -> set[str]:
    keys = set()
    for path in SOURCES.glob("*.swift"):
        for match in KEY_PATTERN.finditer(path.read_text(encoding="utf-8")):
            keys.add(match.group(1))
    return keys


def load_strings(language: str) -> dict[str, str]:
    path = RESOURCES / f"{language}.lproj" / "Localizable.strings"
    table: dict[str, str] = {}
    if not path.exists():
        return table
    for line in path.read_text(encoding="utf-8").splitlines():
        match = re.match(r'^"((?:[^"\\]|\\.)*)"\s*=\s*"(.*)";$', line.strip())
        if match:
            table[match.group(1)] = match.group(2)
    return table


def placeholders(text: str) -> list[str]:
    return PLACEHOLDER.findall(text)


def main() -> int:
    strict = "--strict" in sys.argv
    keys = collect_keys()
    failures = 0
    for language in LANGS:
        table = load_strings(language)
        if language == "zh-Hans":
            continue  # 开发语言：键即译文，不需要条目
        missing = sorted(key for key in keys if key not in table)
        mismatched = []
        for key, value in table.items():
            if key not in keys:
                continue
            if placeholders(key) != placeholders(value):
                mismatched.append((key, placeholders(key), placeholders(value)))
        print(f"[{language}] 键 {len(keys)} 个，缺译 {len(missing)}，占位符不匹配 {len(mismatched)}")
        for key in missing[:5]:
            print(f"   缺: {key}")
        if len(missing) > 5:
            print(f"   … 另 {len(missing) - 5} 条")
        for key, want, got in mismatched[:5]:
            print(f"   占位符错: {key} 期望 {want} 实际 {got}")
        failures += len(mismatched)
        if strict:
            failures += len(missing)
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
