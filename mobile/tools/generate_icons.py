#!/usr/bin/env python3
"""Generator ikon VPS Monitor (com.baguspanji.monvps) — PIL, tanpa aset luar.

Konsep (sama dengan assets/logo/logo.svg): monitor dengan denyut pulse
emerald-teal di squircle slate gelap, kaki monitor berupa tiga blok
container. Tanpa teks, bentuk tebal agar terbaca di ukuran kecil.

Menghasilkan:
  assets/logo/logo.png                                  (1024, transparan, in-app)
  play-store/icon-512.png                               (512, full-bleed)
  android/.../res/mipmap-*/ic_launcher.png              (legacy 48..192)
  android/.../res/mipmap-*/ic_launcher_round.png        (legacy bulat)
  android/.../res/drawable-*/ic_launcher_foreground.png (adaptive, transparan)
  android/.../res/drawable-*/ic_launcher_background.png (adaptive, gradien)
  android/.../res/mipmap-anydpi-v26/ic_launcher{,_round}.xml
  ios/Runner/Assets.xcassets/AppIcon.appiconset/*.png + Contents.json

Jalankan dari folder mobile/:  python3 tools/generate_icons.py
Semua digambar pada kanvas 4x lalu diperkecil (supersampling) agar
tepinya halus. Geometri dalam koordinat desain 1024x1024.
"""

from __future__ import annotations

import json
import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parent.parent  # mobile/
SS = 4  # faktor supersampling
DESIGN = 1024

# Palet slate + emerald/teal (sama dengan lib/core/theme.dart).
BG_STOPS = [(0.0, (22, 35, 59)), (0.55, (15, 23, 42)), (1.0, (6, 35, 31))]
ACCENT_A = (52, 211, 153)   # emerald terang #34D399
ACCENT_B = (13, 148, 136)   # teal #0D9488
SCREEN_FILL = (30, 41, 59)  # slate800
PULSE = (52, 211, 153)
PULSE_DOT = (45, 212, 191)  # teal terang
NECK = (71, 85, 105)        # slate600
BLOCKS = [(5, 150, 105), (13, 148, 136), (20, 184, 166)]


def lerp(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def diagonal_gradient(size, stops):
    """Gradien diagonal kiri-atas -> kanan-bawah dari daftar (pos, rgb)."""
    small = 256
    img = Image.new("RGB", (small, small))
    px = img.load()
    for y in range(small):
        for x in range(small):
            t = (x + y) / (2 * (small - 1))
            for (p0, c0), (p1, c1) in zip(stops, stops[1:]):
                if p0 <= t <= p1:
                    px[x, y] = lerp(c0, c1, (t - p0) / max(p1 - p0, 1e-9))
                    break
            else:
                px[x, y] = stops[-1][1]
    return img.resize((size, size), Image.BICUBIC).convert("RGBA")


def scaled_box(box, k):
    return tuple(v * k for v in box)


def draw_artwork(size, *, background, squircle=False):
    """Gambar logo pada kanvas `size` px.

    background: 'gradient' (full-bleed), 'squircle' (gradien + sudut
    transparan), atau 'none' (transparan; artwork diperkecil ke zona
    aman adaptive icon). Koordinat desain 1024 diskalakan ke `size`.
    """
    # Kanvas minimal 512: rounded_rectangle PIL gagal pada koordinat
    # pecahan sangat kecil (ikon 20px), dan supersampling lebih halus.
    canvas = max(size * SS, 512)
    k = canvas / DESIGN
    img = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))

    if background in ("gradient", "squircle"):
        grad = diagonal_gradient(canvas, BG_STOPS)
        if background == "squircle" or squircle:
            mask = Image.new("L", (canvas, canvas), 0)
            ImageDraw.Draw(mask).rounded_rectangle(
                (0, 0, canvas - 1, canvas - 1), radius=230 * k, fill=255
            )
            img.paste(grad, (0, 0), mask)
        else:
            img.paste(grad, (0, 0))
        # Cahaya emerald lembut di belakang monitor.
        glow = Image.new("RGBA", (canvas, canvas), (0, 0, 0, 0))
        gd = ImageDraw.Draw(glow)
        r = 350 * k
        cx, cy = 512 * k, 440 * k
        gd.ellipse((cx - r, cy - r, cx + r, cy + r), fill=(16, 185, 129, 84))
        glow = glow.filter(ImageFilter.GaussianBlur(90 * k))
        if background == "squircle" or squircle:
            glow.putalpha(
                Image.composite(glow.getchannel("A"),
                                Image.new("L", (canvas, canvas), 0), mask)
            )
        img.alpha_composite(glow)

    # Artwork: untuk foreground adaptive, perkecil ke ~66% tengah
    # (zona aman) agar tidak terpotong mask launcher.
    art_scale = 0.66 if background == "none" else 1.0
    offset = (1 - art_scale) / 2 * DESIGN

    def pt(x, y):
        return ((offset + x * art_scale) * k, (offset + y * art_scale) * k)

    def box(x0, y0, x1, y1):
        return (*pt(x0, y0), *pt(x1, y1))

    d = ImageDraw.Draw(img)
    w = art_scale * k  # pengali lebar garis/radius

    # Layar monitor: isi slate, bingkai gradien emerald->teal.
    # Bingkai gradien digambar sebagai lapisan gradien bermasker ring.
    screen = box(182, 208, 842, 658)
    d.rounded_rectangle(screen, radius=60 * w, fill=SCREEN_FILL + (255,))
    ring = Image.new("L", (canvas, canvas), 0)
    rd = ImageDraw.Draw(ring)
    rd.rounded_rectangle(screen, radius=60 * w, outline=255, width=round(28 * w))
    frame_grad = diagonal_gradient(canvas, [(0.0, ACCENT_A), (1.0, ACCENT_B)])
    img.paste(frame_grad, (0, 0), ring)
    d = ImageDraw.Draw(img)

    # Denyut pulse + titik ujung.
    points = [pt(x, y) for x, y in
              [(272, 433), (398, 433), (460, 318), (550, 552),
               (612, 433), (752, 433)]]
    d.line(points, fill=PULSE + (255,), width=round(38 * w), joint="curve")
    for x, y in points:  # ujung & sambungan bulat
        r = 19 * w
        d.ellipse((x - r, y - r, x + r, y + r), fill=PULSE + (255,))
    x, y = points[-1]
    r = 22 * w
    d.ellipse((x - r, y - r, x + r, y + r), fill=PULSE_DOT + (255,))

    # Leher + kaki tiga blok container.
    d.rectangle(box(472, 670, 552, 726), fill=NECK + (255,))
    for i, color in enumerate(BLOCKS):
        x0 = 340 + i * 120
        d.rounded_rectangle(box(x0, 724, x0 + 104, 772),
                            radius=15 * w, fill=color + (255,))

    return img.resize((size, size), Image.LANCZOS)


def save(img, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    img.save(path, "PNG")
    print(f"{path.relative_to(ROOT)}  {img.width}x{img.height}")


def main():
    # In-app (transparan, squircle) + Play Store (full-bleed 512).
    save(draw_artwork(1024, background="squircle"),
         ROOT / "assets/logo/logo.png")
    save(draw_artwork(512, background="gradient"),
         ROOT / "play-store/icon-512.png")

    res = ROOT / "android/app/src/main/res"
    # Legacy launcher per densitas (+ varian bulat).
    for density, px in [("mdpi", 48), ("hdpi", 72), ("xhdpi", 96),
                        ("xxhdpi", 144), ("xxxhdpi", 192)]:
        save(draw_artwork(px, background="squircle"),
             res / f"mipmap-{density}/ic_launcher.png")
        round_icon = draw_artwork(px, background="gradient")
        mask = Image.new("L", (px * SS, px * SS), 0)
        ImageDraw.Draw(mask).ellipse((0, 0, px * SS - 1, px * SS - 1), fill=255)
        mask = mask.resize((px, px), Image.LANCZOS)
        round_icon.putalpha(mask)
        save(round_icon, res / f"mipmap-{density}/ic_launcher_round.png")

    # Adaptive icon: lapisan 108dp per densitas.
    for density, px in [("mdpi", 108), ("hdpi", 162), ("xhdpi", 216),
                        ("xxhdpi", 324), ("xxxhdpi", 432)]:
        save(draw_artwork(px, background="none"),
             res / f"drawable-{density}/ic_launcher_foreground.png")
        save(diagonal_gradient(px * SS, BG_STOPS).resize((px, px), Image.LANCZOS),
             res / f"drawable-{density}/ic_launcher_background.png")

    adaptive_xml = (
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<!-- Ikon adaptive VPS Monitor; lapisan dibuat "
        "tools/generate_icons.py. -->\n"
        '<adaptive-icon xmlns:android="'
        'http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@drawable/ic_launcher_background" />\n'
        '    <foreground android:drawable="@drawable/ic_launcher_foreground" />\n'
        "</adaptive-icon>\n"
    )
    for name in ("ic_launcher.xml", "ic_launcher_round.xml"):
        path = res / "mipmap-anydpi-v26" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(adaptive_xml)
        print(f"{path.relative_to(ROOT)}  (xml)")

    # iOS AppIcon: full-bleed tanpa alpha (iOS yang memasker sudut).
    appicon = ROOT / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    entries = [
        ("20x20", "iphone", "2x"), ("20x20", "iphone", "3x"),
        ("29x29", "iphone", "1x"), ("29x29", "iphone", "2x"),
        ("29x29", "iphone", "3x"), ("40x40", "iphone", "2x"),
        ("40x40", "iphone", "3x"), ("60x60", "iphone", "2x"),
        ("60x60", "iphone", "3x"), ("20x20", "ipad", "1x"),
        ("20x20", "ipad", "2x"), ("29x29", "ipad", "1x"),
        ("29x29", "ipad", "2x"), ("40x40", "ipad", "1x"),
        ("40x40", "ipad", "2x"), ("76x76", "ipad", "1x"),
        ("76x76", "ipad", "2x"), ("83.5x83.5", "ipad", "2x"),
        ("1024x1024", "ios-marketing", "1x"),
    ]
    images = []
    for size_label, idiom, scale in entries:
        base = float(size_label.split("x")[0])
        factor = int(scale[0])
        px = round(base * factor)
        filename = f"Icon-App-{size_label}@{scale}.png"
        icon = draw_artwork(px, background="gradient").convert("RGB")
        save(icon, appicon / filename)
        images.append({"size": size_label, "idiom": idiom,
                       "filename": filename, "scale": scale})
    contents = {"images": images, "info": {"version": 1, "author": "xcode"}}
    (appicon / "Contents.json").write_text(
        json.dumps(contents, indent=2) + "\n")
    print(f"{(appicon / 'Contents.json').relative_to(ROOT)}  (json)")


if __name__ == "__main__":
    main()
