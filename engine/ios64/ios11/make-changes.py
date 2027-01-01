#!/usr/bin/env python3
"""Makes the list of changes to the shared cache of iOS 11.4.1 or 12.5.8 (iPhone6,1) 13.7 or 14.8 (iPhone8,4, n69ap) that the app
applies on the phone.

Usage: IOS11_CACHE=dyld_shared_cache_arm64 make-changes.py <patch.json from ../gl/glblob.py> <output>
       IOS=12 IOS12_CACHE=... the same for iOS 12, and so on

The list has only what this app puts there, and where: see i64_change_cache() in ../disk/signature.c for the format. It
is for one version of the cache, whose identifier it has. ../gl/README.md tells how to make patch.json.
"""
import json
import os
import struct
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../gl"))
import dsc  # noqa: E402

# CoreAnimation's part for OpenGL ES doesn't know pictures of ABGR8 and XBGR8 from iOS 13 on, as small symbols are. The code for
# RGB10_XR does them now: nothing has a display for that one here. See ../ios16/make-changes.py.
ABGR8 = struct.pack("<7I", 0x52800028, 0x390000C8, 0x52832108, 0xB9000068, 0xB9000088, 0x529006A8, 0x17FFFFC2).hex()

CHANGES = {11: [
    # MobileGestalt's table of boards: this one is a development device. No server activates the emulated one.
    (0x1814701B8 + 103 * 0x28 + 0x18, "01"),
    # CoreAnimation draws layers with OpenGL ES that only Metal can draw on the side,
    (0x184FABC14, "07000014"),
    # and gives it the length of the rows of an image with version 2 as well.
    (0x184FBD688, "09710c1229010d320809153208090f321f0800710881891a"),
    # -[SBFStaticWallpaperView contrastRequiresTreatments]: no. The treated wallpaper would come out black.
    (0x1937E9938, "00008052c0035fd6"),
    # WebCore::IOSurface::allowConversionFromFormatToFormat: no. The chip for it is missing, and Safari ended when it left
    # a page. It keeps its picture of the page as it is then.
    (0x1894D1C20, "00008052c0035fd6"),
], 12: [
    # The same places in iOS 12
    (0x18145F090 + 0x18, "01"),
    (0x18531EE4C, "06000014"),
    (0x185331B3C, "09710c1229010d320809153208090f321f0800710881891a"),
    (0x1932F9FB0, "00008052c0035fd6"),  # -[SBFStaticWallpaperView imageRequiresLuminanceTreatment]
    (0x1899F97B4, "00008052c0035fd6"),
], 13: [
    # And in iOS 13
    (0x1814AE178 + 0x18, "01"),
    (0x186EA8D48, "06000014"),
    (0x186EBD4E8, "09710c1229010d320809153208090f321f0800710881891a"),
    # CoreAnimation draws on the processor when there is no Metal, unless a switch is set. This is where it looks at that.
    (0x186E9639C, "1f2003d5"),
    (0x186EBCB18, ABGR8),
    (0x18705B697 + 15, "7f7d"),  # the table of where the code for each format is
    (0x18705B697 + 33, "46"),
    # For a picture of such a format, it makes a surface at the picture's address, which would be empty here. Without one,
    # it copies the picture, as it does for the others.
    (0x186E73C5C, "2d000014"),
    # BSUIMappedImageCache stores the wallpaper as an ASTC texture, which CoreAnimation hands to Metal. Plain pixels work.
    (0x18BD1BA14, "1f2003d51f2003d5"),
    # SBFStaticWallpaperView draws a wallpaper once more with Metal, for its brightness and size. Now it takes it as it is.
    (0x1937A6730, "3b000014"),
    (0x1888F39A4, "00008052c0035fd6"),
], 14: [
    # And in iOS 14
    (0x18EB57498 + 0x18, "01"),
    (0x18358C450, "06000014"),
    (0x18359B8FC, "09710c1229010d320809153208090f321f0800710881891a"),
    (0x183578B3C, "1f2003d5"),
    (0x18359ADFC, ABGR8),
    (0x183765449 + 15, "8987"),
    (0x183765449 + 33, "00"),
    (0x183552698, "36000014"),
    (0x194843834, "1f2003d51f2003d5"),
    (0x198E722B0, "44000014"),
    (0x18D092E70, "00008052c0035fd6"),
]}[int(os.environ.get("IOS", "11"))]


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
