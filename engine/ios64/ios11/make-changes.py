#!/usr/bin/env python3
"""Makes the list of changes to iOS 11.4.1's shared cache (iPhone6,1) that the app applies on the phone.

Usage: IOS11_CACHE=dyld_shared_cache_arm64 make-changes.py <patch.json from ../gl/glblob.py> <output>

The list has only what this app puts there, and where: see i64_change_cache() in ../disk/signature.c for the format. It
is for one version of the cache, whose identifier it has. ../gl/README.md tells how to make patch.json.
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../gl"))
import dsc  # noqa: E402

BOARDS, BOARD, ROW = 0x1814701B8, 103, 0x28
CHANGES = [
    # MobileGestalt's table of boards: this one is a development device. No server activates the emulated one.
    (BOARDS + BOARD * ROW + 0x18, "01"),
    # CoreAnimation draws layers with OpenGL ES that only Metal can draw on the side,
    (0x184FABC14, "07000014"),
    # and gives it the length of the rows of an image with version 2 as well.
    (0x184FBD688, "09710c1229010d320809153208090f321f0800710881891a"),
    # -[SBFStaticWallpaperView contrastRequiresTreatments]: no. The treated wallpaper would come out black.
    (0x1937E9938, "00008052c0035fd6"),
    # WebCore::IOSurface::allowConversionFromFormatToFormat: no. The chip for it is missing, and Safari ended when it left
    # a page. It keeps its picture of the page as it is then.
    (0x1894D1C20, "00008052c0035fd6"),
]


def main(patch, output):
    cache = dsc.M
    changes = [(dsc.off(address), bytes.fromhex(data)) for address, data in CHANGES + json.load(open(patch))]
    changes = sorted(change for change in changes if cache[change[0]:change[0] + len(change[1])] != change[1])
    for (a, data), (b, _) in zip(changes, changes[1:]):
        assert a + len(data) <= b, "two changes at one place"
    with open(output, "wb") as file:
        file.write(b"I64E" + struct.pack("<I", len(changes)) + cache[0x58:0x68] + struct.pack("<Q", len(cache)))
        for at, data in changes:
            file.write(struct.pack("<QI", at, len(data)) + data)
    print(len(changes), "changes,", os.path.getsize(output), "bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
