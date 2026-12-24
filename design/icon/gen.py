#!/usr/bin/env python3
"""Generate Tomat's app icon and menu bar template.

Layout is the one the owner approved (full-bleed Midnight amp, pilot light
top-left, arched VU, three knobs). macOS 26 applies the squircle mask, so the
artwork fills the canvas edge to edge with no transparent margin and no
pre-baked inner squircle. Materials match Midnight in Sources/Tomat:

  body     Theme.midnight.frame     #131313 tolex, a little lighter at the top
  brass    Brass.light/mid/deep     #FADE99 #D4A85C #805C26, mark #452E0F
  jewel    Theme.midnight.alarm     #DB241F
  face     Radio dial glass         #FFF7DB → #F5E4BA
  needle   Radio.needle             #E64533
  ticks    Radio dial ink           #382F26

Smaller PNGs keep that drawing but thicken strokes that would fall under a
pixel, so the needle still reads at 16px. Tomat.svg is the 1024 master;
Tomat_small.svg is the simplified meter used for 16 and 32pt.

Run from anywhere:  python3 design/icon/gen.py
Needs cairosvg and Pillow.
"""

import math
import struct
import sys
from io import BytesIO
from pathlib import Path

import cairosvg
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
APPICON = ROOT / "App" / "Resources" / "Assets.xcassets" / "AppIcon.appiconset"

# Full-bleed canvas: macOS 26 masks the icon, so the drawing is not inset.
OX, OY, SCALE = 0.0, 0.0, 1.0


def squircle(cx, cy, h, n=5.0, steps=180):
    pts = []
    for i in range(steps):
        t = 2 * math.pi * i / steps
        c, s = math.cos(t), math.sin(t)
        x = cx + h * math.copysign(abs(c) ** (2 / n), c)
        y = cy + h * math.copysign(abs(s) ** (2 / n), s)
        pts.append(f"{x:.1f},{y:.1f}")
    return "M" + " L".join(pts) + "Z"


def window(x0, x1, yb, ys, yt, r):
    """Flat bottom, rounded lower corners, elliptical arch. y grows downward."""
    rx = (x1 - x0) / 2
    ry = ys - yt
    return (
        f"M{x0 + r:.1f},{yb:.1f} L{x1 - r:.1f},{yb:.1f} "
        f"Q{x1:.1f},{yb:.1f} {x1:.1f},{yb - r:.1f} L{x1:.1f},{ys:.1f} "
        f"A{rx:.1f},{ry:.1f} 0 0 0 {x0:.1f},{ys:.1f} "
        f"L{x0:.1f},{yb - r:.1f} Q{x0:.1f},{yb:.1f} {x0 + r:.1f},{yb:.1f}Z"
    )


def px_per_unit(out_px):
    return SCALE * out_px / 1024.0


def at_least(design, min_px, out_px):
    """Keep the designed stroke, but don't let it rasterize thinner than min_px."""
    return max(design, min_px / px_per_unit(out_px))


DEFS = """
<radialGradient id="softglow">
  <stop offset="0.45" stop-color="#DB241F" stop-opacity="0.55"/>
  <stop offset="0.7" stop-color="#DB241F" stop-opacity="0.18"/>
  <stop offset="1" stop-color="#DB241F" stop-opacity="0"/>
</radialGradient>
<linearGradient id="body" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#1C1C1C"/>
  <stop offset="0.42" stop-color="#131313"/>
  <stop offset="1" stop-color="#0C0C0C"/>
</linearGradient>
<linearGradient id="bevel" x1="0" y1="0" x2="1" y2="0">
  <stop offset="0" stop-color="#3A3A3A"/>
  <stop offset="0.55" stop-color="#2A2A2A"/>
  <stop offset="1" stop-color="#1C1C1C"/>
</linearGradient>
<linearGradient id="bez" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#242424"/>
  <stop offset="0.18" stop-color="#0A0A0A"/>
  <stop offset="1" stop-color="#141414"/>
</linearGradient>
<linearGradient id="lip" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#ffffff" stop-opacity="0.50"/>
  <stop offset="0.32" stop-color="#ffffff" stop-opacity="0.07"/>
  <stop offset="0.55" stop-color="#ffffff" stop-opacity="0"/>
</linearGradient>
<linearGradient id="well" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#000000" stop-opacity="0.20"/>
  <stop offset="0.14" stop-color="#000000" stop-opacity="0"/>
</linearGradient>
<linearGradient id="face" x1="0" y1="0" x2="0" y2="1">
  <stop offset="0" stop-color="#FFF7DB"/>
  <stop offset="1" stop-color="#F5E4BA"/>
</linearGradient>
<radialGradient id="jewel" cx="0.38" cy="0.34" r="0.72">
  <stop offset="0" stop-color="#FF8C84"/>
  <stop offset="0.28" stop-color="#F0473C"/>
  <stop offset="0.62" stop-color="#DB241F"/>
  <stop offset="1" stop-color="#861410"/>
</radialGradient>
<radialGradient id="brass" cx="0.35" cy="0.30" r="0.78">
  <stop offset="0" stop-color="#FADE99"/>
  <stop offset="0.42" stop-color="#D4A85C"/>
  <stop offset="1" stop-color="#805C26"/>
</radialGradient>
<filter id="ground" x="-35%" y="-35%" width="170%" height="180%">
  <feGaussianBlur stdDeviation="14"/>
</filter>
<filter id="kblur" x="-60%" y="-60%" width="220%" height="220%">
  <feGaussianBlur stdDeviation="8"/>
</filter>
<filter id="gblur" x="-80%" y="-80%" width="260%" height="260%">
  <feGaussianBlur stdDeviation="16"/>
</filter>
"""


def grain(n=1100):
    """Sparse leather specks, same idea as Tolex. They vanish below ~256px."""
    seed = 0xC0FFEE
    parts = []
    for _ in range(n):
        seed = (seed * 1_664_525 + 1_013_904_223) & 0xFFFFFFFF
        x = (seed % 10_000) / 10_000 * 1000 + 12
        seed = (seed * 1_664_525 + 1_013_904_223) & 0xFFFFFFFF
        y = (seed % 10_000) / 10_000 * 1000 + 12
        op = 0.07 if seed % 3 == 0 else 0.032
        parts.append(
            f'<rect x="{x:.0f}" y="{y:.0f}" width="1.6" height="1.6" fill="#fff" opacity="{op}"/>'
        )
    return "\n".join(parts)


def ticks(cx, cy, radius, count, span_deg, major_every, long, short, thick, thin):
    lines = []
    for i in range(count):
        a = math.radians(-span_deg + (2 * span_deg * i / (count - 1)))
        big = major_every and i % major_every == 0
        r2 = radius - (long if big else short)
        w = thick if big else thin
        x1, y1 = cx + radius * math.sin(a), cy - radius * math.cos(a)
        x2, y2 = cx + r2 * math.sin(a), cy - r2 * math.cos(a)
        lines.append(
            f'<line x1="{x1:.2f}" y1="{y1:.2f}" x2="{x2:.2f}" y2="{y2:.2f}" '
            f'stroke="#382F26" stroke-width="{w:.2f}" stroke-linecap="butt"/>'
        )
    return "\n".join(lines)


def pilot(x, y, size):
    cx, cy = x + size / 2, y + size / 2
    # Cairo drops feGaussianBlur, so the old #gblur circle shipped as a hard disc.
    # A radial gradient fades without a filter. r=120 on the 113pt master jewel;
    # the small icon and the boosted 16px jewel use the same ratio.
    glow = size * 120 / 113
    return f"""
    <circle cx="{cx:.1f}" cy="{cy:.1f}" r="{glow:.1f}" fill="url(#softglow)"/>
    <rect x="{x:.1f}" y="{y:.1f}" width="{size:.1f}" height="{size:.1f}" rx="{size * 0.24:.1f}"
          fill="url(#jewel)" stroke="#6E100E" stroke-width="3"/>
    <ellipse cx="{x + size * 0.36:.1f}" cy="{y + size * 0.28:.1f}" rx="{size * 0.15:.1f}" ry="{size * 0.06:.1f}"
             fill="#fff" opacity="0.6"/>
    """


def knob(kx, ky, mark):
    """One brass disc. Highlight sits at 35%/30%, matching KnobStyle."""
    return f"""
    <circle cx="{kx}" cy="{ky + 14}" r="78" fill="#000" opacity="0.34" filter="url(#kblur)"/>
    <circle cx="{kx}" cy="{ky}" r="82" fill="url(#brass)"/>
    <circle cx="{kx}" cy="{ky}" r="80.5" fill="none" stroke="#805C26" stroke-opacity="0.75" stroke-width="2.5"/>
    <ellipse cx="{kx - 22}" cy="{ky - 24}" rx="26" ry="13" fill="#fff" opacity="0.28"
             transform="rotate(-20 {kx - 22} {ky - 24})"/>
    <ellipse cx="{kx - 28}" cy="{ky - 30}" rx="9" ry="4.5" fill="#fff" opacity="0.5"
             transform="rotate(-20 {kx - 28} {ky - 30})"/>
    <rect x="{kx - mark / 2:.2f}" y="{ky - 62}" width="{mark:.2f}" height="36" rx="3" fill="#452E0F"/>
    """


def hub(px, py, r):
    return f"""
    <path d="M{px - r:.1f},{py:.1f} A{r:.1f},{r:.1f} 0 0 1 {px + r:.1f},{py:.1f}Z" fill="#1A1A1A"/>
    <ellipse cx="{px:.1f}" cy="{py - r * 0.38:.1f}" rx="{r * 0.42:.1f}" ry="{r * 0.18:.1f}" fill="#3C3C3C" opacity="0.95"/>
    """


def icon_svg(small, out_px):
    sq = squircle(512, 512, 502)
    if small:
        # Simplified meter for 16 and 32pt. Geometry from the approved small icon.
        led = (90, 100, at_least(160, 3.2, out_px))
        x0, x1, yb, ys, yt, py = 120, 904, 880, 520, 300, 860
        pad, corner = 24, 48
        face_r = 36
        show_ticks = out_px >= 32
        tick_w = at_least(34, 1.6, out_px)
        ang, length, nw, hr = math.radians(-34), 470, at_least(26, 2.2, out_px), at_least(80, 1.8, out_px)
    else:
        led = (105, 122, 113)
        x0, x1, yb, ys, yt, py = 155, 870, 615, 430, 190, 600
        pad, corner = 17, 48
        face_r = 34
        show_ticks = True
        tick_w = None
        ang, length, nw, hr = math.radians(-30), 350, at_least(6, 1.7, out_px), 46
    # Keep the jewel's center when its size is boosted.
    if small:
        base = 160
        cx, cy = 90 + base / 2, 100 + base / 2
        led = (cx - led[2] / 2, cy - led[2] / 2, led[2])
    bezel = window(x0, x1, yb, ys, yt, corner)
    face = window(x0 + pad, x1 - pad, yb - pad + 2, ys, yt + pad, face_r)
    parts = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">',
        "<defs>",
        DEFS,
        f'<path id="sq" d="{sq}"/>',
        f'<clipPath id="sqclip"><path d="{sq}"/></clipPath>',
        f'<clipPath id="faceclip"><path d="{face}"/></clipPath>',
        "</defs>",
        f'<g transform="translate({OX},{OY}) scale({SCALE})">',
        '<rect x="-200" y="-200" width="1424" height="1424" fill="url(#body)"/>',
        "<g>",
        grain(640 if small else 1100),
        "</g>",
        f'<path d="{bezel}" fill="url(#bez)"/>',
        f'<path d="{face}" fill="url(#face)"/>',
        f'<path d="{face}" fill="url(#well)"/>',
        f'<path d="{face}" fill="none" stroke="url(#lip)" stroke-width="6"/>',
        '<g clip-path="url(#faceclip)">',
    ]
    if show_ticks and small:
        parts.append(ticks(512, py, 470, 5, 48, 0, 110, 110, tick_w, tick_w))
    elif show_ticks:
        major = at_least(9, 1.35, out_px)
        minor = at_least(5, 1.05, out_px)
        parts.append(ticks(512, 760, 480, 21, 37, 5, 52, 34, major, minor))
    tip_x = 512 + length * math.sin(ang)
    tip_y = py - length * math.cos(ang)
    parts.append(
        f'<line x1="512" y1="{py}" x2="{tip_x:.2f}" y2="{tip_y:.2f}" '
        f'stroke="#E64533" stroke-width="{nw:.2f}" stroke-linecap="round"/>'
    )
    parts.append("</g>")
    parts.append(hub(512, py, hr))
    parts.append(pilot(*led))
    if not small:
        mark = at_least(8, 1.35, out_px)
        for kx in (232, 512, 790):
            parts.append(knob(kx, 765, mark))
    parts.append("</g></svg>")
    return "\n".join(parts)


# 18pt template. Integer coordinates, 2px stroke: solid black on whole pixels
# at @1x and @2x. Pilot is top-left, same corner as the app icon. The needle
# stops short of the arch so the two don't fuse at 18px.
MENUBAR_SVG = """<svg xmlns="http://www.w3.org/2000/svg" width="18" height="18" viewBox="0 0 18 18">
  <circle cx="3" cy="3" r="1.5" fill="#000"/>
  <path d="M3 13 A6 6 0 0 1 15 13" fill="none" stroke="#000" stroke-width="2" stroke-linecap="round"/>
  <line x1="9" y1="13" x2="7" y2="9" stroke="#000" stroke-width="2" stroke-linecap="round"/>
  <circle cx="9" cy="13" r="2" fill="#000"/>
</svg>
"""


def render_svg(svg, path, size):
    cairosvg.svg2png(bytestring=svg.encode(), write_to=str(path), output_width=size, output_height=size)


def write_icns(png_bytes):
    """PNG-flavored .icns, the chunk set iconutil writes for a modern iconset."""
    types = [
        (b"icp4", 16),
        (b"icp5", 32),
        (b"ic11", 32),
        (b"ic12", 64),
        (b"ic07", 128),
        (b"ic13", 256),
        (b"ic08", 256),
        (b"ic14", 512),
        (b"ic09", 512),
        (b"ic10", 1024),
    ]
    blob = b""
    for ostype, size in types:
        data = png_bytes[size]
        blob += ostype + struct.pack(">I", 8 + len(data)) + data
    return b"icns" + struct.pack(">I", 8 + len(blob)) + blob


def is_red(px):
    r, g, b = px[:3]
    a = px[3] if len(px) > 3 else 255
    return a > 200 and r > 160 and g < 120 and r > b + 30 and r > g + 40


def glow_fades(path):
    """The 1024 master should fade the pilot light out, not end in a hard red disc."""
    im = Image.open(path).convert("RGBA")
    if im.size != (1024, 1024):
        sys.exit(f"{path.name} is {im.size}, expected 1024")
    # Full-icon jewel center and glow radius on the full-bleed canvas.
    cx = OX + 161.5 * SCALE
    cy = OY + 178.5 * SCALE
    glow_r = 120 * SCALE
    y = int(round(cy))
    # Sample to the right of the jewel, across black tolex, out past the glow.
    # Start outside the 113pt jewel so the hard jewel edge is not counted.
    samples = []
    for dist in range(64, int(glow_r) + 24):
        x = int(round(cx + dist))
        r, g, b, a = im.getpixel((x, y))
        samples.append((dist, r, g, b, a))
    reds = [r for _, r, _, _, _ in samples]
    # A hard disc drops ~100 red in one pixel. The gradient should stay gentle.
    cliffs = [abs(reds[i] - reds[i - 1]) for i in range(1, len(reds))]
    if max(cliffs) > 18:
        sys.exit(f"pilot glow has a hard edge (max step {max(cliffs)} at {path.name})")
    inner = reds[0]
    edge = next(r for d, r, _, _, _ in samples if d >= int(glow_r) - 1)
    beyond = reds[-1]
    if not (inner > edge + 25 and abs(edge - beyond) < 12):
        sys.exit(
            f"pilot glow did not fade out (inner {inner}, edge {edge}, beyond {beyond})"
        )
    print(f"glow fade {path.name}: red {inner} → {edge} → {beyond}, max step {max(cliffs)}")


def opaque_full_bleed(im, name, size):
    if im.size != (size, size):
        sys.exit(f"{name} is {im.size}, expected {size}x{size}")
    rgba = im.convert("RGBA")
    alpha = rgba.getextrema()[3]
    if alpha != (255, 255):
        sys.exit(f"{name} is not opaque (alpha {alpha})")
    # Corners must be the Midnight body, not a transparent or padded margin.
    for xy in ((0, 0), (size - 1, 0), (0, size - 1), (size - 1, size - 1)):
        r, g, b, a = rgba.getpixel(xy)
        if a != 255 or max(r, g, b) > 40:
            sys.exit(f"{name} corner {xy} is {(r, g, b, a)}, expected opaque Midnight body")


def validate(png_bytes):
    glow_fades(APPICON / "icon_512x512@2x.png")
    icon16 = Image.open(APPICON / "icon_16x16.png")
    reds = [(x, y) for y in range(16) for x in range(16) if is_red(icon16.getpixel((x, y)))]
    jewel = [p for p in reds if p[1] < 6]
    needle = [p for p in reds if p[1] >= 6]
    if len(jewel) < 1 or len(needle) < 2:
        sys.exit(f"16px icon lost the jewel or the needle (jewel {len(jewel)} needle {len(needle)})")
    icon32 = Image.open(APPICON / "icon_32x32.png")
    reds32 = [(x, y) for y in range(32) for x in range(32) if is_red(icon32.getpixel((x, y)))]
    jewel32 = [p for p in reds32 if p[1] < 12]
    needle32 = [p for p in reds32 if p[1] >= 12]
    if len(jewel32) < 2 or len(needle32) < 4:
        sys.exit(f"32px icon lost the jewel or the needle (jewel {len(jewel32)} needle {len(needle32)})")
    icon128 = Image.open(APPICON / "icon_128x128.png")
    reds = [(x, y) for y in range(128) for x in range(128) if is_red(icon128.getpixel((x, y)))]
    if not any(y > 40 for _, y in reds):
        sys.exit("128px icon has no needle below the jewel")
    expected = {
        "icon_16x16.png": 16,
        "icon_16x16@2x.png": 32,
        "icon_32x32.png": 32,
        "icon_32x32@2x.png": 64,
        "icon_128x128.png": 128,
        "icon_128x128@2x.png": 256,
        "icon_256x256.png": 256,
        "icon_256x256@2x.png": 512,
        "icon_512x512.png": 512,
        "icon_512x512@2x.png": 1024,
    }
    for name, size in expected.items():
        opaque_full_bleed(Image.open(APPICON / name), name, size)
    for name, size in (("menubarTemplate.png", 18), ("menubarTemplate@2x.png", 36)):
        im = Image.open(HERE / name)
        if im.size != (size, size):
            sys.exit(f"{name} is {im.size}")
        colors = {px[:3] for px in im.getdata() if px[3] > 0}
        if colors != {(0, 0, 0)}:
            sys.exit(f"{name} is not pure black, got {colors}")
    icns = (HERE / "Tomat.icns").read_bytes()
    if icns[:4] != b"icns":
        sys.exit("icns missing magic")
    # Walk chunks and confirm each declared size is a PNG we packed.
    expected_chunks = {
        "icp4": 16,
        "icp5": 32,
        "ic11": 32,
        "ic12": 64,
        "ic07": 128,
        "ic13": 256,
        "ic08": 256,
        "ic14": 512,
        "ic09": 512,
        "ic10": 1024,
    }
    off = 8
    seen = []
    while off + 8 <= len(icns):
        kind = icns[off : off + 4]
        ln = struct.unpack(">I", icns[off + 4 : off + 8])[0]
        payload = icns[off + 8 : off + ln]
        if payload[:8] != b"\x89PNG\r\n\x1a\n":
            sys.exit(f"icns chunk {kind!r} is not a PNG")
        label = kind.decode()
        if label not in expected_chunks:
            sys.exit(f"unexpected icns chunk {label}")
        opaque_full_bleed(Image.open(BytesIO(payload)), f"icns {label}", expected_chunks[label])
        seen.append(label)
        off += ln
    if off != len(icns) or seen != list(expected_chunks):
        sys.exit(f"icns length mismatch, chunks {seen}")
    print("validated", "16px needle", len(needle), "32px needle", len(needle32), "icns", seen)


def build():
    full = icon_svg(False, 1024)
    small = icon_svg(True, 64)
    (HERE / "Tomat.svg").write_text(full)
    (HERE / "Tomat_small.svg").write_text(small)
    (HERE / "menubarTemplate.svg").write_text(MENUBAR_SVG)
    cairosvg.svg2pdf(bytestring=MENUBAR_SVG.encode(), write_to=str(HERE / "menubarTemplate.pdf"))
    render_svg(MENUBAR_SVG, HERE / "menubarTemplate.png", 18)
    render_svg(MENUBAR_SVG, HERE / "menubarTemplate@2x.png", 36)

    spec = {16: (16, 32), 32: (32, 64), 128: (128, 256), 256: (256, 512), 512: (512, 1024)}
    png_bytes = {}
    for pt, (a, b) in spec.items():
        for px, suffix in ((a, ""), (b, "@2x")):
            svg = icon_svg(pt <= 32, px)
            name = f"icon_{pt}x{pt}{suffix}.png"
            dest = APPICON / name
            render_svg(svg, dest, px)
            im = Image.open(dest)
            if im.size != (px, px) or im.mode not in ("RGB", "RGBA"):
                sys.exit(f"{name} is {im.size} {im.mode}")
            png_bytes[px] = dest.read_bytes()
            print(f"{name:24} {px:4}px  {dest.stat().st_size:7} bytes")

    icns = write_icns(png_bytes)
    (HERE / "Tomat.icns").write_bytes(icns)
    print(f"Tomat.icns {len(icns)} bytes")
    validate(png_bytes)


if __name__ == "__main__":
    build()
