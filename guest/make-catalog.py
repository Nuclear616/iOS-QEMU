#!/usr/bin/env python3
"""Makes the catalog that the app sets devices up from, out of the one of Light Touch.

Usage: make-catalog.py <firmware-catalog.json> <output.json>

Light Touch installs programs of its own in the guest. This app only has the one for OpenGL ES. iOS 7 cannot do
without it. Older versions draw their home screen themselves, and do so with every version of the app.

It adds the versions in more-firmware.json, which the converter of Light Touch knows, but its catalog does not have.
"""
import json
import pathlib
import sys

MORE = pathlib.Path(__file__).with_name("more-firmware.json")

# What the first iPhone needs from iPhone OS 2.0 on, which Light Touch cannot start on it: the options that Light Touch
# has for the same versions on the iPod touch, and its 4 GB as one disk.
IPHONE_OPTIONS = {"appsync": True, "gles_shim": False, "guest_tools": False, "web_proxy": True}
IPHONE_MIB = 3584

OPTIONS = {"guest_tools": False, "gles_shim": False, "ca_ogl": False, "appsync": True}


def add_more(catalog):
    known = {entry["id"] for entry in catalog["entries"]}
    catalog["entries"] += [entry for entry in json.loads(MORE.read_text()) if entry["id"] not in known]
    for entry in catalog["entries"]:
        if entry["board"] == "m68ap" and int(entry["version"].split(".")[0]) >= 2:
            entry["status"] = "untested"
            entry.pop("status_note", None)
            entry["recipe"] |= {"options": dict(IPHONE_OPTIONS), "system_mib": IPHONE_MIB}


def main(catalog_path, output_path):
    with open(catalog_path) as file:
        catalog = json.load(file)
    add_more(catalog)
    # Only the firmware files themselves, not the archives in which others published betas
    entries = [entry for entry in catalog["entries"] if entry["source"]["kind"] == "ipsw"]
    for entry in entries:
        if entry["board"] == "k48ap":
            # The other way to start an iPad needs a program that patches iBoot, which cannot run on an iPhone.
            entry["recipe"]["boot"] = "kboot"
        options = entry["recipe"].setdefault("options", {})
        # The iPhone 4S takes the same AppSync as the iPhone 4, but Light Touch's catalog carries no option for it.
        if entry["board"] == "n94ap":
            options.setdefault("appsync", False)
        for name, value in OPTIONS.items():
            # A recipe refuses options that it does not know. It knows this one even where the catalog has none.
            if name in options or name == "guest_tools":
                options[name] = value
        if "ca_ogl" in options and int(entry["version"].split(".")[0]) >= 7:
            options["ca_ogl"] = True
    with open(output_path, "w") as file:
        json.dump(catalog | {"entries": entries}, file, separators=(",", ":"), sort_keys=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
