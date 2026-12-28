#!/usr/bin/env python3
"""Lists texts in the code that have no German translation. Needs a finished build from scripts/build.sh."""
import glob, json, os, re, sys
os.chdir(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
known = json.load(open("Rawly/Resources/Localizable.xcstrings"))["strings"]
used = set()
for path in glob.glob("build/dd-*/Build/Intermediates.noindex/Rawly.build/**/*.stringsdata", recursive=True):
    if os.path.exists(path):
        for entries in json.load(open(path)).get("tables", {}).values():
            used |= {entry["key"] for entry in entries}
# Names of built-in presets are looked up at run time.
used |= set(re.findall(r'make\(\.\w+, "([^"]+)"', open("Packages/RawlyEngine/Sources/RawlyEngine/BuiltInPresets.swift").read()))
missing = sorted(key for key in used if key and "de" not in known.get(key, {}).get("localizations", {}))
print(f"{len(used)} texts, {len(missing)} without German", *missing, sep="\n  ")
print("unused:", sorted(set(known) - used))
sys.exit(bool(missing or not used))
