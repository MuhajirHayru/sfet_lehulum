#!/usr/bin/env python3
"""Generate the sfet_lehulum launcher icons (gold scissors on purple).

Run from the project root:

    python3 tool/make_app_icon.py
    dart run flutter_launcher_icons     # writes the mipmap / AppIcon sets

Outputs (both committed):
    assets/icon/sfet_icon.png             iOS + legacy Android icon (opaque)
    assets/icon/sfet_icon_foreground.png  Android adaptive foreground (alpha)

Only Pillow is needed:  pip install pillow
"""
from __future__ import annotations

from PIL import Image, ImageDraw

SIZE = 1024
S = 4  # supersampling factor for smooth edges

PURPLE = (0x35, 0x10, 0x44)
PURPLE_DARK = (0x21, 0x0B, 0x2B)
GOLD = (0xD6, 0xA6, 0x3A)

OUT_ICON = "assets/icon/sfet_icon.png"
OUT_FOREGROUND = "assets/icon/sfet_icon_foreground.png"


def _v(x: float, y: float) -> tuple[float, float]:
    return (x * S, y * S)


def draw_scissors(draw: ImageDraw.ImageDraw, cx: float, cy: float,
                  height: float, color) -> None:
    """Open scissors, centered on (cx, cy), `height` pixels tall.

    All geometry is expressed in units of the scissors height so the glyph
    scales to any icon size.
    """
    h = height
    pivot = (cx, cy - 0.02 * h)
    tips = [(cx - 0.33 * h, cy - 0.50 * h), (cx + 0.33 * h, cy - 0.50 * h)]
    rings = [(cx - 0.29 * h, cy + 0.36 * h), (cx + 0.29 * h, cy + 0.36 * h)]

    def stroke(p, q, width):
        draw.line([_v(*p), _v(*q)], fill=color, width=int(width * S))
        r = width * S / 2
        for x, y in (_v(*p), _v(*q)):
            draw.ellipse([x - r, y - r, x + r, y + r], fill=color)

    # Handles: shank from the pivot down to the outer edge of each ring
    # (so the ring stays hollow), then the ring itself.
    ring_radius = 0.125 * h
    for ring in rings:
        dx, dy = ring[0] - pivot[0], ring[1] - pivot[1]
        length = (dx * dx + dy * dy) ** 0.5
        end = (ring[0] - dx / length * ring_radius * 0.9,
               ring[1] - dy / length * ring_radius * 0.9)
        stroke(pivot, end, 0.075 * h)
    for rx, ry in rings:
        box = [_v(rx - ring_radius, ry - ring_radius),
               _v(rx + ring_radius, ry + ring_radius)]
        draw.ellipse(box, outline=color, width=int(0.048 * h * S))

    # Blades: taper from a wide base at the pivot to a sharp tip.
    for tip in tips:
        dx, dy = tip[0] - pivot[0], tip[1] - pivot[1]
        length = (dx * dx + dy * dy) ** 0.5
        nx, ny = -dy / length, dx / length  # unit normal
        w = 0.062 * h
        pts = [
            (pivot[0] + nx * w, pivot[1] + ny * w),
            (pivot[0] + dx * 0.55 + nx * w * 0.62,
             pivot[1] + dy * 0.55 + ny * w * 0.62),
            tip,
            (pivot[0] + dx * 0.55 - nx * w * 0.62,
             pivot[1] + dy * 0.55 - ny * w * 0.62),
            (pivot[0] - nx * w, pivot[1] - ny * w),
        ]
        draw.polygon([_v(*p) for p in pts], fill=color)

    # Pivot screw.
    r = 0.052 * h
    draw.ellipse([_v(pivot[0] - r, pivot[1] - r),
                  _v(pivot[0] + r, pivot[1] + r)], fill=color)
    r = 0.024 * h
    draw.ellipse([_v(pivot[0] - r, pivot[1] - r),
                  _v(pivot[0] + r, pivot[1] + r)], fill=PURPLE_DARK)


def _gradient_background() -> Image.Image:
    """Purple -> darker purple vertical gradient, supersampled."""
    top, bottom = PURPLE, PURPLE_DARK
    img = Image.new("RGB", (1, SIZE * S))
    px = img.load()
    for y in range(SIZE * S):
        t = y / (SIZE * S - 1)
        px[0, y] = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
    return img.resize((SIZE * S, SIZE * S), Image.BILINEAR)


def main_icon() -> None:
    """Opaque square used by iOS and legacy Android launchers."""
    img = _gradient_background()
    draw = ImageDraw.Draw(img)
    # Geometry is given in final pixel units; draw_scissors supersamples it.
    draw_scissors(draw, SIZE / 2, SIZE / 2, SIZE * 0.56, GOLD)
    img = img.resize((SIZE, SIZE), Image.LANCZOS)
    img.save(OUT_ICON, optimize=True)
    print("wrote", OUT_ICON)


def adaptive_foreground() -> None:
    """Transparent layer for Android 8+ adaptive icons.

    flutter_launcher_icons wraps this layer in a 16% inset, so the glyph is
    drawn at 60% of the canvas: after the inset it fills about 60% of the
    visible (masked) area and can never be clipped by a launcher mask.
    """
    img = Image.new("RGBA", (SIZE * S, SIZE * S), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    draw_scissors(draw, SIZE / 2, SIZE / 2, SIZE * 0.60, GOLD)
    img = img.resize((SIZE, SIZE), Image.LANCZOS)
    img.save(OUT_FOREGROUND, optimize=True)
    print("wrote", OUT_FOREGROUND)


if __name__ == "__main__":
    main_icon()
    adaptive_foreground()
