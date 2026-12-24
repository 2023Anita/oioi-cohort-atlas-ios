#!/usr/bin/env python3
"""Generate CohortAtlas/Resources/Localizable.xcstrings + InfoPlist.xcstrings (source language zh-Hans,
5 languages: zh-Hans, en, ja, de, zh-Hant).
  python3 tools/build_strings.py          # write the catalogs
  python3 tools/build_strings.py --check  # CI: every key used in Swift exists in every language, placeholders
                                          #     match, L() keys carry no placeholders, catalogs are in sync"""
import json, os, re, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from strings_table import T, INFO_PLIST, B16_HANT
from extract_keys import collect

LANGS = ["zh-Hans", "en", "ja", "de", "zh-Hant"]
APP = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(APP, "CohortAtlas", "Resources")
HANT = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "strings_zh_hant.json"), encoding="utf-8"))
PH = re.compile(r"%(?:\d+\$)?(?:lld|ld|d|@|f|\.\df)")
LF_CALL = re.compile(r'\b(?:LFA|LF)\(\s*"([a-zA-Z0-9_.]+)"')
SRC = os.path.join(APP, "CohortAtlas")
# b11: pairs of keys that name the same thing and must read the same in all five languages.
SAME_TERM = [("section.patients", "search.kind.patient"), ("section.documents", "search.kind.document"),
             ("section.review", "next.review.title"), ("section.missing", "next.missing.title"),
             ("section.export", "next.export.title")]


def placeholders(s):
    return sorted(re.sub(r"\d+\$", "", x) for x in PH.findall(s))


def rows():
    return {k: list(v) + [B16_HANT.get(k) or HANT.get(k, "")] for k, v in T.items()}


def unit(v):
    return {"stringUnit": {"state": "translated", "value": v}}


def main():
    check = "--check" in sys.argv
    used = collect()
    table = rows()
    problems = []
    lf_keys = set()
    for d, _, files in os.walk(SRC):
        for f in files:
            if f.endswith(".swift"):
                lf_keys |= set(LF_CALL.findall(open(os.path.join(d, f), encoding="utf-8").read()))
    # Dynamic LF families (qc.kind.* are formatted with a count).
    lf_keys |= {k for k in used if k.startswith("qc.kind.")}
    # qc.msg.* are formatted with LFA() when they have placeholders, read with L() otherwise.
    lf_keys |= {k for k in used if k.startswith("qc.msg.") and k in table and placeholders(table[k][0])}
    for k in sorted(used - set(table)):
        problems.append(f"missing key: {k}")
    for k, row in table.items():
        ref = placeholders(row[0])
        for lang, v in zip(LANGS, row):
            if not v.strip():
                problems.append(f"{k}[{lang}] empty")
            if placeholders(v) != ref:
                problems.append(f"{k}[{lang}] placeholders {placeholders(v)} != {ref}")
        if ref and k in used and k not in lf_keys:
            problems.append(f"{k}: has placeholders but is read with L(), use LF()")
        if not ref and k in lf_keys:
            problems.append(f"{k}: read with LF() but has no placeholders")
    # b11 terminology: the same thing has the same word in every language (docs/TERMINOLOGY.md).
    for a, b in SAME_TERM:
        if a in table and b in table:
            for lang, x, y in zip(LANGS, table[a], table[b]):
                if x != y:
                    problems.append(f"terminology: {a}[{lang}] '{x}' != {b}[{lang}] '{y}'")
        else:
            problems.append(f"terminology: missing {a} or {b}")
    unused = sorted(set(table) - used)
    if unused:
        print(f"(note: {len(unused)} table keys not referenced: {unused[:8]})")
    if problems:
        print("\n".join(problems))
        return 1
    loc = {"sourceLanguage": "zh-Hans", "version": "1.0", "strings": {
        k: {"extractionState": "manual", "localizations": {l: unit(table[k][i]) for i, l in enumerate(LANGS)}}
        for k in sorted(used)}}
    info = {"sourceLanguage": "zh-Hans", "version": "1.0", "strings": {
        k: {"extractionState": "manual", "localizations": {l: unit(v[i]) for i, l in enumerate(LANGS)}}
        for k, v in INFO_PLIST.items()}}
    rc = 0
    for name, obj in (("Localizable.xcstrings", loc), ("InfoPlist.xcstrings", info)):
        path = os.path.join(RES, name)
        text = json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=True) + "\n"
        if check:
            old = open(path, encoding="utf-8").read() if os.path.exists(path) else ""
            if old != text:
                print(f"out of date: {name} (run tools/build_strings.py)")
                rc = 1
        else:
            open(path, "w", encoding="utf-8").write(text)
            print(f"wrote {name}: {len(obj['strings'])} keys × {len(LANGS)} languages")
    return rc


if __name__ == "__main__":
    sys.exit(main())
