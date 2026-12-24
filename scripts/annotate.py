#!/usr/bin/env python3
"""Turn xcodebuild errors into GitHub annotations; exit 1 if the build or a test failed."""
import os, re, sys
log = open(sys.argv[1], errors="replace").read()
seen = []
for m in re.finditer(r"^(/[^:\n]+):(\d+):(?:\d+:)? error: (.+)$", log, re.M):
    item = (os.path.relpath(m[1]), m[2], m[3])
    if item not in seen: seen.append(item)
for m in re.finditer(r"^<unknown>:0: error: (.+)$", log, re.M):
    if ("tests", "0", m[1]) not in seen: seen.append(("tests", "0", m[1]))
# GitHub keeps ten annotations per step, so the rest goes into one combined message.
for f, l, t in seen[:8]: print(f"::error file={f},line={l}::{t}")
if len(seen) > 8: print("::error title=More errors::" + "%0A".join(f"{f}:{l}: {t}" for f, l, t in seen[8:80]))
failed = bool(re.search(r"\*\* (BUILD|TEST|TEST BUILD) FAILED \*\*", log)) or "SUCCEEDED **" not in log
if failed and not seen: print("::error title=Log tail::" + "%0A".join(log.splitlines()[-40:]).replace("::", ":"))
sys.exit(failed)
