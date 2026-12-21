#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.9"
# dependencies = ["pillow>=10"]
# ///
"""Frame raw simulator screenshots into App Store marketing shots.

One command between "I captured screens" and "I can run upload_shots":
each raw PNG becomes a store-sized canvas with a headline over a dark
gradient and the screenshot inset below it, rounded and shadowed.

Usage:
  frame-shots.py --raw <dir of PNGs> --out <dir> [--captions captions.txt]
                 [--size 1320x2868 | <preset>] [--bg 0B0912] [--accent E8720C]

Presets (hq #944, iPhone Duo; Apple's sizes read 2026-12-20):
  duo-inner 2007x2853, duo-inner-wide 2853x2007,
  duo-outer 1398x2034, duo-outer-wide 2034x1398.
A canvas wider than tall puts the headline in a column beside the shot
instead of above it.

captions.txt: one line per shot, "filename_stem|Headline text".
A stem with no line gets no headline, just the framed screenshot.
"""
import argparse
import pathlib
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont


PRESETS = {
    "duo-inner": (2007, 2853),
    "duo-inner-wide": (2853, 2007),
    "duo-outer": (1398, 2034),
    "duo-outer-wide": (2034, 1398),
}


def parse_size(s):
    """'duo-inner' or '1320x2868' -> (w, h)."""
    key = s.strip().lower()
    if key in PRESETS:
        return PRESETS[key]
    try:
        w, h = (int(x) for x in key.split("x"))
    except ValueError:
        raise SystemExit(f"--size must be WxH or one of {', '.join(PRESETS)}; got {s!r}")
    if w <= 0 or h <= 0:
        raise SystemExit(f"--size must be positive; got {s!r}")
    return w, h


def hex_rgb(s):
    s = s.lstrip("#")
    return tuple(int(s[i:i + 2], 16) for i in (0, 2, 4))


def font(size):
    for name in ("/System/Library/Fonts/SFNSRounded.ttf",
                 "/System/Library/Fonts/SFNS.ttf",
                 "/System/Library/Fonts/Helvetica.ttc"):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            continue
    return ImageFont.load_default()


def background(size, bg):
    W, H = size
    canvas = Image.new("RGB", (W, H), bg)
    draw = ImageDraw.Draw(canvas)
    # vertical gradient: bg at top -> slightly lifted at bottom
    top, bottom = bg, tuple(min(255, c + 14) for c in bg)
    for y in range(H):
        t = y / H
        row = tuple(int(top[i] + (bottom[i] - top[i]) * t) for i in range(3))
        draw.line([(0, y), (W, y)], fill=row)
    return canvas, draw


def wrap(draw, headline, f, max_w):
    # " / " in a caption forces a line break; each part still wraps.
    lines = []
    for part in headline.split(" / "):
        line = ""
        for w in part.split():
            probe = (line + " " + w).strip()
            if draw.textlength(probe, font=f) > max_w and line:
                lines.append(line); line = w
            else:
                line = probe
        lines.append(line)
    return lines


def paste_shot(canvas, shot, x, y, radius):
    """The screenshot, rounded and shadowed, with its top-left at (x, y)."""
    W, H = canvas.size
    mask = Image.new("L", shot.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, shot.width, shot.height],
                                           radius=radius, fill=255)
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [x - 8, y - 4, x + shot.width + 8, y + shot.height + 12],
        radius=radius, fill=(0, 0, 0, 140))
    shadow = shadow.filter(ImageFilter.GaussianBlur(24))
    canvas.paste(shadow, (0, 0), shadow)
    canvas.paste(shot, (x, y), mask)


def frame_wide(raw, out_path, size, bg, accent, headline, scale=1.0):
    """Landscape canvas: headline in a left column, the shot on the right,
    whole and vertically centred (a wide shot would bleed off the side)."""
    W, H = size
    canvas, draw = background(size, bg)
    has_text = bool(headline)
    shot_box_w = int(W * (0.58 if has_text else 0.9))
    shot_box_h = int(H * 0.86)
    shot = Image.open(raw).convert("RGB")
    ratio = min(shot_box_w / shot.width, shot_box_h / shot.height)
    shot = shot.resize((max(1, int(shot.width * ratio)), max(1, int(shot.height * ratio))), Image.LANCZOS)
    radius = int(min(W, H) * 0.04)
    if has_text:
        col_x, col_w = int(W * 0.05), int(W * 0.32)
        # Shrink the headline until every line fits the column and the block
        # fits the height (a long word cannot wrap, so it must get smaller).
        k = scale
        while True:
            f = font(max(8, int(H * 0.07 * k)))
            lines = wrap(draw, headline, f, col_w)
            step = int(H * 0.085 * k)
            widest = max(draw.textlength(ln, font=f) for ln in lines)
            if (widest <= col_w and step * len(lines) <= H * 0.8) or k < 0.2:
                break
            k *= 0.9
        y = (H - step * len(lines)) // 2
        for ln in lines:
            draw.text((col_x, y), ln, font=f, fill=(240, 236, 228))
            y += step
        tw = draw.textlength(lines[-1], font=f)
        draw.rectangle([col_x, y + 6, col_x + tw, y + 12], fill=accent)
        sx = int(W * 0.40) + (int(W * 0.56) - shot.width) // 2
    else:
        sx = (W - shot.width) // 2
    paste_shot(canvas, shot, sx, (H - shot.height) // 2, radius)
    canvas.save(out_path, "PNG")


def frame(raw, out_path, size, bg, accent, headline, scale=1.0):
    W, H = size
    if W > H:
        return frame_wide(raw, out_path, size, bg, accent, headline, scale)
    canvas, draw = background(size, bg)

    # headline block
    inset_top = int(H * 0.055)
    if headline:
        f = font(int(W * 0.062 * scale))
        lines = wrap(draw, headline, f, W * 0.86)
        y = inset_top
        for ln in lines:
            tw = draw.textlength(ln, font=f)
            draw.text(((W - tw) / 2, y), ln, font=f, fill=(240, 236, 228))
            y += int(W * 0.075 * scale)
        # accent underline, sized to the last line
        tw = draw.textlength(lines[-1], font=f)
        draw.rectangle([(W - tw) / 2, y + 6, (W + tw) / 2, y + 12], fill=accent)
        inset_top = y + int(H * 0.03)

    # the screenshot: scaled, rounded, shadowed, bottom-bled
    shot = Image.open(raw).convert("RGB")
    target_w = int(W * 0.86)
    ratio = target_w / shot.width
    shot = shot.resize((target_w, int(shot.height * ratio)), Image.LANCZOS)
    radius = int(W * 0.055)
    mask = Image.new("L", shot.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, shot.width, shot.height],
                                           radius=radius, fill=255)
    sx = (W - shot.width) // 2
    # soft shadow
    shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    ImageDraw.Draw(shadow).rounded_rectangle(
        [sx - 8, inset_top + 10, sx + shot.width + 8, inset_top + shot.height + 26],
        radius=radius, fill=(0, 0, 0, 140))
    shadow = shadow.filter(ImageFilter.GaussianBlur(24))
    canvas.paste(shadow, (0, 0), shadow)
    canvas.paste(shot, (sx, inset_top + 14), mask)

    canvas.save(out_path, "PNG")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raw", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--captions")
    ap.add_argument("--size", default="1320x2868",
                    help="WxH, or a preset: " + ", ".join(PRESETS))
    ap.add_argument("--bg", default="0B0912")
    ap.add_argument("--accent", default="E8720C")
    ap.add_argument("--headline-scale", type=float, default=1.0,
                    help="multiply the headline size; App Store shots read best around 1.5")
    args = ap.parse_args()

    size = parse_size(args.size)
    bg, accent = hex_rgb(args.bg), hex_rgb(args.accent)
    captions = {}
    if args.captions:
        for line in pathlib.Path(args.captions).read_text().splitlines():
            if "|" in line:
                k, v = line.split("|", 1)
                captions[k.strip()] = v.strip()

    raw_dir, out_dir = pathlib.Path(args.raw), pathlib.Path(args.out)
    out_dir.mkdir(parents=True, exist_ok=True)
    pngs = sorted(raw_dir.glob("*.png"))
    if not pngs:
        sys.exit(f"no PNGs in {raw_dir}")
    for p in pngs:
        frame(p, out_dir / p.name, size, bg, accent, captions.get(p.stem, ""), args.headline_scale)
        print(f"framed {p.name}")


if __name__ == "__main__":
    main()
