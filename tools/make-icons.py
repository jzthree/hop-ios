#!/usr/bin/env python3
"""The app icon from hop's master drawing (hop2/macos/Resources/icon.svg).

    python3 tools/make-icons.py [path/to/icon-source.png]

Writes the three 1024 px images of AppIcon.appiconset. iOS refuses an icon
with an alpha channel, so each is flattened onto its background:
  icon-1024.png         the master, flattened on #1e1740
  icon-1024-dark.png    the same dots on a darker ground, for dark mode
  icon-1024-tinted.png  grey dots on black; iOS tints by brightness, so the
                        front dot is white and the agents a step down
The dark and tinted ones are drawn here from the master's geometry, which
is repeated below; keep it in step with icon.svg.
"""
import os
import sys

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "Sources", "HopSpike", "Assets.xcassets", "AppIcon.appiconset")
SRC = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser("~/Code/hop2/macos/Resources/icon-source.png")

# icon.svg: viewBox 0 0 100 100, translate(50 50) scale(0.82) translate(-51.5 -50)
DOTS = [  # cx, cy, r, colour, tinted grey
    (74, 50, 12, "#ffffff", 255),
    (50.5, 30, 10.2, "#a98bff", 215),
    (50.5, 70, 10.2, "#2fc4b2", 215),
    (28, 14, 8.4, "#ffb547", 180),
    (28, 86, 8.4, "#5b9bff", 180),
]
GROUND = "#1e1740"
DARK_GROUND = "#0d0a1c"


def draw(ground, tinted=False, size=1024, ss=4):
    big = size * ss
    im = Image.new("RGB", (big, big), ground)
    d = ImageDraw.Draw(im)
    k = big / 100
    for cx, cy, r, colour, grey in DOTS:
        x = ((cx - 51.5) * 0.82 + 50) * k
        y = ((cy - 50) * 0.82 + 50) * k
        rr = r * 0.82 * k
        d.ellipse((x - rr, y - rr, x + rr, y + rr), fill=(grey, grey, grey) if tinted else colour)
    return im.resize((size, size), Image.LANCZOS)


def main():
    src = Image.open(SRC).convert("RGBA")
    if src.size != (1024, 1024):
        src = src.resize((1024, 1024), Image.LANCZOS)
    flat = Image.new("RGB", src.size, GROUND)
    flat.paste(src, mask=src.split()[3])
    # The drawing here must match the master, or dark mode shows another mark.
    mine = draw(GROUND)
    a, b = flat.tobytes(), mine.tobytes()
    diff = sum(abs(x - y) for x, y in zip(a, b)) / len(a)
    if diff > 2.0:
        sys.exit(f"the master no longer matches the dots drawn here (mean difference {diff:.2f}); update DOTS")
    flat.save(os.path.join(OUT, "icon-1024.png"))
    draw(DARK_GROUND).save(os.path.join(OUT, "icon-1024-dark.png"))
    draw("#000000", tinted=True).save(os.path.join(OUT, "icon-1024-tinted.png"))
    print(f"wrote 3 icons (master vs drawing: mean difference {diff:.2f})")


if __name__ == "__main__":
    main()
