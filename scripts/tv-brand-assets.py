#!/usr/bin/env python3
"""Render the tvOS app icon and top shelf images from the imbue.icon layers.

tvOS can't read Icon Composer files, so this flattens the same SVGs into a
layered brand assets collection: the backdrop at the back, the mark's shadow in
the middle, and the whole mark in front, so the focus parallax lifts it off the
background. It uses the dark appearance fills, the same ones ImbueMark draws in
the app, over the neutral near-black iOS gives the icon in dark mode.

Needs rsvg-convert and Pillow. Run from anywhere; rerun when the icon changes.
"""
import io
import json
import shutil
import subprocess
from pathlib import Path

from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
SVGS = ROOT / "App/imbue.icon/Assets"
OUT = ROOT / "App/Assets.xcassets/imbue-tv.brandassets"
INFO = {"author": "xcode", "version": 1}

# 8-bit sRGB, top and bottom of the dark backdrop, sampled from
# `ictool imbue.icon --export-image --platform iOS --rendition Dark`.
BACKDROP = ((33, 33, 33), (17, 17, 17))
PLAY = ("0-play", (0.149, 0.206, 0.461), 1.0)
WASHES = [  # bottom to top
    ("1-first-wash", (0.231, 0.311, 0.741), 0.55),
    ("2-second-wash", (0.324, 0.416, 0.849), 0.75),
    ("3-third-wash", (0.448, 0.542, 0.914), 0.9),
    ("4-saturated", (0.636, 0.718, 0.96), 1.0),
]


def srgb(p3):
    """Display P3 to 8-bit sRGB, clamped; every fill here sits inside sRGB anyway."""
    lin = [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in p3]
    m = [(1.2249, -0.2247, 0.0), (-0.0420, 1.0419, 0.0), (-0.0197, -0.0786, 1.0979)]
    out = []
    for row in m:
        v = min(max(sum(a * b for a, b in zip(row, lin)), 0.0), 1.0)
        v = v * 12.92 if v <= 0.0031308 else 1.055 * v ** (1 / 2.4) - 0.055
        out.append(round(v * 255))
    return tuple(out)


def mask(name, side):
    png = subprocess.run(
        ["rsvg-convert", "-w", str(side), "-h", str(side), SVGS / f"{name}.svg"],
        check=True, capture_output=True,
    ).stdout
    return Image.open(io.BytesIO(png)).getchannel("A")


def layer(layers, size, art):
    """Transparent canvas with the given layers tinted and stacked, the art square centred."""
    w, h = size
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    offset = ((w - art) // 2, (h - art) // 2)
    for name, color, opacity in layers:
        a = mask(name, art).point(lambda v: round(v * opacity))
        tint = Image.new("RGBA", (art, art), srgb(color) + (255,))
        tint.putalpha(a)
        canvas.alpha_composite(tint, offset)
    return canvas


def shadow(size, art):
    """The mark's soft drop shadow, like the icon's neutral 25% group shadow, on a layer of its own."""
    w, h = size
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    a = mask(PLAY[0], art).point(lambda v: round(v * 0.25)).filter(ImageFilter.GaussianBlur(art * 0.025))
    ink = Image.new("RGBA", (art, art), (0, 0, 0, 255))
    ink.putalpha(a)
    canvas.alpha_composite(ink, ((w - art) // 2, (h - art) // 2 + round(art * 0.02)))
    return canvas


def background(size):
    top, bottom = BACKDROP
    ramp = Image.linear_gradient("L").resize(size)  # black at the top, white at the bottom
    return Image.composite(Image.new("RGBA", size, bottom + (255,)), Image.new("RGBA", size, top + (255,)), ramp)


def write_json(path, obj):
    path.mkdir(parents=True, exist_ok=True)
    (path / "Contents.json").write_text(json.dumps(obj, indent=2) + "\n")


def imageset(path, base, scales, render):
    images = []
    for scale in scales:
        size = (base[0] * scale, base[1] * scale)
        filename = f"{path.stem.replace(' ', '-').lower()}@{scale}x.png"
        path.mkdir(parents=True, exist_ok=True)
        render(size).save(path / filename, optimize=True)
        images.append({"filename": filename, "idiom": "tv", "scale": f"{scale}x"})
    write_json(path, {"images": images, "info": INFO})


def icon(name, base, scales):
    stack = OUT / f"{name}.imagestack"
    art = lambda size: size[1]  # the 1024 square fits the icon's height
    # Parallax moves each layer its own amount, so the washes stay on the triangle they're cut to; the
    # shadow underneath is what gets to drift.
    parts = {
        "Front": lambda size: layer([PLAY, *WASHES], size, art(size)),
        "Middle": lambda size: shadow(size, art(size)),
        "Back": background,
    }
    for part, render in parts.items():
        lay = stack / f"{part}.imagestacklayer"
        write_json(lay, {"info": INFO})
        imageset(lay / "Content.imageset", base, scales, render)
    write_json(stack, {"info": INFO, "layers": [{"filename": f"{p}.imagestacklayer"} for p in parts]})


def top_shelf(name, base):
    def render(size):
        canvas = background(size)
        art = round(size[1] * 0.9)
        canvas.alpha_composite(layer([PLAY, *WASHES], size, art))
        return canvas

    imageset(OUT / f"{name}.imageset", base, [1, 2], render)


shutil.rmtree(OUT, ignore_errors=True)
icon("App Icon", (400, 240), [1, 2])
icon("App Icon - App Store", (1280, 768), [1])
top_shelf("Top Shelf Image", (1920, 720))
top_shelf("Top Shelf Image Wide", (2320, 720))
write_json(OUT, {
    "assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ],
    "info": INFO,
})
