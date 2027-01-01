#!/usr/bin/env python3
"""Makes the list of changes to the shared cache of iOS 16.6 (iPhone10,4) or 15.8.8 (iPhone8,4) that the app applies on the phone.

Usage: IOS16_CACHE=<folder of dyld_shared_cache_arm64> make-changes.py <patch.json from ../gl/glblob.py> <output>
       IOS=15 IOS15_CACHE=<folder> the same for iOS 15

The list has only what this app puts there, and where: see i64_change_caches() in ../disk/signature.c for the format. It
is for one version of the cache, whose identifiers it has. ../gl/README.md tells how to make patch.json.
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../gl"))
import dsc16  # noqa: E402

# GLESContext::image_parameters in CoreAnimation tells how OpenGL ES gets pictures of each format, with a table of where
# the code for each is. Small symbols are of ABGR8, which it doesn't know. The code for RGB10_XR does ABGR8 and XBGR8 now:
# nothing has a display for that one here.
ABGR8, RGB10_XR = 15, 33
ABGR8_CODE = struct.pack("<7I", 0x52800028, 0x390000C8, 0x52832108, 0xB9000068, 0xB9000088, 0x529006A8, 0x17FFFFC2).hex()
NO = "00008052c0035fd6"  # mov w0, #0; ret
CHANGES = {16: [
    # CoreAnimation draws with OpenGL ES when there is no Metal, without CA_ENABLE_OGL.
    (0x1882E6524, "1f2003d5"),
    (0x188403934, ABGR8_CODE),
    (0x188558CAD + ABGR8, "8987"),  # and XBGR8, which has two more instructions at the start
    (0x188558CAD + RGB10_XR, "00"),
    # accountsd asks lockdownd whether iTunes syncs over a cable, which never answers here: Notes and others wait for it.
    # Now it's as if there was no lockdownd, which means that nothing syncs.
    (0x1E91FD524, struct.pack("<I", 0xD2800000).hex()),  # mov x0, #0
    # PlugInKit ends an app extension whose sandbox has no container. There is no sandbox here. iOS starts the extensions
    # for Spotlight of a dozen apps again and again then.
    (0x1AAF21CB0, struct.pack("<I", 0x14000000 | (0xD60 - 0xCB0) // 4).hex()),  # b, in place of cbz w0
], 15: [
    # The same for the pictures of iOS 15, and what ../ios11/make-changes.py tells about the versions before it
    (0x183FDB160, ABGR8_CODE),
    (0x1840E6F88 + ABGR8, "8987"),
    (0x1840E6F88 + RGB10_XR, "00"),
    (0x1910BBF90 + 0x18, "01"),
    (0x183FDBC54, "09710c1229010d320809153208090f321f0800710881891a"),
    (0x183FBFEDC, struct.pack("<I", 0x17FFFFED).hex()),  # CA::Render::Image::retain_iosurface returns none
    (0x198460DF8, "1f2003d51f2003d5"),
    (0x1A36FA05C, struct.pack("<I", 0x14000000 | (0x18C - 0x05C) // 4).hex()),
    (0x18F8C936C, NO),
]}[int(os.environ.get("IOS", "16"))]


def main(patch, output):
    files = {}
    for address, data in CHANGES + json.load(open(patch)):
        file, at = dsc16.at(address)
        data = bytes.fromhex(data)
        if file.M[at:at + len(data)] != data:
            files.setdefault(file.p, (file, []))[1].append((at, data))
    lists = b""
    for path, (file, changes) in sorted(files.items()):
        changes.sort()
        for (a, data), (b, _) in zip(changes, changes[1:]):
            assert a + len(data) <= b, "two changes at one place"
        one = b"I64E" + struct.pack("<I", len(changes)) + file.M[0x58:0x68] + struct.pack("<Q", len(file.M))
        for at, data in changes:
            one += struct.pack("<QI", at, len(data)) + data
        lists += os.path.basename(path).encode().ljust(64, b"\0") + struct.pack("<I", len(one)) + one
        print(os.path.basename(path), len(changes), "changes")
    with open(output, "wb") as out:
        out.write(b"I64P" + struct.pack("<I", len(files)) + lists)
    print(os.path.getsize(output), "bytes")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
