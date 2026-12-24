#!/usr/bin/env python3
"""Print each exported screenshot as a small base64 JPEG between markers (macOS only, uses sips)."""
import base64, json, pathlib, subprocess, sys

folder = pathlib.Path(sys.argv[1])
manifest = folder / "manifest.json"
if not manifest.exists(): sys.exit("no screenshots exported")
for test in json.loads(manifest.read_text()):
    for item in test.get("attachments", []):
        source = folder / item["exportedFileName"]
        if source.suffix.lower() not in (".png", ".jpg", ".jpeg", ".heic"): continue
        out = source.with_name(source.stem + "-preview.jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "60", "-Z", "900", str(source),
                        "--out", str(out)], check=True, capture_output=True)
        name = item.get("suggestedHumanReadableName", source.name).replace(" ", "_")
        data = base64.b64encode(out.read_bytes()).decode()
        print(f"PREVIEW-BEGIN {name}")
        for i in range(0, len(data), 4000): print("PREVIEW " + data[i:i + 4000])
        print("PREVIEW-END")
        out.unlink()
