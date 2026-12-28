#!/usr/bin/env python3
"""Usage: make-zone-places.py [zoneinfo folder] > Sources/ZonePlaces.json

The main city of each time zone, from the public domain list of the time zone database. The emulated GPS receiver says
that the device is there, so iOS sets the clock to the time zone of the iPhone that the app runs on.
"""
import json
import re
import sys
from pathlib import Path


def degrees(text):
    """+404251 or -0740023, whose last two digits, the seconds, may be missing"""
    sign, digits = text[0], text[1:]
    whole = len(digits) - (4 if len(digits) > 5 else 2)
    parts = [int(digits[:whole])] + [int(digits[i:i + 2]) for i in range(whole, len(digits), 2)]
    value = sum(part / 60 ** i for i, part in enumerate(parts))
    return round(-value if sign == "-" else value, 4)


folder = Path(sys.argv[1] if len(sys.argv) > 1 else "/usr/share/zoneinfo")
places = {}
for line in (folder / "zone.tab").read_text().splitlines():
    if line.startswith("#"):
        continue
    _, position, zone = line.split("\t")[:3]
    places[zone] = [degrees(part) for part in re.findall(r"[+-]\d+", position)]
# Older names, which iOS still uses for some
links = [line.split()[1:] for line in (folder / "tzdata.zi").read_text().splitlines() if line.startswith("L ")]
for target, name in links:
    if "/" in name and name not in places and target in places:
        places[name] = places[target]
print("{\n" + ",\n".join(f" {json.dumps(zone)}: {json.dumps(places[zone])}" for zone in sorted(places)) + "\n}")
