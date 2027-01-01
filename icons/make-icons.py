#!/usr/bin/env python3
"""Draws the other icons of the app, which can be chosen in Settings > Theme > Customize: make-icons.py

They are the same phone as in Sources/Assets.xcassets/AppIcon.appiconset/icon.png. Needs Pillow."""
import json
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZE, FINE = 1024, 2
ASSETS = Path(__file__).resolve().parent.parent / "Sources/Assets.xcassets"


def color(value):
    return tuple(value >> shift & 0xFF for shift in (16, 8, 0))


def gradient(stops, slanted=False):
    """stops: (place from 0 to 1, color)..."""
    picture = Image.new("RGB", (SIZE, SIZE))
    pixels = picture.load()
    def at(place):
        for (low, one), (high, two) in zip(stops, stops[1:]):
            if place <= high:
                part = (place - low) / (high - low)
                return tuple(round(a + (b - a) * part) for a, b in zip(color(one), color(two)))
        return color(stops[-1][1])
    line = [at(i / (2 * SIZE - 2)) for i in range(2 * SIZE - 1)]
    for y in range(SIZE):
        for x in range(SIZE):
            pixels[x, y] = line[x + y if slanted else 2 * y]
    return picture


def mask(draw):
    picture = Image.new("L", (SIZE * FINE, SIZE * FINE))
    draw(ImageDraw.Draw(picture), FINE)
    return picture.resize((SIZE, SIZE), Image.LANCZOS)


def phone(pen, s):
    pen.rounded_rectangle((292 * s, 84 * s, 732 * s, 944 * s), 50 * s, fill=255)
    pen.rounded_rectangle((460 * s, 162 * s, 564 * s, 192 * s), 15 * s, fill=0)
    pen.rectangle((320 * s, 247 * s, 704 * s, 775 * s), fill=0)
    pen.ellipse((474 * s, 824 * s, 550 * s, 900 * s), fill=0)


def outline(pen, s):
    pen.rounded_rectangle((292 * s, 84 * s, 732 * s, 944 * s), 96 * s, fill=255)


def shine(pen, s):
    pen.ellipse((-778 * s, -1500 * s, 1802 * s, 520 * s), fill=255)


def glossy(light, upper, lower, glow):
    picture = gradient([(0, lower), (0.5, lower), (1, glow)])
    picture.paste(gradient([(0, light), (0.51, upper), (1, upper)]), mask=mask(shine))
    picture.paste((255, 255, 255), mask=mask(phone))
    return picture


def flat(first, second):
    picture = gradient([(0, first), (1, second)])
    picture.paste((255, 255, 255), mask=mask(phone))
    return picture


def glass():
    picture = gradient([(0, 0xAEEBF2), (0.45, 0x8FA9F5), (1, 0xB46CEB)], slanted=True)
    body = mask(outline)
    shadow = Image.new("L", (SIZE, SIZE))
    shadow.paste(body, (0, 22))
    picture = Image.composite(Image.new("RGB", (SIZE, SIZE), (40, 20, 90)), picture, shadow.filter(ImageFilter.GaussianBlur(34)).point(lambda v: v * 0.38))
    # What is behind it shines through, and its edges catch the light.
    behind = Image.blend(gradient([(0, 0xC9F5F8), (0.5, 0xB4C5FB), (1, 0xD0A2F5)], slanted=True), Image.new("RGB", (SIZE, SIZE), (255, 255, 255)), 0.42)
    picture.paste(behind, mask=body)
    inner = mask(lambda pen, s: pen.rounded_rectangle((299 * s, 91 * s, 725 * s, 937 * s), 89 * s, fill=255))
    edge = ImageChops.subtract(body, inner)
    picture.paste((255, 255, 255), mask=edge.point(lambda v: v * 0.95))
    picture.paste((255, 255, 255), mask=mask(lambda pen, s: pen.rounded_rectangle((330 * s, 200 * s, 694 * s, 800 * s), 34 * s, fill=255)).point(lambda v: v * 0.5))
    for shape in (lambda pen, s: pen.rounded_rectangle((455 * s, 134 * s, 569 * s, 158 * s), 12 * s, fill=255),
                  lambda pen, s: pen.ellipse((470 * s, 828 * s, 554 * s, 912 * s), fill=255)):
        picture.paste((255, 255, 255), mask=mask(shape).point(lambda v: v * 0.85))
    return picture


ICONS = {
    "red": lambda: glossy(0xFFB9B3, 0xE2453C, 0xB3150F, 0xE5392F),
    "graphite": lambda: glossy(0xB9B9BD, 0x55555A, 0x1E1E21, 0x48484D),
    "forest": lambda: glossy(0xC3E6B5, 0x5AA84A, 0x2C7325, 0x4FA043),
    "flat": lambda: flat(0x1AD6FD, 0x1D62F0),
    "glass": glass,
}

for name, draw in ICONS.items():
    folder = ASSETS / f"AppIcon-{name}.appiconset"
    folder.mkdir(exist_ok=True)
    draw().save(folder / "icon.png", optimize=True)
    (folder / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1}}, indent=2) + "\n")
