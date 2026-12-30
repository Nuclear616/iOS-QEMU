#!/usr/bin/env python3
"""Makes the device tree of the emulated iPhone 5s for iOS 11: what a kernel gets to know about its machine.

Usage: ASOFT_TOOLS=<asoft-ios>/tools make-tree.py <output>

It is asoft-ios's tree for QEMU's machine "virt" (mkadt.py, MIT) with the 5s's identity, screen and network adapters.
Apple's description of the product isn't in it: the app adds it from the firmware file, see ../disk/boot.c.
"""
import os
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.environ["ASOFT_TOOLS"])
import adt  # noqa: E402
import mkadt  # noqa: E402

WIDTH, HEIGHT, SCALE = 640, 1136, 2
WIFI, BLUETOOTH = b"\x02QEMU\x01", b"\x02QEMU\x02"


def main(output):
    mkadt.FB, mkadt.FB_W, mkadt.FB_H, mkadt.FB_STRIDE = 0x44000000, WIDTH, HEIGHT, WIDTH * 4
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
    put(chosen, "chip-id", number(0x8960))
    put(chosen, "display-scale", number(SCALE))
    put(chosen, "crypto-hash-method", text("sha1"))
    add(find("arm-io"), "wlan", ("local-mac-address", WIFI))
    add(find("arm-io"), "bluetooth", ("local-mac-address", BLUETOOTH))
    put(find("arm-io", "disp0"), "canvas-width", number(WIDTH))
    put(find("arm-io", "disp0"), "canvas-height", number(HEIGHT))
    put(find("buttons"), "home-button-type", number(0))
    product = find("product")
    product.props = [prop for prop in product.props if prop[0] != "PLACE"]
    put(root, "serial-number", b"QEMU00000001".ljust(32, b"\0"))
    put(root, "compatible", b"".join(map(text, ("N51AP", "iPhone6,1", "xiaomi,sweet", "qcom,sm7150", "AppleARM"))))
    put(root, "model", text("iPhone6,1"))
    put(root, "target-type", text("N51"))
    put(root, "target-sub-type", text("N51AP"))
    with open(output, "wb") as file:
        file.write(adt.serialize(root))


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
