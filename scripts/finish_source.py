#!/usr/bin/env python3
"""Complete an AltStore source with facts from the IPAs: version, build, minimum iOS and permissions."""
import io, json, plistlib, re, sys, urllib.request, zipfile

path = sys.argv[1]
with open(path, encoding="utf-8") as file: source = json.load(file)
for app in source["apps"]:
    for index, version in enumerate(app["versions"]):
        with urllib.request.urlopen(version["downloadURL"], timeout=120) as response: data = response.read()
        if len(data) != version["size"]: sys.exit(f"{version['downloadURL']}: size differs from the release")
        with zipfile.ZipFile(io.BytesIO(data)) as ipa:
            name = next(n for n in ipa.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))
            info = plistlib.loads(ipa.read(name))
        if info["CFBundleIdentifier"] != app["bundleIdentifier"]: sys.exit(f"{version['downloadURL']}: wrong bundle identifier")
        # Stores compare these with the IPA, so the IPA wins over the release tag.
        version["version"] = info["CFBundleShortVersionString"]
        version["buildVersion"] = info["CFBundleVersion"]
        version["minOSVersion"] = info["MinimumOSVersion"]
        print(version["version"], version["buildVersion"], "iOS", version["minOSVersion"])
        if index == 0:
            app["appPermissions"] = {
                # The app is built unsigned and requests no entitlements.
                "entitlements": [],
                "privacy": {k: v for k, v in info.items() if k.startswith("NS") and k.endswith("UsageDescription")},
            }
with open(path, "w", encoding="utf-8") as file:
    json.dump(source, file, ensure_ascii=False, indent=2)
    file.write("\n")
