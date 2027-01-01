#!/usr/bin/env python3
"""Makes Sources/SupportedDevices.json from the catalog of Light Touch.

Usage: make-device-list.py <firmware-catalog.json> <output.json>

The catalog is LightTouchMac/Resources/firmware-catalog.json in
https://github.com/samhenrigold/LightTouchMac. The app shows this list. What it needs to set
a device up comes from make-catalog.py.
"""
import importlib
import json
import sys
from urllib.parse import urlsplit

NAMES = {
    "m68ap": "iPhone",
    "n82ap": "iPhone 3G",
    "n88ap": "iPhone 3GS",
    "n90ap": "iPhone 4",
    "n94ap": "iPhone 4S",
    "n42ap": "iPhone 5",
    "n51ap": "iPhone 5s",
    "n69ap": "iPhone SE",
    "d201ap": "iPhone 8",
    "n45ap": "iPod touch (1st generation)",
    "n72ap": "iPod touch (2nd generation)",
    "n18ap": "iPod touch (3rd generation)",
    "n81ap": "iPod touch (4th generation)",
    "k48ap": "iPad",
}
# What Light Touch says about a version, and what the app calls it
STATUS = {"available": "runs", "experimental": "runs", "untested": "untested", "coming_soon": "planned"}
# These were set up and started with this app's files, see engine/lighttouch/test
TRIED = {"n72ap-5H11a", "n18ap-7E18", "n88ap-7E18", "n45ap-4B1", "m68ap-1A543a", "m68ap-1C25", "m68ap-1C28",
         "m68ap-3A109a", "m68ap-3B48b", "m68ap-4A93", "m68ap-4A102", "m68ap-5A347", "m68ap-5B108", "m68ap-5F136", "m68ap-5G77",
         "m68ap-5H11", "m68ap-7A341", "m68ap-7A400", "m68ap-7C144", "m68ap-7D11", "m68ap-7E18",
         "n82ap-5A347", "n82ap-5B108", "n82ap-5F136", "n82ap-5G77", "n82ap-5H11", "n82ap-7A341", "n82ap-7A400",
         "n82ap-7C144", "n82ap-7D11", "n82ap-7E18", "n82ap-8A293", "n82ap-8A306", "n82ap-8A400", "n82ap-8B117",
         "n82ap-8C148",
         "k48ap-7B367", "k48ap-7B405", "k48ap-7B500", "k48ap-8C148", "k48ap-8F190", "k48ap-8G4", "k48ap-8H7", "k48ap-8J3", "k48ap-10B329", "k48ap-11D257",
         "k48ap-8K2", "k48ap-8L1", "k48ap-9A334", "k48ap-9A405", "k48ap-9B176", "k48ap-9B206",
         "n81ap-9B206", "n81ap-10B500", "n72ap-8C148", "n90ap-10B329", "n90ap-11D257",
         "n94ap-10B329",
         "n42ap-12A365", "n42ap-12D508", "n42ap-12H321", "n42ap-13A344", "n42ap-13B143", "n42ap-13D15", "n42ap-13G36", "n42ap-14G61",
         "n51ap-15G77", "n51ap-16H88", "n69ap-17H35", "n69ap-18H17", "n69ap-20G75", "d201ap-20H392"}


def setup(entry):
    """How the app gets the firmware, or None if it cannot set this version up."""
    source = entry["source"]
    # The other engine has the iPod's 2.1.1.
    if source["kind"] != "ipsw" or STATUS[entry["status"]] == "planned" or entry["id"] == "n72ap-5F138":
        return None
    # Only Apple itself may offer it for download. For others, the app asks for the file.
    host = urlsplit(source["url"]).hostname
    return "download" if host.endswith((".apple.com", ".cdn-apple.com")) else "file"


def order(entry):
    return [int(part) for part in entry["version"].split(".")], entry["released"], entry["build"]


def main(catalog_path, output_path):
    with open(catalog_path) as file:
        catalog = json.load(file)
    importlib.import_module("make-catalog").add_more(catalog)
    entries = catalog["entries"]
    unknown = {entry["board"] for entry in entries} - set(NAMES)
    if unknown:
        sys.exit(f"no name for {', '.join(sorted(unknown))}")
    devices = []
    for board, name in NAMES.items():
        versions = []
        for entry in sorted((e for e in entries if e["board"] == board), key=order):
            version = {"version": entry["version"], "build": entry["build"], "status": STATUS[entry["status"]]}
            if "prerelease" in entry:
                number = entry.get("prerelease_number")
                version["prerelease"] = entry["prerelease"] + (f" {number}" if number else "")
            if setup(entry):
                version |= {"id": entry["id"], "setup": setup(entry), "size": entry["source"]["bytes"]}
            if entry["id"] in TRIED:
                version |= {"status": "runs", "tried": True}
            versions.append(version)
        devices.append({"board": board, "name": name, "versions": versions})
    with open(output_path, "w") as file:
        json.dump(devices, file, indent=1)
        file.write("\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
