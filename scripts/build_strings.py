#!/usr/bin/env python3
"""Merge App/L10n/*.json ({"English key": "German text"}) into one String Catalog.

The English key is the literal used in SwiftUI; interpolations appear as %@ / %lld / %%.
A value may also be {"one": [en, de], "other": [en, de]} for plurals.
`--check` also fails on UI literals that have no German text.
"""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
strings, origin, errors = {}, {}, []
SPEC = re.compile(r"%(?:\d+\$)?(@|lld|lf|%|\.\d+f)")

def unit(text): return {"stringUnit": {"state": "translated", "value": text}}

for path in sorted((root / "App/L10n").glob("*.json")):
    if path.name.startswith("InfoPlist"): continue
    for key, value in json.loads(path.read_text()).items():
        if key in strings and strings[key][0] != value:
            errors.append(f"{path.name}: '{key}' already translated differently in {origin[key]}")
        if isinstance(value, str):
            if sorted(SPEC.findall(key)) != sorted(SPEC.findall(value)):
                errors.append(f"{path.name}: format specifiers differ in '{key}'")
            loc = {"de": unit(value)}
        else:
            loc = {lang: {"variations": {"plural": {q: unit(v[i]) for q, v in value.items()}}}
                   for i, lang in enumerate(("en", "de"))}
        strings[key], origin[key] = (value, loc), path.name

catalog = {"sourceLanguage": "en", "version": "1.0",
           "strings": {k: {"extractionState": "manual", "localizations": v[1]} for k, v in sorted(strings.items())}}
out = root / "App/Resources/Localizable.xcstrings"
out.parent.mkdir(parents=True, exist_ok=True)
out.write_text(json.dumps(catalog, ensure_ascii=False, indent=2))

if "--check" in sys.argv:
    calls = re.compile(r'(?:\b(?:Text|Label|Button|Toggle|Section|Picker|TextField|SecureField|NavigationLink|Menu|LabeledContent|'
                       r'ContentUnavailableView|Stepper|ProgressView|DisclosureGroup|Tab|ShareLink|GroupBox|Link)\(|LocalizedStringResource\(|localized: |'
                       r'\.(?:navigationTitle|navigationSubtitle|accessibilityLabel|accessibilityHint|accessibilityValue|alert|confirmationDialog)\()'
                       r'"((?:[^"\\]|\\.)*)"')
    known = {SPEC.sub("%", k) for k in strings}
    for path in sorted((root / "App").rglob("*.swift")):
        for m in calls.finditer(path.read_text()):
            text = re.sub(r"\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)", "%", m[1]).replace('\\"', '"').replace("\\n", "\n")
            if re.search(r"[A-Za-z]{2}", text) and text not in known:
                errors.append(f"{path.relative_to(root)}: no German text for \"{m[1]}\"")
for e in errors: print(f"::error::{e}")
print(f"{len(strings)} strings, {len(errors)} problems")
sys.exit(bool(errors))
