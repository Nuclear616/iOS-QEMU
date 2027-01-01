#!/usr/bin/env python3
"""Makes the device tree of an emulated iPhone with 64-bit iOS: what a kernel gets to know about its machine.

Usage: ASOFT_TOOLS=<asoft-ios>/tools make-tree.py n51ap|n69ap|n69ap-16|d201ap <output>

It is asoft-ios's tree for QEMU's machine "virt" (mkadt.py, MIT) with the device's identity, screen and network adapters.
Apple's description of the product isn't in it: the app adds it from the firmware file, see disk/boot.c.
"""
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["ASOFT_TOOLS"])
import adt  # noqa: E402
import mkadt  # noqa: E402

SCALE = 2
DEVICES = {  # width, height, model, chip
    "n51ap": (640, 1136, "iPhone6,1", 0x8960),  # iPhone 5s, iOS 11
    "n69ap": (640, 1136, "iPhone8,4", 0x8003),  # iPhone SE, iOS 13 to 15
    "n69ap-16": (640, 1136, "iPhone8,4", 0x8003),  # the same with iOS 16, which Apple only made for the iPhone 8
    "d201ap": (750, 1334, "iPhone10,4", 0x8015),  # iPhone 8, iOS 16
}
WIFI, BLUETOOTH = b"\x02QEMU\x01", b"\x02QEMU\x02"


def main(board, output):
    width, height, model, chip = DEVICES[board]
    board, _, system = board.partition("-")
    mkadt.FB, mkadt.FB_W, mkadt.FB_H, mkadt.FB_STRIDE = 0x44000000, width, height, width * 4 + 63 & ~63
    mkadt.HIGH_PHYS_BASE, mkadt.HIGH_MEM_SIZE = 0x48000000, 2 << 30
    mkadt.d22ap_product = lambda: [("PLACE", b"")]
    root = mkadt.build(seed=bytes(64), qemu=True, highmem=True)
    text, number = mkadt.cstr, mkadt.u32
    handles = iter(range(5000, 6000))

    def name(node):
        return next(value for key, _, value in node.props if key == "name")[:-1].decode()

    def find(*path):
        node = root
        for part in path:
            node = next(kid for kid in node.children if name(kid) == part)
        return node

    def put(node, key, value):
        node.props = [prop for prop in node.props if prop[0] != key] + [(key, 0, value)]

    def add(node, new, *props):
        node.children = node.children + [mkadt.node(new, [("AAPL,phandle", number(next(handles)))] + list(props))]

    chosen = find("chosen")
    put(chosen, "mac-address-wifi0", WIFI)
    put(chosen, "mac-address-bluetooth0", BLUETOOTH)
    put(chosen, "chip-id", number(chip))
    put(chosen, "display-scale", number(SCALE))
    if board == "n51ap":
        put(chosen, "crypto-hash-method", text("sha1"))
    if board == "n69ap":
        # CoreVideo of iOS 14 ends without this name of the chip, which Apple's boot loader fills in.
        put(root, "platform-name", b"s8003".ljust(32, b"\0"))
        # iOS 13 mounts the volumes that the tree names, and stops without a list. There is only the one that it started from.
        add(root, "filesystems")
        add(find("filesystems"), "fstab", ("max_fs_entries", number(0)), ("os_env_type", number(0)))
    add(find("arm-io"), "wlan", ("local-mac-address", WIFI))
    add(find("arm-io"), "bluetooth", ("local-mac-address", BLUETOOTH))
    put(find("arm-io", "disp0"), "canvas-width", number(width))
    put(find("arm-io", "disp0"), "canvas-height", number(height))
    put(find("buttons"), "home-button-type", number(0))
    product = find("product")
    product.props = [prop for prop in product.props if prop[0] != "PLACE"]
    if system == "16":
        # These count instead of what the iPhone 8's firmware says.
        put(product, "product-name", text("iPhone SE"))
        put(product, "product-description", text("iPhone SE (1st generation)"))
        put(product, "compatible-device-fallback", text("iPhone8,1"))
        put(product, "artwork-device-subtype", number(568))
    put(root, "serial-number", b"QEMU00000001".ljust(32, b"\0"))
    put(root, "compatible", b"".join(map(text, (board.upper(), model, "xiaomi,sweet", "qcom,sm7150", "AppleARM"))))
    put(root, "model", text(model))
    put(root, "target-type", text(board[:-2].upper()))
    put(root, "target-sub-type", text(board.upper()))
    with open(output, "wb") as file:
        file.write(adt.serialize(root))


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] not in DEVICES:
        sys.exit(__doc__)
    main(*sys.argv[1:])
