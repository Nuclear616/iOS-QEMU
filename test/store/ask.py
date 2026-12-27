#!/usr/bin/env python3
"""Usage: ask.py <output folder>
Asks Apple for the list of addresses which the App Store of old versions of iOS needs first. It has a signature, but its
certificate comes damaged for some of them. Shows for whom. It signs in nowhere and gets no apps."""
import plistlib
import re
import subprocess
import sys
from pathlib import Path

OUT = Path(sys.argv[1])
AGENTS = {
    "iphone1": "iTunes-iPhone/2.2.1 (2; 16GB)",
    "ipod5": "iTunes-iPod/5.1.1 (4; 16GB; dt:71)",
    "iphone6": "iTunes-iPhone/6.1.3 (5; 16GB; dt:90)",
    "store6": "itunesstored/1.0 iOS/6.1.3 model/iPhone5,1 (6; dt:81)",
    "appletv": "iTunes-AppleTV/5.3 (3; 8GB; dt:12)",
    "itunes7": "iTunes/7.7 (Macintosh; Intel Mac OS X 10.5.4)",
    "itunes10": "iTunes/10.7 (Macintosh; Intel Mac OS X 10.6.8) AppleWebKit/534.57.2",
    "itunes12": "iTunes/12.6.5 (Windows; Microsoft Windows 7 x64) AppleWebKit/7605.1033.1002.1",
    "macstore": "MacAppStore/1.2.2 (Macintosh; U; Intel Mac OS X 10.8.5; en) AppleWebKit/536.30.1",
}
HOSTS = ["https://init.itunes.apple.com/bag.xml?ix={}", "http://ax.init.itunes.apple.com/bag.xml?ix={}",
         "https://init.itunes.apple.com/WebObjects/MZInit.woa/wa/signedConfigBag?ix={}"]


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    for name, agent in AGENTS.items():
        for number, host in enumerate(HOSTS):
            for index in ("1", "2", "3", "4", "5", "6") if number == 0 else ("2", "5"):
                file = OUT / f"{name}-{number}-{index}"
                status = subprocess.run(
                    ["curl", "-sSL", "--compressed", "--max-time", "30", "-A", agent, "-o", str(file), "-w", "%{http_code} %{size_download}",
                     host.format(index)], capture_output=True, text=True).stdout
                data = file.read_bytes() if file.exists() else b""
                file.unlink(missing_ok=True)
                match = re.search(rb"<plist.*</plist>", data, re.S)
                try:
                    found = plistlib.loads(match[0]) if match else {}
                except Exception as error:
                    found = {}
                    status += f" {error!r}"
                certificates = found.get("certs", [])
                about = [f"{len(one)} bytes, {'damaged' if bytes((0xEF, 0xBF, 0xBD)) in one else 'GOOD'}" for one in certificates]
                print(f"{name} {number} ix={index}: {status}, keys {list(found)[:4]}, certificates {about}")
                for one, certificate in enumerate(certificates):
                    if bytes((0xEF, 0xBF, 0xBD)) not in certificate:
                        (OUT / f"{name}-{number}-{index}-{one}.der").write_bytes(certificate)
                        (OUT / f"{name}-{number}-{index}.plist").write_bytes(data)


main()
