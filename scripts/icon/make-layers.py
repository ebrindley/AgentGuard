#!/usr/bin/env python3
"""Regenerate the Icon Composer layers for app/Resources/AppIcon.icon.

Reads the 1024 px art of profiles/opencode/assets/AgentGuard.icns (the
rounded tile on a white margin that the macOS 15 icon keeps) and writes:

  <assets>/shield.png  the green shield with its `>_` glyph on a transparent
                       1024 x 1024 canvas, scaled about the centre so the
                       shield keeps its size relative to the tile
  stdout               the two sRGB stops for the icon.json background fill
  preview PNGs         full-bleed square and squircle-masked, with --preview

The generator needs Pillow and numpy:

  python3 -m venv /tmp/agentguard-icon-venv
  /tmp/agentguard-icon-venv/bin/pip install pillow numpy
  /tmp/agentguard-icon-venv/bin/python scripts/icon/make-layers.py \\
      --assets app/Resources/AppIcon.icon/Assets --preview /tmp/agentguard-icon-preview
"""
import argparse
import os
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

SIZE = 1024
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ICNS = os.path.join(ROOT, "profiles/opencode/assets/AgentGuard.icns")


def extract_art(icns):
    """The 1024 px representation of the icns, as an RGB array."""
    with tempfile.TemporaryDirectory(prefix="agentguard-icon.") as tmp:
        subprocess.run(["iconutil", "-c", "iconset", icns, "-o", os.path.join(tmp, "ag.iconset")], check=True)
        img = Image.open(os.path.join(tmp, "ag.iconset", "icon_512x512@2x.png")).convert("RGB")
        img.load()
    return np.array(img).astype(np.float64)


def tile_box(art):
    """Bounding box of the tile: everything that is not the white margin."""
    ys, xs = np.where(art.sum(axis=2) < 600)
    return xs.min(), xs.max() + 1, ys.min(), ys.max() + 1


def hole_filled(mask):
    """Mask with every region it encloses (the glyph) filled in."""
    img = Image.fromarray((mask * 255).astype(np.uint8)).copy()  # fromarray is read-only
    ImageDraw.floodfill(img, (0, 0), 128, thresh=0)
    return np.array(img) != 128


def morph(mask, op, radius):
    img = Image.fromarray((mask * 255).astype(np.uint8))
    f = ImageFilter.MaxFilter if op == "dilate" else ImageFilter.MinFilter
    return np.array(img.filter(f(2 * radius + 1))) > 127


def shield_layer(art, bg):
    """RGBA array of the shield at its original size and position.

    The shield edge is antialiased against the tile gradient bg. Alpha there is
    recovered from the green channel and the colour is un-blended, so the layer
    composites back onto the gradient to the original pixels.
    """
    r, g = art[..., 0], art[..., 1]
    x0, x1, y0, y1 = tile_box(art)
    inside_tile = np.zeros(r.shape, bool)
    inside_tile[y0 + 6:y1 - 6, x0 + 6:x1 - 6] = True
    greenness = g - r
    outline = hole_filled((greenness > 60) & inside_tile)
    core = morph(outline, "erode", 4)
    band = morph(outline, "dilate", 4) & ~core

    alpha = core.astype(np.float64)
    color = art.copy()
    cy, cx = np.where(core)
    for y, x in zip(*np.where(band)):
        # Nearest solid shield pixel gives the colour this edge pixel blends toward.
        win = (abs(cy - y) <= 8) & (abs(cx - x) <= 8)
        if not win.any():
            continue
        k = np.argmin((cy[win] - y) ** 2 + (cx[win] - x) ** 2)
        fg = art[cy[win][k], cx[win][k]]
        under = bg[y, x]
        a = np.clip((art[y, x, 1] - under[1]) / (fg[1] - under[1]), 0.0, 1.0)
        alpha[y, x] = a
        if a > 0.02:
            color[y, x] = np.clip((art[y, x] - (1 - a) * under) / a, 0, 255)
    out = np.zeros((SIZE, SIZE, 4), np.float64)
    out[..., :3] = color
    out[..., 3] = alpha * 255.0
    return out, (x0, x1, y0, y1)


def scale_about_centre(layer, factor):
    """Scale an RGBA array about the canvas centre without colour fringes."""
    a = layer[..., 3:4] / 255.0
    pre = np.concatenate([layer[..., :3] * a, layer[..., 3:4]], axis=2)
    n = int(round(SIZE * factor))
    off = (n - SIZE) // 2
    chans = []
    for c in range(4):
        im = Image.fromarray(pre[..., c].astype(np.float32)).resize((n, n), Image.LANCZOS)
        chans.append(np.array(im.crop((off, off, off + SIZE, off + SIZE))))
    pre = np.stack(chans, axis=2)
    alpha = np.clip(pre[..., 3], 0, 255)
    rgb = np.where(alpha[..., None] > 0.5, pre[..., :3] / np.maximum(alpha[..., None] / 255.0, 1e-6), 0)
    out = np.dstack([np.clip(rgb, 0, 255), alpha])
    return Image.fromarray(np.rint(out).astype(np.uint8))


def gradient_stops(art, box):
    """Gradient stops for the full canvas.

    The tile colour is read near its top and bottom edge, where the shield is
    not, and extended linearly to the canvas edges, so the fill needs no
    assumption about how a gradient behaves beyond its stops.
    """
    _, _, y0, y1 = box
    ya, yb = y0 + 8, y1 - 8
    ca, cb = art[ya, SIZE // 2], art[yb, SIZE // 2]
    slope = (cb - ca) / float(yb - ya)
    return np.clip(ca - slope * ya, 0, 255), np.clip(ca + slope * (SIZE - ya), 0, 255)


def background(top, bottom):
    """Full-bleed vertical gradient from the canvas top to its bottom."""
    t = (np.arange(SIZE) + 0.5) / SIZE
    rows = top[None, :] * (1 - t[:, None]) + bottom[None, :] * t[:, None]
    return np.repeat(rows[:, None, :], SIZE, axis=1)


def squircle_mask():
    """Rounded square approximating the macOS icon shape (preview only; the
    system applies the real mask), antialiased 4x."""
    ss = 4
    mask = Image.new("L", (SIZE * ss, SIZE * ss), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, SIZE * ss - 1, SIZE * ss - 1), radius=int(0.2237 * SIZE * ss), fill=255)
    return mask.resize((SIZE, SIZE), Image.LANCZOS)


def srgb(c):
    return "srgb:%.5f,%.5f,%.5f,1.00000" % tuple(v / 255.0 for v in c)


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--icns", default=ICNS)
    ap.add_argument("--assets", required=True, help="folder that receives shield.png")
    ap.add_argument("--preview", help="folder for full-bleed and squircle preview PNGs")
    args = ap.parse_args()

    art = extract_art(args.icns)
    box = tile_box(art)
    x0, x1, y0, y1 = box
    top, bottom = gradient_stops(art, box)
    bg_array = background(top, bottom)
    layer, _ = shield_layer(art, bg_array)
    factor = SIZE / float(x1 - x0)
    fg = scale_about_centre(layer, factor)
    os.makedirs(args.assets, exist_ok=True)
    fg.save(os.path.join(args.assets, "shield.png"), optimize=True)

    print("tile box x %d..%d y %d..%d, scale %.4f" % (x0, x1, y0, y1, factor), file=sys.stderr)
    print("fill start %s" % srgb(top))
    print("fill stop  %s" % srgb(bottom))

    if args.preview:
        os.makedirs(args.preview, exist_ok=True)
        bg = Image.fromarray(np.rint(bg_array).astype(np.uint8)).convert("RGBA")
        full = Image.alpha_composite(bg, fg)
        full.save(os.path.join(args.preview, "AppIcon-fullbleed-1024.png"))
        masked = full.copy()
        masked.putalpha(squircle_mask())
        masked.save(os.path.join(args.preview, "AppIcon-squircle-1024.png"))
        # The unscaled layer over the gradient should reproduce the old art.
        back = Image.alpha_composite(bg, Image.fromarray(np.rint(layer).astype(np.uint8)))
        diff = np.abs(np.array(back.convert("RGB")).astype(int) - art.astype(int))
        shield = layer[..., 3] > 0
        print("recomposite diff on shield: max %d, mean %.3f" % (diff[shield].max(), diff[shield].mean()), file=sys.stderr)


if __name__ == "__main__":
    main()
