#!/usr/bin/env python3
"""Usage: ask.py <output folder>
Asks Apple what the App Store of old versions of iOS asks for when it opens, the way it does. Shows whether that can
still work. It signs in nowhere and gets no apps."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

OUT = Path(sys.argv[1])
OLD, NEW = "http://ax.init.itunes.apple.com/bag.xml?ix=2", "https://init.itunes.apple.com/bag.xml?ix=6"
VERSIONS = {
    "2.2.1": ("iTunes-iPod/2.2.1 (2; 16GB)", "http://phobos.apple.com/bag.xml?ix=2"),
    "3.2.2": ("iTunes-iPad/3.2.2 (16GB)", "http://phobos.apple.com/bag.xml?ix=2"),
    "4.2.1": ("iTunes-iPod/4.2.1 (2; 16GB)", OLD),
    "5.1.1": ("iTunes-iPod/5.1.1 (4; 16GB; dt:71)", OLD),
    "6.1.3": ("iTunes-iPhone/6.1.3 (5; 16GB; dt:90)", OLD),
    "7.1.2": ("itunesstored/1.0 iOS/7.1.2 model/iPhone5,1 (6; dt:81)", NEW),
    "9.3.5": ("itunesstored/1.0 iOS/9.3.5 model/iPhone5,1 (6; dt:81)", NEW),
}


def get(address, agent, name, front=None):
    file = OUT / name
    more = ["-H", f"X-Apple-Store-Front: {front}"] if front else []
    status = subprocess.run(
        ["curl", "-sSL", "--compressed", "--max-time", "30", "-A", agent, *more, "-o", str(file), "-w",
         "%{http_code} %{content_type} %{size_download} %{url_effective}", address], capture_output=True, text=True)
    print(f"{name} {front or ''}: {status.stdout} {status.stderr.strip()}")
    return file.read_bytes() if file.exists() else b""


def bag(data):
    """What is in it: a list with another one inside, which is signed."""
    try:
        found = plistlib.loads(data)
    except Exception:
        # Some have more around it.
        match = re.search(rb"<plist.*</plist>", data, re.S)
        found = plistlib.loads(match[0]) if match else {}
    inner = found.get("bag")
    return plistlib.loads(inner) if isinstance(inner, bytes) else found


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for version, (agent, address) in VERSIONS.items():
        data = get(address, agent, f"{version}-bag.xml")
        try:
            keys = bag(data)
        except Exception as error:
            print(f"  no list: {error!r}: {data[:200]!r}")
            continue
        bars = keys.get("mobile-tab-bars") or {}
        print(f"  {len(keys)} keys, the tabs are for {list(bars)}")
        kind = next((one for one in bars if "software" in one.lower()), None)
        if not kind:
            continue
        tabs = get(bars[kind]["url"], agent, f"{version}-tabs.xml")
        found = re.findall(r"https?://[^<>\"' ]+", tabs.decode(errors="replace").replace("&amp;", "&"))
        pages = [one for one in dict.fromkeys(found) if not re.search(r"[.](dtd|png)$", one)]
        print("  " + " ".join(pages))
        if version not in ("2.2.1", "3.2.2", "5.1.1", "7.1.2"):
            continue
        # The part after the - is how the store has to look: 1 is English, and the last number is for the kind of device.
        for number, address in enumerate(pages[:3]):
            for front in (None, "143441-1,2", "143441-1,8", "143441-1,9", "143441-1,26", "143441-1,29"):
                page = get(address, agent, f"{version}-page-{number}-{(front or 'none').split(',')[-1]}", front)
                text = re.sub(r"\s+", " ", page.decode(errors="replace"))
                print("  " + text[text.find("<dict>") if len(text) < 1500 else 0:][:260])


main()
