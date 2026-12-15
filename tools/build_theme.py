#!/usr/bin/env python3
"""Deterministic HiDPI vector theme builder for Umbra (REAPER 7+).

Writes a ready-to-install folder theme:
  dist/ColorThemes/Umbra.ReaperTheme       colors and fonts; points REAPER at the Umbra/ image folder
  dist/ColorThemes/Umbra/                  rtconfig.txt + PNGs at 100% (folder root), 150/ and 200/
  dist/ColorThemes/Umbra/accents/<name>/   the accent-colored images and colors for each accent choice;
                                           Umbra Settings copies one set over the active ones
  dist/libSwell-user.colortheme            Linux menus and dialogs
"""
import colorsys
import math
import os
import shutil
import struct
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
DIST_DIR = ROOT / "dist"
THEMES_OUT = DIST_DIR / "ColorThemes"
IMG_DIR = THEMES_OUT / "Umbra"
ACCENT_DIR = IMG_DIR / "accents"

PINK = (255, 0, 255, 255)
CLEAR = (0, 0, 0, 0)
WHITE = (255, 255, 255)
BASE_DARK = (36, 37, 40)   # the coal gray that accent fills are mixed into
LIST_GRAY = (42, 43, 47)   # the coal gray that selection backgrounds are mixed into

# Accent choices offered in Umbra Settings (first value is the id stored in settings).
# Each is light and soft enough to read on gray without glare.
ACCENTS = [
    ("blue",   "Blue",   "#6FA8F2"),
    ("sky",    "Sky",    "#62C3EC"),
    ("indigo", "Indigo", "#8C98F2"),
    ("violet", "Violet", "#B197EE"),
    ("teal",   "Teal",   "#5CC9BB"),
    ("green",  "Green",  "#82CC8C"),
    ("amber",  "Amber",  "#E6B865"),
    ("coral",  "Coral",  "#EC8F7E"),
    ("pink",   "Pink",   "#E994C0"),
]
DEFAULT_ACCENT = "blue"
SCALES = [("", 1.0), ("150", 1.5), ("200", 2.0)]


def parse_hex(h: str):
    h = h.lstrip("#")
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))


def mix(a, b, t: float):
    """t of color a, (1 - t) of color b."""
    return tuple(round(a[i] * t + b[i] * (1.0 - t)) for i in range(3))


def tone(rgb):
    """Umbra's palette rule, applied to every color the builder writes: near-black neutrals a tad
    darker, real colors a tad lighter; mid grays stay as they are."""
    r, g, b = (c / 255.0 for c in rgb[:3])
    h, l, s = colorsys.rgb_to_hls(r, g, b)
    dark_w = max(0.0, min(1.0, (0.24 - l) / 0.12)) * max(0.0, 1.0 - s / 0.25)
    l *= 1.0 - 0.22 * dark_w
    color_w = max(0.0, min(1.0, (s - 0.15) / 0.20)) * max(0.0, min(1.0, (l - 0.08) / 0.15))
    l += (1.0 - l) * 0.10 * color_w
    r, g, b = colorsys.hls_to_rgb(h, l, s)
    return (round(r * 255), round(g * 255), round(b * 255))


def _colorref_rgb(rgb, override_os: bool = False) -> int:
    r, g, b = tone(rgb)
    val = (b << 16) | (g << 8) | r
    if override_os:
        val |= 0x80000000
    if val >= 0x80000000:
        val -= 0x100000000
    return val


def colorref(hex_rgb: str, override_os: bool = False) -> int:
    return _colorref_rgb(parse_hex(hex_rgb), override_os)


def colorref_t(rgb) -> int:
    return _colorref_rgb(rgb)


def hex_out(rgb) -> str:
    r, g, b = tone(rgb)
    return f"#{r:02X}{g:02X}{b:02X}"


def drawmode(alpha_0_1: float, mode: int = 0) -> int:
    a = max(0, min(256, round(alpha_0_1 * 256)))
    return (1 << 17) | (a << 8) | mode


def encode_logfont(height_px: int, weight: int = 400, face: str = "IBM Plex Sans") -> str:
    face_bytes = face.encode("ascii", "ignore")[:31]
    face_padded = face_bytes + b"\x00" * (32 - len(face_bytes))
    raw = struct.pack(
        "<iiiiiBBBBBBBB32s",
        -abs(height_px), 0, 0, 0, weight,
        0, 0, 0, 0, 3, 2, 1, 2,
        face_padded,
    )
    assert len(raw) == 60
    checksum = sum(raw) & 0xFF
    return (raw + bytes([checksum])).hex().upper()


def load_font(px: int, bold: bool = False):
    plex = ROOT / "fonts" / "IBMPlexSans.ttf"
    if plex.exists():
        fnt = ImageFont.truetype(str(plex), max(8, px))
        try:
            fnt.set_variation_by_axes([650 if bold else 450, 100])
        except Exception:
            pass
        return fnt
    candidates = [
        "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
        "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
    ]
    for p in candidates:
        if os.path.exists(p):
            return ImageFont.truetype(p, max(8, px))
    return ImageFont.load_default()


def hex_rgba(hex_str: str, alpha: int = 255):
    return (*tone(parse_hex(hex_str)), alpha)


def rgba(rgb, alpha: int = 255):
    return (*tone(rgb), alpha)


def accent_palette(hex_acc: str) -> dict:
    """Every accent-derived color, from one accent value."""
    a = parse_hex(hex_acc)
    return {
        "a": a,                                # borders, bars, solid marks
        "fill": mix(a, BASE_DARK, 0.40),       # "on" button fill
        "fill_h": mix(a, BASE_DARK, 0.52),     # hovered
        "fill_p": mix(a, BASE_DARK, 0.30),     # pressed
        "weak": mix(a, BASE_DARK, 0.24),       # half-on states (auto monitoring)
        "text": mix(a, WHITE, 0.22),           # text on an accent fill
        "light": mix(a, WHITE, 0.65),          # lighter accent for thin lines
        "sel": mix(a, LIST_GRAY, 0.38),        # selected rows in lists
    }


def wrap_9slice(inner: Image.Image, cap_l: int, cap_t: int, cap_r: int, cap_b: int) -> Image.Image:
    w, h = inner.size
    out = Image.new("RGBA", (w + 2, h + 2), CLEAR)
    out.paste(inner, (1, 1))
    px = out.load()
    for x in range(0, min(w + 1, cap_l + 1)):
        px[x, 0] = PINK
    for y in range(0, min(h + 1, cap_t + 1)):
        px[0, y] = PINK
    for x in range(max(1, w + 1 - cap_r), w + 2):
        px[x, h + 1] = PINK
    for y in range(max(1, h + 1 - cap_b), h + 2):
        px[w + 1, y] = PINK
    return out


def render_aa(w: int, h: int, fn, ss: int = 4) -> Image.Image:
    big = Image.new("RGBA", (w * ss, h * ss), CLEAR)
    draw = ImageDraw.Draw(big)
    fn(draw, w * ss, h * ss, ss)
    # Downsample in premultiplied alpha, so see-through shapes get clean edges (no dark fringes)
    return big.convert("RGBa").resize((w, h), Image.Resampling.LANCZOS).convert("RGBA")


def make_pill_button(
    w: int, h: int,
    bg_states, border_col, fg_states,
    label: str = "", icon: str = "", radius: float = 4.0, bold: bool = True
) -> Image.Image:
    strip = Image.new("RGBA", (w * 3, h), CLEAR)
    for idx in range(3):
        bg = bg_states[idx]
        fg = fg_states[idx]

        def draw_one(d: ImageDraw.ImageDraw, bw: int, bh: int, ss: int):
            pad = 1 * ss
            r = radius * ss
            d.rounded_rectangle([pad, pad, bw - 1 - pad, bh - 1 - pad], radius=r, fill=bg, outline=border_col, width=max(1, ss))
            cx, cy = bw / 2.0, bh / 2.0
            if label:
                fnt = load_font(int(bh * 0.48), bold=bold)
                bbox = d.textbbox((0, 0), label, font=fnt)
                tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
                d.text((cx - tw / 2 - bbox[0], cy - th / 2 - bbox[1] - 0.3 * ss), label, font=fnt, fill=fg)
            elif icon == "rec":
                rad = bh * 0.20
                d.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], fill=fg)
            elif icon == "mon":
                pts = [(cx - bh * 0.18, cy + bh * 0.16), (cx + bh * 0.18, cy), (cx - bh * 0.18, cy - bh * 0.16)]
                d.polygon(pts, outline=fg, width=max(2, int(1.3 * ss)))
            elif icon == "phase":
                rad = bh * 0.19
                d.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], outline=fg, width=max(2, int(1.3 * ss)))
                d.line([cx - rad * 1.15, cy + rad * 1.15, cx + rad * 1.15, cy - rad * 1.15], fill=fg, width=max(2, int(1.3 * ss)))
            elif icon == "folder_open":
                s = bh * 0.18
                d.polygon([(cx - s, cy - s * 0.5), (cx + s, cy - s * 0.5), (cx, cy + s * 0.7)], fill=fg)
            elif icon == "folder_comp":
                s = bh * 0.18
                d.polygon([(cx - s * 0.5, cy - s), (cx + s * 0.7, cy), (cx - s * 0.5, cy + s)], fill=fg)
            elif icon == "folder_tiny":
                s = bh * 0.18
                d.line([cx - s, cy, cx + s, cy], fill=fg, width=max(2, int(1.4 * ss)))
            elif icon == "play":
                s = bh * 0.23
                d.polygon([(cx - s * 0.65, cy - s), (cx + s * 0.95, cy), (cx - s * 0.65, cy + s)], fill=fg)
            elif icon == "stop":
                s = bh * 0.20
                d.rounded_rectangle([cx - s, cy - s, cx + s, cy + s], radius=ss, fill=fg)
            elif icon == "pause":
                s = bh * 0.20
                bw2 = max(2, int(2.2 * ss))
                d.rectangle([cx - s * 0.85, cy - s, cx - s * 0.85 + bw2, cy + s], fill=fg)
                d.rectangle([cx + s * 0.85 - bw2, cy - s, cx + s * 0.85, cy + s], fill=fg)
            elif icon == "repeat":
                s = bh * 0.20
                d.rounded_rectangle([cx - s * 1.15, cy - s * 0.75, cx + s * 1.15, cy + s * 0.75], radius=s * 0.6, outline=fg, width=max(2, int(1.4 * ss)))
            elif icon == "home":
                s = bh * 0.20
                d.rectangle([cx - s * 0.95, cy - s, cx - s * 0.6, cy + s], fill=fg)
                d.polygon([(cx + s * 0.95, cy - s), (cx - s * 0.4, cy), (cx + s * 0.95, cy + s)], fill=fg)
            elif icon == "end":
                s = bh * 0.20
                d.rectangle([cx + s * 0.6, cy - s, cx + s * 0.95, cy + s], fill=fg)
                d.polygon([(cx - s * 0.95, cy - s), (cx + s * 0.4, cy), (cx - s * 0.95, cy + s)], fill=fg)
            elif icon == "gear":
                r_out = bh * 0.23
                r_in = bh * 0.11
                for k in range(8):
                    ang = k * math.pi / 4.0
                    x1, y1 = cx + math.cos(ang) * r_in * 1.2, cy + math.sin(ang) * r_in * 1.2
                    x2, y2 = cx + math.cos(ang) * r_out * 1.18, cy + math.sin(ang) * r_out * 1.18
                    d.line([x1, y1, x2, y2], fill=fg, width=max(2, int(1.7 * ss)))
                d.ellipse([cx - r_out * 0.82, cy - r_out * 0.82, cx + r_out * 0.82, cy + r_out * 0.82], fill=bg, outline=fg, width=max(2, int(1.5 * ss)))
            elif icon == "power":
                rad = bh * 0.20
                d.ellipse([cx - rad, cy - rad, cx + rad, cy + rad], outline=fg, width=max(2, int(1.3 * ss)))
                d.line([cx, cy - rad * 1.2, cx, cy], fill=fg, width=max(2, int(1.4 * ss)))

        frame = render_aa(w, h, draw_one)
        strip.paste(frame, (idx * w, 0))
    return strip


def make_midi_colormap(acc: dict) -> Image.Image:
    """Piano Roll note colormap (157 x 130): default & velocity notes follow the chosen accent color."""
    a = acc["a"]
    im = Image.new("RGBA", (157, 130), (*tone(a), 255))
    px = im.load()

    # Lightened & softened hues for 16-channel and 12-pitch coloring modes
    channel_hues = [
        a, (126, 196, 238), (238, 182, 122), (192, 156, 238),
        (118, 216, 210), (238, 144, 168), (212, 220, 128), (144, 170, 240),
        (238, 160, 124), (128, 220, 184), (222, 152, 232), (126, 206, 234),
        (238, 206, 124), (160, 220, 142), (236, 138, 138), (180, 196, 218),
    ]
    pitch_hues = [
        (132, 218, 174), (122, 214, 194), (122, 198, 230), (134, 178, 238),
        (158, 160, 238), (188, 150, 234), (218, 144, 216), (236, 140, 182),
        (238, 152, 142), (238, 182, 124), (224, 212, 126), (168, 218, 146),
    ]

    low_vel = mix(a, BASE_DARK, 0.56)
    hi_vel = mix(a, WHITE, 0.70)

    def col_base_rgb(x: int):
        if x < 12:
            return pitch_hues[x]
        elif x < 140:
            t = ((x - 12) / 127.0) ** 0.82
            return mix(hi_vel, low_vel, t)
        elif x < 156:
            return channel_hues[x - 140]
        return a

    # Selected note fill: bright luminous ice/cream highlight tinted softly with the accent
    sr, sg, sb = tone(mix(a, WHITE, 0.28))

    for x in range(157):
        br, bg, bb = tone(col_base_rgb(x))
        # Unselected note fill (rows 0..63): subtle top sheen
        for y in range(64):
            shade = 1.04 - 0.09 * (y / 63.0)
            px[x, y] = (min(255, round(br * shade)), min(255, round(bg * shade)), min(255, round(bb * shade)), 255)
        # Unselected border (row 64): crisp dark separation so adjacent 16th notes never merge
        px[x, 64] = (round(br * 0.28), round(bg * 0.30), round(bb * 0.32), 255)

        # Selected note fill (rows 65..128)
        for y in range(65, 129):
            shade = 1.02 - 0.06 * ((y - 65) / 63.0)
            px[x, y] = (min(255, round(sr * shade)), min(255, round(sg * shade)), min(255, round(sb * shade)), 255)
        # Selected border (row 129): crisp white edge
        px[x, 129] = (255, 255, 255, 255)

    return im


def make_scrollbar(acc: dict) -> Image.Image:
    """macOS-style scrollbar sprite sheet (204 x 238): flat matte channel, floating rounded capsule
    thumbs that expand gently on hover and light up in the chosen accent when dragged, and clean
    minimal chevrons / +/- icons (zero teal)."""
    im = Image.new("RGBA", (204, 238), CLEAR)
    d_base = ImageDraw.Draw(im)
    track = (*tone((36, 37, 39)), 255)

    # Flat channel troughs & button sheet area
    d_base.rectangle([0, 0, 203, 34], fill=track)
    d_base.rectangle([169, 36, 203, 237], fill=track)
    d_base.rectangle([114, 98, 167, 237], fill=track)

    thumb_cols = [
        (*tone((102, 105, 112)), 255),                 # 0: idle slim floating pill
        (*tone((142, 146, 154)), 255),                 # 1: hovered pill
        (*tone(mix(acc["a"], WHITE, 0.85)), 255),      # 2: active / dragged pill in accent
    ]
    thumb_thick = [7.0, 9.5, 9.5]

    # Horizontal 3-state capsule thumbs (x = 0..167, rows y0 = 37, 54, 71, each 17px tall)
    for st in range(3):
        col = thumb_cols[st]
        th_px = thumb_thick[st]

        def d_hthumb(d, bw, bh, ss, col=col, th_px=th_px):
            cy = bh / 2.0
            hh = (th_px * ss) / 2.0
            pad_x = 3.0 * ss
            d.rounded_rectangle([pad_x, cy - hh, bw - 1 - pad_x, cy + hh], radius=hh, fill=col)

        im.paste(render_aa(168, 17, d_hthumb), (0, 37 + st * 17))

    # Vertical 3-state capsule thumbs (y = 90..237, cols x0 = 0, 17, 34, each 17px wide x 148px tall)
    for st in range(3):
        col = thumb_cols[st]
        tw_px = thumb_thick[st]

        def d_vthumb(d, bw, bh, ss, col=col, tw_px=tw_px):
            cx = bw / 2.0
            hw = (tw_px * ss) / 2.0
            pad_y = 3.0 * ss
            d.rounded_rectangle([cx - hw, pad_y, cx + hw, bh - 1 - pad_y], radius=hw, fill=col)

        im.paste(render_aa(17, 148, d_vthumb), (st * 17, 90))

    # Minimalist macOS micro-buttons (3 cols x 18px at x=114, 6 rows x 20px at y=118..237: ^, <, >, v, +, -)
    icon_cols = [
        (*tone((134, 138, 146)), 255),
        (244, 246, 250, 255),
        (*tone(mix(acc["a"], WHITE, 0.80)), 255),
    ]
    kinds = ["up", "left", "right", "down", "plus", "minus"]
    for r_idx, kind in enumerate(kinds):
        for c_idx in range(3):
            fg = icon_cols[c_idx]

            def d_ico(d, bw, bh, ss, kind=kind, fg=fg):
                d.rectangle([0, 0, bw - 1, bh - 1], fill=track)
                cx, cy = bw / 2.0, bh / 2.0
                lw = max(2, int(1.5 * ss))
                s = 3.0 * ss
                if kind == "up":
                    d.line([(cx - s, cy + s * 0.45), (cx, cy - s * 0.55), (cx + s, cy + s * 0.45)], fill=fg, width=lw)
                elif kind == "down":
                    d.line([(cx - s, cy - s * 0.45), (cx, cy + s * 0.55), (cx + s, cy - s * 0.45)], fill=fg, width=lw)
                elif kind == "left":
                    d.line([(cx + s * 0.45, cy - s), (cx - s * 0.55, cy), (cx + s * 0.45, cy + s)], fill=fg, width=lw)
                elif kind == "right":
                    d.line([(cx - s * 0.45, cy - s), (cx + s * 0.55, cy), (cx - s * 0.45, cy + s)], fill=fg, width=lw)
                elif kind == "plus":
                    d.line([cx - s, cy, cx + s, cy], fill=fg, width=lw)
                    d.line([cx, cy - s, cx, cy + s], fill=fg, width=lw)
                elif kind == "minus":
                    d.line([cx - s, cy, cx + s, cy], fill=fg, width=lw)

            im.paste(render_aa(18, 20, d_ico), (114 + c_idx * 18, 118 + r_idx * 20))

    # Exact REAPER pink stretch markers
    px = im.load()
    for x in list(range(0, 25)) + list(range(180, 204)):
        px[x, 35] = PINK
    for y in list(range(37, 66)) + list(range(209, 238)):
        px[168, y] = PINK
    for x in list(range(0, 13)) + [83, 84] + list(range(153, 167)):
        px[x, 89] = PINK
    for y in list(range(91, 97)) + [164, 165] + list(range(231, 238)):
        px[52, y] = PINK

    return im


def make_slot(w: int, frame_h: int, fills, plus_sign: bool = False, radius: float = 4.0) -> Image.Image:
    """A 3-state (normal / hover / pressed) rounded slot for the FX and send racks: borderless,
    see-through, so it takes on the panel's track color."""
    inner = Image.new("RGBA", (w, frame_h * 3), CLEAR)
    for idx in range(3):
        fill_c = fills[idx]

        def draw_slot(d: ImageDraw.ImageDraw, bw: int, bh: int, ss: int):
            d.rounded_rectangle([0, ss, bw - 1, bh - 1 - ss], radius=radius * ss, fill=fill_c)
            if plus_sign:
                cx, cy = bw - 8 * ss, bh / 2.0
                s = 2.6 * ss
                pc = (255, 255, 255, 90 if idx == 0 else 170)
                d.line([cx - s, cy, cx + s, cy], fill=pc, width=max(1, int(1.2 * ss)))
                d.line([cx, cy - s, cx, cy + s], fill=pc, width=max(1, int(1.2 * ss)))

        inner.paste(render_aa(w, frame_h, draw_slot), (0, idx * frame_h))
    cap_l = max(4, min(7, w // 5))
    cap_r = max(cap_l, round(w * 0.48)) if plus_sign else cap_l
    vcap = max(4, min(6, frame_h // 3))
    return wrap_9slice(inner, cap_l, vcap, cap_r, vcap)


def make_knob_stack(size: int, frames: int, acc_rgb, bipolar: bool = False) -> Image.Image:
    """A film strip of knob frames (minimum value first): soft disc, thin ring, the value as an arc in
    the accent color (from the bottom-left, or from the top for pan/width), and a small pointer."""
    strip = Image.new("RGBA", (size, size * frames), CLEAR)
    arc_col = rgba(acc_rgb)
    for i in range(frames):
        v = i / (frames - 1)

        def d_knob(d, w, h, ss):
            cx, cy = w / 2.0, h / 2.0
            r = min(w, h) / 2.0 - 0.5 * ss
            d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(0, 0, 0, 76))
            rr = r - 1.7 * ss
            box = [cx - rr, cy - rr, cx + rr, cy + rr]
            lw = max(2, int(1.8 * ss))
            d.arc(box, start=135, end=405, fill=(255, 255, 255, 70), width=lw)
            ang = 135.0 + 270.0 * v
            a0, a1 = (min(270.0, ang), max(270.0, ang)) if bipolar else (135.0, ang)
            if a1 - a0 > 0.5:
                d.arc(box, start=a0, end=a1, fill=arc_col, width=lw)
            rad = math.radians(ang)
            d.line([cx + math.cos(rad) * rr * 0.10, cy + math.sin(rad) * rr * 0.10,
                    cx + math.cos(rad) * rr * 0.66, cy + math.sin(rad) * rr * 0.66],
                   fill=(255, 255, 255, 240), width=max(2, int(1.6 * ss)))

        strip.paste(render_aa(size, size, d_knob), (0, i * size))
    return strip


def generate_scaled_assets(out_dir: Path, scale: float, acc: dict, accent_only: bool = False):
    """Renders the theme's PNGs at one scale. Accent-colored images use `acc`. With accent_only=True,
    only those are written: the per-accent sets that Umbra Settings swaps in.

    Look: borderless, rounded, see-through controls. On track panels and mixer strips, controls are
    dark see-through shapes, so they take on the track color; on the gray transport and toolbars they
    are light see-through shapes. "On" states use the accent; mute, solo, record and warnings keep
    their usual colors."""
    out_dir.mkdir(parents=True, exist_ok=True)
    S = lambda v: max(1, round(v * scale))
    N = not accent_only  # write the accent-independent images too

    def save(img, *names):
        for n in names:
            img.save(out_dir / n)

    def btn(w, h, fills, fgs, **kw):
        kw.setdefault("radius", 5.0)
        return make_pill_button(w, h, fills, None, fgs, **kw)

    white = (255, 255, 255, 255)
    white3 = [white] * 3

    # On track panels / mixer strips / envelope lanes: dark see-through
    P_FILL = [(0, 0, 0, 62), (0, 0, 0, 40), (0, 0, 0, 96)]
    P_FG = [(255, 255, 255, 228), white, white]
    P_DIM = [(255, 255, 255, 150), (255, 255, 255, 220), (255, 255, 255, 220)]
    # On the gray transport and toolbars: light see-through
    B_FILL = [(255, 255, 255, 16), (255, 255, 255, 34), (0, 0, 0, 52)]
    B_FG = [hex_rgba("#DEE3EC"), white, white]

    # "On" states, in the accent
    A_FILL = [rgba(mix(acc["a"], BASE_DARK, 0.56)), rgba(mix(acc["a"], BASE_DARK, 0.68)), rgba(mix(acc["a"], BASE_DARK, 0.44))]
    A_WEAK = [rgba(mix(acc["a"], BASE_DARK, 0.30), 220), rgba(mix(acc["a"], BASE_DARK, 0.40), 230), rgba(mix(acc["a"], BASE_DARK, 0.24), 230)]
    A_FG = [rgba(acc["text"])] * 3

    # Fixed-meaning colors, the same for every accent
    MUTE = [hex_rgba("#D96870"), hex_rgba("#E67A82"), hex_rgba("#BF5860")]
    SOLO = [hex_rgba("#E6BF6A"), hex_rgba("#F0CC7D"), hex_rgba("#CCA756")]
    RED = [hex_rgba("#DE5D65"), hex_rgba("#EB7179"), hex_rgba("#C24C54")]
    WARN = [hex_rgba("#8A6A34"), hex_rgba("#A07C3E"), hex_rgba("#74592B")]
    WARN_FG = [hex_rgba("#FCF0D4")] * 3
    LATCH = [hex_rgba("#6A4F8C"), hex_rgba("#7C5EA3"), hex_rgba("#574174")]
    WRITE = [hex_rgba("#8F4248"), hex_rgba("#A64D54"), hex_rgba("#763639")]
    DARK_TXT = [(28, 30, 34, 255)] * 3

    bw, bh = S(20), S(20)

    # --- Mute / Solo / Record ---
    if N:
        save(btn(bw, bh, P_FILL, P_FG, label="M"), "track_mute_off.png")
        save(btn(bw, bh, MUTE, white3, label="M"), "track_mute_on.png")
        save(btn(bw, bh, P_FILL, P_FG, label="S"), "track_solo_off.png")
        save(btn(bw, bh, SOLO, DARK_TXT, label="S"), "track_solo_on.png")
        rec_off = btn(bw, bh, P_FILL, [hex_rgba("#F0A3A8", 220), hex_rgba("#FF8A90"), hex_rgba("#FF8A90")], icon="rec")
        save(rec_off, "track_recarm_off.png", "track_recarm_auto.png", "track_recarm_norec.png", "track_recarm_auto_norec.png")
        save(btn(bw, bh, RED, white3, icon="rec"), "track_recarm_on.png", "track_recarm_auto_on.png")
        save(btn(S(18), bh, P_FILL, P_DIM, icon="mon"), "track_monitor_off.png", "mcp_monitor_off.png")
        save(btn(S(18), bh, P_FILL, P_DIM, icon="phase"), "track_phase_norm.png", "mcp_phase_norm.png")
    save(btn(bw, bh, A_FILL, A_FG, label="S"), "tcp_solodefeat_on.png", "mcp_solodefeat_on.png")
    save(btn(S(18), bh, A_FILL, white3, icon="mon"), "track_monitor_on.png", "mcp_monitor_on.png")
    save(btn(S(18), bh, A_WEAK, A_FG, icon="mon"), "track_monitor_auto.png", "mcp_monitor_auto.png")
    save(btn(S(18), bh, A_FILL, A_FG, icon="phase"), "track_phase_inv.png", "mcp_phase_inv.png")

    # --- FX button + bypass ---
    fx_w, byp_w = S(26), S(16)
    if N:
        save(btn(fx_w, bh, P_FILL, P_DIM, label="FX"), "track_fx_empty.png", "mcp_fx_empty.png", "track_fx_in_empty.png")
        save(btn(fx_w, bh, WARN, WARN_FG, label="FX"), "track_fx_dis.png", "mcp_fx_dis.png")
        save(btn(byp_w, bh, P_FILL, P_DIM, icon="power"), "track_fxempty_h.png", "track_fxempty_v.png")
        save(btn(byp_w, bh, WARN, WARN_FG, icon="power"), "track_fxoff_h.png", "track_fxoff_v.png", "envcp_bypass_on.png")
    save(btn(fx_w, bh, A_FILL, A_FG, label="FX"), "track_fx_norm.png", "mcp_fx_norm.png", "track_fx_in_norm.png")
    save(btn(byp_w, bh, A_FILL, A_FG, icon="power"), "track_fxon_h.png", "track_fxon_v.png", "envcp_bypass_off.png")

    # --- Routing (I/O) ---
    io_w = S(28)
    if N:
        save(btn(io_w, bh, P_FILL, P_FG, label="I/O"), "track_io.png", "track_io_dis.png", "mcp_io.png", "mcp_io_dis.png")
    save(btn(io_w, bh, A_FILL, A_FG, label="I/O"),
         *[f"{p}_io_{s}.png" for p in ("track", "mcp") for s in ("s", "r", "s_r", "s_dis", "r_dis", "s_r_dis")])

    # --- Automation mode: Read uses the accent; Touch / Latch / Write keep warning colors ---
    env_w = S(28)
    if N:
        save(btn(env_w, bh, P_FILL, P_FG, label="ENV"), "track_env.png", "mcp_env.png")
        save(btn(env_w, bh, WARN, WARN_FG, label="TCH"), "track_env_touch.png", "mcp_env_touch.png")
        save(btn(env_w, bh, LATCH, white3, label="LTC"), "track_env_latch.png", "mcp_env_latch.png", "track_env_preview.png", "mcp_env_preview.png")
        save(btn(env_w, bh, WRITE, white3, label="WR"), "track_env_write.png", "mcp_env_write.png")
    save(btn(env_w, bh, A_FILL, A_FG, label="RD"), "track_env_read.png", "mcp_env_read.png")

    # --- Record mode & mono/stereo ---
    if N:
        save(btn(S(24), bh, P_FILL, P_FG, label="IN"), "track_recmode_in.png", "mcp_recmode_in.png")
        save(btn(S(24), bh, P_FILL, P_DIM, label="--"), "track_recmode_off.png", "mcp_recmode_off.png")
        save(btn(S(22), bh, P_FILL, P_FG, label="ST"), "track_stereo.png", "mcp_stereo.png")
        save(btn(S(22), bh, [(0, 0, 0, 96), (0, 0, 0, 74), (0, 0, 0, 120)], white3, label="MO"), "track_mono.png", "mcp_mono.png")
    save(btn(S(24), bh, A_FILL, A_FG, label="OUT"), "track_recmode_out.png", "mcp_recmode_out.png")

    # --- Folder chevrons (borderless, white so they read on any track color) ---
    fw = S(16)
    no_bg = [(0, 0, 0, 0)] * 3
    if N:
        f_open = btn(fw, fw, no_bg, [(255, 255, 255, 215), white, white], icon="folder_open")
        save(f_open, "track_fcomp_off.png", "mcp_fcomp_off.png", "track_folder_on.png")
        save(btn(fw, fw, no_bg, [(255, 255, 255, 235), white, white], icon="folder_comp"), "track_fcomp_small.png")
        save(btn(fw, fw, no_bg, [(255, 255, 255, 170), white, white], icon="folder_tiny"), "track_fcomp_tiny.png", "mcp_fcomp_tiny.png")
        blank = Image.new("RGBA", (fw * 3, fw), CLEAR)
        save(blank, "track_folder_off.png", "track_folder_last.png", "mcp_folder_last.png")

        # Almost-clear folder backgrounds so REAPER never falls back to its built-in Classic folder-end lines
        flat_clear = wrap_9slice(Image.new("RGBA", (8, 8), (0, 0, 0, 1)), 2, 2, 2, 2)
        save(flat_clear, "folder_start.png", "folder_indent.png", "folder_end.png")
        # REAPER blits toolbar_bg.png without compositing over col_main_bg, so keep it opaque coal gray
        save(wrap_9slice(Image.new("RGBA", (8, 8), (*tone((42, 43, 45)), 255)), 2, 2, 2, 2), "toolbar_bg.png")

    # --- Inline FX & send racks: rounded see-through slots, no borders ---
    sw, sh = S(32), S(18)
    fx_lists = ["tcp_fxlist", "mcp_fxlist", "tcp_fxparm", "mcp_fxparm"]
    send_lists = ["tcp_sendlist", "mcp_sendlist"]
    # 2-state horizontal send-level fill (top half = soft accent fill behind send name up to send dB,
    # bottom half = clear so no double bars cut through the rotary knob on the right)
    sm_im = Image.new("RGBA", (S(32), S(28)), CLEAR)
    ImageDraw.Draw(sm_im).rounded_rectangle([S(1), S(1), S(30), S(13)], radius=S(3), fill=rgba(acc["a"], 48))
    send_meter = wrap_9slice(sm_im, S(4), S(3), S(4), S(3))
    for pfx in send_lists:
        save(send_meter, f"{pfx}_meter.png", f"{pfx}_meter2.png")
    if N:
        slot_norm = make_slot(sw, sh, [(0, 0, 0, 66), (0, 0, 0, 46), (0, 0, 0, 96)])
        slot_byp = make_slot(sw, sh, [hex_rgba("#E9BF74", 70), hex_rgba("#E9BF74", 92), hex_rgba("#E9BF74", 56)])
        slot_off = make_slot(sw, sh, [hex_rgba("#EE7680", 70), hex_rgba("#EE7680", 92), hex_rgba("#EE7680", 56)])
        slot_empty = make_slot(sw, sh, [(0, 0, 0, 28), (0, 0, 0, 46), (0, 0, 0, 70)], plus_sign=True)
        slot_mute = make_slot(sw, sh, [hex_rgba("#EE7680", 60), hex_rgba("#EE7680", 82), hex_rgba("#EE7680", 48)])
        list_bg = wrap_9slice(Image.new("RGBA", (S(16), S(16)), CLEAR), 3, 3, 3, 3)
        for pfx in fx_lists:
            save(slot_norm, f"{pfx}_norm.png")
            save(slot_byp, f"{pfx}_byp.png")
            save(slot_off, f"{pfx}_off.png")
            save(slot_empty, f"{pfx}_empty.png")
            save(list_bg, f"{pfx}_bg.png")
        for pfx in send_lists:
            save(slot_norm, f"{pfx}_norm.png", f"{pfx}_midihw.png")
            save(slot_mute, f"{pfx}_mute.png")
            save(slot_empty, f"{pfx}_empty.png")
            save(list_bg, f"{pfx}_bg.png")

    if N:
        # --- Fields (9-slice) ---
        def make_well(fill, radius: float = 5.0, w0: int = 24, h0: int = 20, chevron=None, cap_r: int = 0, base=None):
            def d_fn(d, bw_, bh_, ss):
                if base:  # solid surround, for places REAPER draws over black
                    d.rectangle([0, 0, bw_ - 1, bh_ - 1], fill=base)
                d.rounded_rectangle([0, 0, bw_ - 1, bh_ - 1], radius=radius * ss, fill=fill)
                if chevron:
                    cx, cy, s = bw_ - 8.5 * ss, bh_ / 2.0, 2.6 * ss
                    d.polygon([(cx - s, cy - s * 0.5), (cx + s, cy - s * 0.5), (cx, cy + s * 0.6)], fill=chevron)
            im = render_aa(S(w0), S(h0), d_fn)
            c = max(4, S(6))
            return wrap_9slice(im, c, c, max(c, S(cap_r)), c)

        # Track name fields: a rounded, lighter shade of the track's own panel color
        name_field = make_well((255, 255, 255, 46))
        save(name_field, "tcp_main_namebg.png", "tcp_namebg.png", "mcp_main_namebg.png", "mcp_namebg.png")
        save(make_well((255, 255, 255, 70)), "tcp_main_namebg_sel.png", "mcp_main_namebg_sel.png")
        # Record input: darker field with a drop-down arrow
        save(make_well((0, 0, 0, 58), w0=36, chevron=(255, 255, 255, 170), cap_r=16), "tcp_recinput.png", "mcp_recinput.png")
        # Transport readouts: a soft rounded field, solid (REAPER draws the readout over black)
        save(make_well((*tone((45, 46, 49)), 255), radius=6.0, base=(32, 33, 34, 255)), "transport_status_bg.png", "transport_bpm_bg.png", "transport_group_bg.png")

        # --- Sliders: a thin groove and a round handle (a pill-shaped handle on the mixer fader) ---
        def draw_horz_track(d, bw_, bh_, ss):
            cy = bh_ / 2.0
            th = 4 * ss
            d.rounded_rectangle([ss, cy - th / 2, bw_ - 1 - ss, cy + th / 2], radius=th / 2, fill=(0, 0, 0, 84))

        htrack = wrap_9slice(render_aa(S(28), S(18), draw_horz_track), S(6), S(4), S(6), S(4))
        save(htrack, "tcp_volbg.png", "tcp_panbg.png", "tcp_widthbg.png", "mcp_panbg.png", "mcp_widthbg.png",
             "envcp_faderbg.png", "gen_volbg_horz.png", "gen_panbg_horz.png")

        def draw_vert_track(d, bw_, bh_, ss):
            cx = bw_ / 2.0
            tw_ = 4 * ss
            d.rounded_rectangle([cx - tw_ / 2, 2 * ss, cx + tw_ / 2, bh_ - 1 - 2 * ss], radius=tw_ / 2, fill=(0, 0, 0, 84))

        vtrack = wrap_9slice(render_aa(S(24), S(32), draw_vert_track), S(4), S(6), S(4), S(6))
        save(vtrack, "mcp_volbg.png", "gen_volbg_vert.png")

        def draw_round_thumb(d, bw_, bh_, ss):
            cx, cy = bw_ / 2.0, bh_ / 2.0
            r = min(bw_, bh_) * 0.32
            d.ellipse([cx - r, cy - r + 0.9 * ss, cx + r, cy + r + 0.9 * ss], fill=(0, 0, 0, 80))
            d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=(246, 248, 251, 255))

        save(render_aa(S(14), S(18), draw_round_thumb), "tcp_volthumb.png", "tcp_panthumb.png", "tcp_widththumb.png",
             "mcp_panthumb.png", "mcp_widththumb.png", "envcp_fader.png", "transport_playspeedthumb.png",
             "gen_volthumb_horz.png", "gen_panthumb_horz.png")

        def draw_pill_thumb(d, bw_, bh_, ss):
            cx, cy = bw_ / 2.0, bh_ / 2.0
            pw, ph = 9 * ss, 5 * ss
            d.rounded_rectangle([cx - pw, cy - ph + ss, cx + pw, cy + ph + ss], radius=ph, fill=(0, 0, 0, 80))
            d.rounded_rectangle([cx - pw, cy - ph, cx + pw, cy + ph], radius=ph, fill=(246, 248, 251, 255))
            d.line([cx - pw * 0.45, cy, cx + pw * 0.45, cy], fill=(0, 0, 0, 90), width=max(1, ss))

        save(render_aa(S(22), S(30), draw_pill_thumb), "mcp_volthumb.png", "gen_volthumb_vert.png")

        # Knob backgrounds stay empty: the knob film strips below draw the whole knob
        empty_knob = Image.new("RGBA", (S(20), S(20)), CLEAR)
        save(empty_knob, "tcp_vol_knob_small.png", "tcp_pan_knob_small.png", "envcp_knob_small.png", "gen_knob_bg_small.png",
             "transport_knob_bg_small.png")

        # --- Meter background & clip lights ---
        # (REAPER draws meter images without transparency, so these are an opaque coal charcoal)
        meter_bg = (*tone((30, 31, 33)), 255)
        save(Image.new("RGBA", (8, 8), meter_bg), "meter_bg_v.png", "meter_bg_h.png")
        clip_v = Image.new("RGBA", (4, 8), meter_bg)
        ImageDraw.Draw(clip_v).rectangle([0, 4, 3, 7], fill=hex_rgba("#E86B72"))
        save(clip_v, "meter_clip_v.png", "meter_clip_v_rms2.png")
        clip_h = Image.new("RGBA", (8, 4), meter_bg)
        ImageDraw.Draw(clip_h).rectangle([4, 0, 7, 3], fill=hex_rgba("#E86B72"))
        save(clip_h, "meter_clip_h.png")

        # --- Rounded card corner mask for Track Headers (TCP) & Media Item clips (Playlist) ---
        def make_tcp_card_frame():
            cw, ch, ss = S(28), S(28), 4
            gutter = (*tone((34, 35, 37)), 255)
            big = Image.new("RGBA", (cw * ss, ch * ss), gutter)
            mask = Image.new("L", (cw * ss, ch * ss), 255)
            ImageDraw.Draw(mask).rounded_rectangle(
                [0, 1 * ss, cw * ss - 1, ch * ss - 1 - 1 * ss],
                radius=S(5) * ss,
                fill=0,
            )
            big.putalpha(mask)
            im = big.convert("RGBa").resize((cw, ch), Image.Resampling.LANCZOS).convert("RGBA")
            c = max(6, S(8))
            return wrap_9slice(im, c, c, c, c)

        save(make_tcp_card_frame(), "custom_tcp_card_frame.png")

        # --- Media item frames (slightly rounded Playlist clips, readable header band, crisp selection frame) ---
        def make_item_box(selected: bool):
            iw, ih, ss = S(28), S(36), 4
            lane_mask_col = (*tone((50, 51, 53)), 255)
            fill_col = (255, 255, 255, 34) if selected else (255, 255, 255, 10)
            hdr_col = (14, 15, 17, 118) if selected else (14, 15, 17, 138)
            out_col = (255, 255, 255, 248) if selected else (18, 19, 21, 205)
            r = S(6) * ss

            # 1. Inner clip content (body sheen + top title band) clipped to the rounded rectangle
            inner = Image.new("RGBA", (iw * ss, ih * ss), fill_col)
            ImageDraw.Draw(inner).rectangle([0, 0, iw * ss - 1, int(14 * scale * ss)], fill=hdr_col)
            in_mask = Image.new("L", (iw * ss, ih * ss), 0)
            ImageDraw.Draw(in_mask).rounded_rectangle([0, 0, iw * ss - 1, ih * ss - 1], radius=r, fill=255)

            # 2. Outer corner mask (Playlist lane gray outside the rounded corners so col_mi_bg never bleeds out square)
            big = Image.new("RGBA", (iw * ss, ih * ss), lane_mask_col)
            out_mask = Image.new("L", (iw * ss, ih * ss), 255)
            ImageDraw.Draw(out_mask).rounded_rectangle([0, 0, iw * ss - 1, ih * ss - 1], radius=r, fill=0)
            big.putalpha(out_mask)
            big = Image.alpha_composite(big, Image.composite(inner, Image.new("RGBA", (iw * ss, ih * ss), CLEAR), in_mask))

            # 3. Rounded border stroke
            ImageDraw.Draw(big).rounded_rectangle(
                [0, 0, iw * ss - 1, ih * ss - 1],
                radius=r,
                outline=out_col,
                width=max(1, int((1.8 if selected else 1.1) * ss)),
            )
            im = big.convert("RGBa").resize((iw, ih), Image.Resampling.LANCZOS).convert("RGBA")
            c = max(6, S(8))
            return wrap_9slice(im, c, max(c, S(16)), c, c)

        save(make_item_box(False), "item_bg.png")
        save(make_item_box(True), "item_bg_sel.png")

    # --- Clip buttons (top-left of each clip): rounded, borderless, 3 states of 14x14 (and 28x28 HiDPI) ---
    def item_glyph(kind):
        def g(d, w, h, ss, fg):
            cx, cy = w / 2.0, h / 2.0
            u = h / 14.0  # one unit at 14 px
            lw = max(1, int(1.3 * u))
            if kind in ("M", "i", "B", "T", "FX"):
                fnt = load_font(int(h * (0.50 if kind == "FX" else 0.62)), bold=True)
                bb = d.textbbox((0, 0), kind.lower() if kind == "FX" else kind, font=fnt)
                d.text((cx - (bb[2] - bb[0]) / 2 - bb[0], cy - (bb[3] - bb[1]) / 2 - bb[1]),
                       kind.lower() if kind == "FX" else kind, font=fnt, fill=fg)
            elif kind == "lock":
                d.rounded_rectangle([cx - 3.2 * u, cy - 0.6 * u, cx + 3.2 * u, cy + 3.6 * u], radius=u, fill=fg)
                d.arc([cx - 2.2 * u, cy - 4.2 * u, cx + 2.2 * u, cy + 0.6 * u], start=180, end=360, fill=fg, width=lw)
            elif kind == "note":
                for dy in (-2.6, 0.0, 2.6):
                    d.line([cx - 3.4 * u, cy + dy * u, cx + 3.4 * u, cy + dy * u], fill=fg, width=lw)
            elif kind == "env":
                d.line([(cx - 3.6 * u, cy + 2.6 * u), (cx - 1.2 * u, cy - 2.6 * u), (cx + 1.2 * u, cy + 1.2 * u), (cx + 3.6 * u, cy - 2.0 * u)], fill=fg, width=lw)
            elif kind == "group":
                d.rounded_rectangle([cx - 3.8 * u, cy - 2.2 * u, cx + 0.6 * u, cy + 2.2 * u], radius=2.2 * u, outline=fg, width=lw)
                d.rounded_rectangle([cx - 0.6 * u, cy - 2.2 * u, cx + 3.8 * u, cy + 2.2 * u], radius=2.2 * u, outline=fg, width=lw)
            elif kind == "pool":
                d.ellipse([cx - 3.8 * u, cy - 1.8 * u, cx - 0.2 * u, cy + 1.8 * u], outline=fg, width=lw)
                d.ellipse([cx + 0.2 * u, cy - 1.8 * u, cx + 3.8 * u, cy + 1.8 * u], outline=fg, width=lw)
            elif kind in ("rank", "rank_up", "rank_down"):
                s_ = 2.6 * u
                if kind != "rank_down":
                    d.polygon([(cx - s_, cy - 0.6 * u), (cx + s_, cy - 0.6 * u), (cx, cy - 3.4 * u)], fill=fg)
                if kind != "rank_up":
                    d.polygon([(cx - s_, cy + 0.6 * u), (cx + s_, cy + 0.6 * u), (cx, cy + 3.4 * u)], fill=fg)
        return g

    def save_item_button(base_name, kind, fills, fgs):
        for suffix, px in (("", 14), ("_hidpi", 28)):
            fr = S(px)
            strip = Image.new("RGBA", (fr * 3, fr), CLEAR)
            for idx in range(3):
                def d_ib(d, bw_, bh_, ss, idx=idx):
                    d.rounded_rectangle([0.5 * ss, 0.5 * ss, bw_ - 1 - 0.5 * ss, bh_ - 1 - 0.5 * ss], radius=bh_ * 0.28, fill=fills[idx])
                    item_glyph(kind)(d, bw_, bh_, ss, fgs[idx])
                strip.paste(render_aa(fr, fr, d_ib), (idx * fr, 0))
            strip.save(out_dir / f"{base_name}{suffix}.png")

    I_FILL = [(0, 0, 0, 70), (0, 0, 0, 50), (0, 0, 0, 100)]
    I_FG = [(255, 255, 255, 220), white, white]
    item_buttons = [("item_mute", "M"), ("item_fx", "FX"), ("item_props", "i"), ("item_lock", "lock"),
                    ("item_note", "note"), ("item_env", "env")]
    if N:
        for base, kind in item_buttons:
            off = "" if base == "item_props" else "_off"
            save_item_button(base + off, kind, I_FILL, I_FG)
        save_item_button("item_mute_on", "M", MUTE, white3)
        save_item_button("item_group", "group", I_FILL, I_FG)
        save_item_button("item_pooled", "pool", I_FILL, I_FG)
        save_item_button("item_rank", "rank", I_FILL, I_FG)
        save_item_button("item_rank_up", "rank_up", I_FILL, I_FG)
        save_item_button("item_rank_down", "rank_down", I_FILL, I_FG)
        save_item_button("item_timebase_beat", "B", I_FILL, I_FG)
        save_item_button("item_timebase_time", "T", I_FILL, I_FG)
    for base, kind in [("item_fx_on", "FX"), ("item_props_on", "i"), ("item_lock_on", "lock"), ("item_note_on", "note"),
                       ("item_env_on", "env"), ("item_group_sel", "group"), ("item_pooled_on", "pool"),
                       ("item_timebase_beat_on", "B"), ("item_timebase_time_on", "T")]:
        save_item_button(base, kind, A_FILL, A_FG)

    # --- Knobs (film strips, 25 frames): value arc in the accent ---
    for name, size, bipolar in [("tcp_vol_knob_stack.png", 20, False), ("tcp_pan_knob_stack.png", 20, True),
                                ("tcp_wid_knob_stack.png", 20, True), ("envcp_knob_stack.png", 20, False),
                                ("tcp_send_knob_stack.png", 23, False), ("tcp_send_knob_stack2.png", 18, False),
                                ("mcp_send_knob_stack.png", 18, False), ("tcp_fxparm_knob_stack.png", 23, False),
                                ("mcp_fxparm_knob_stack.png", 23, False)]:
        save(make_knob_stack(S(size), 25, acc["a"], bipolar=bipolar), name)

    # --- Meters: sleek continuous accent bar up to -3 dB, warm amber/coral only near 0 dB clip ---
    mh = 128
    hot1, hot2 = (240, 202, 120), (242, 122, 128)
    meter_trough = tone((26, 27, 29))
    mv = Image.new("RGBA", (32, mh), (*meter_trough, 255))
    mv_px = mv.load()
    unlit = [meter_trough, tone((24, 25, 27)), tone((38, 27, 29)), tone((28, 29, 31))]
    acc_lo = mix(acc["a"], WHITE, 0.94)
    acc_hi = mix(acc["a"], WHITE, 0.72)
    for y in range(mh):
        t = 1.0 - (y / (mh - 1))  # 1 = top (0 dB), 0 = bottom
        if t < 0.88:
            lit = mix(acc_hi, acc_lo, t / 0.88)
        elif t < 0.95:
            lit = mix(hot1, acc_hi, (t - 0.88) / 0.07)
        else:
            lit = mix(hot2, hot1, (t - 0.95) / 0.05)
        lit = tone(lit)
        states = [
            unlit[0], lit,                                       # normal
            unlit[1], mix(lit, meter_trough, 0.45),              # solo-dimmed
            unlit[2], (min(255, lit[0] + 12), lit[1], lit[2]),   # armed
            unlit[3], tone((112, 115, 122)),                     # muted
        ]
        for st_idx, c in enumerate(states):
            for dx in range(4):
                mv_px[st_idx * 4 + dx, y] = c if len(c) == 4 else (*c, 255)
    save(mv, "meter_strip_v.png", "meter_strip_v_rms.png")
    save(mv.transpose(Image.Transpose.ROTATE_90), "meter_strip_h.png", "meter_strip_h_rms.png")

    # --- Transport (light see-through on the gray bar; the Umbra Settings gear included) ---
    tw, th = S(28), S(26)
    if N:
        for icon_name, fn in [("home", "transport_home.png"), ("end", "transport_end.png"), ("stop", "transport_stop.png"),
                              ("pause", "transport_pause.png"), ("repeat", "transport_repeat_off.png"), ("gear", "transport_settings.png")]:
            save(btn(tw, th, B_FILL, B_FG, icon=icon_name, radius=6), fn)
        save(btn(S(32), th, B_FILL, white3, icon="play", radius=6), "transport_play.png")
        save(btn(tw, th, B_FILL, [hex_rgba("#EB8A90"), hex_rgba("#F5A4A9"), hex_rgba("#F5A4A9")], icon="rec", radius=6),
             "transport_record.png", "transport_record_loop.png", "transport_record_item.png")
        save(btn(tw, th, RED, white3, icon="rec", radius=6),
             "transport_record_on.png", "transport_record_loop_on.png", "transport_record_item_on.png")
        save(btn(S(32), th, B_FILL, B_FG, label="TAP", radius=6), "transport_tap.png")
    save(btn(S(32), th, A_FILL, white3, icon="play", radius=6), "transport_play_on.png")
    save(btn(tw, th, A_FILL, A_FG, icon="pause", radius=6), "transport_pause_on.png")
    save(btn(tw, th, A_FILL, A_FG, icon="repeat", radius=6), "transport_repeat_on.png")

    # --- Envelope lane buttons ---
    ew = S(20)
    if N:
        save(btn(ew, bh, P_FILL, P_FG, label="A"), "envcp_arm_off.png")
        save(btn(ew, bh, P_FILL, P_DIM, label="X"), "envcp_hide.png")
        save(btn(S(26), bh, P_FILL, P_FG, label="MOD"), "envcp_parammod.png")
        save(btn(S(26), bh, P_FILL, P_FG, label="LRN"), "envcp_learn.png")
    save(btn(ew, bh, A_FILL, A_FG, label="A"), "envcp_arm_on.png")
    save(btn(S(26), bh, A_FILL, A_FG, label="MOD"), "envcp_parammod_on.png")
    save(btn(S(26), bh, A_FILL, A_FG, label="LRN"), "envcp_learn_on.png")

    # --- Main & MIDI Editor toolbar buttons (30x30 x 3 frames at 100%): borderless ---
    tb_s = S(30)

    def save_tb(name: str, active: bool, glyph_fn, toggle_single: bool = False):
        if not active and not toggle_single and not N:
            return
        strip = Image.new("RGBA", (tb_s * 3, tb_s), CLEAR)
        if active:
            bgs = A_FILL
            fgs = [rgba(acc["text"]), white, white]
        elif toggle_single:
            # Single-file 3-frame toggle icon: frame 0 = off, frame 1 = hover, frame 2 = toggled ON (accent!)
            bgs = [(0, 0, 0, 0), (255, 255, 255, 30), A_FILL[0]]
            fgs = [hex_rgba("#DCE2EE"), white, rgba(acc["text"])]
        else:
            bgs = [(0, 0, 0, 0), (255, 255, 255, 30), (0, 0, 0, 52)]
            fgs = [hex_rgba("#DCE2EE"), white, white]
        for idx in range(3):
            bg, fg = bgs[idx], fgs[idx]

            def d_tb(d, bw_, bh_, ss):
                pad = 2 * ss
                d.rounded_rectangle([pad, pad, bw_ - 1 - pad, bh_ - 1 - pad], radius=7 * ss, fill=bg)
                glyph_fn(d, bw_, bh_, ss, fg)
            strip.paste(render_aa(tb_s, tb_s, d_tb), (idx * tb_s, 0))
        strip.save(out_dir / name)

    save_tb("toolbar_blank.png", False, lambda d, w, h, ss, fg: None)

    def g_doc_new(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 5.5*ss, cy - 7*ss, cx + 5.5*ss, cy + 7*ss], radius=1.5*ss, outline=fg, width=max(2, int(1.4*ss)))
        d.line([cx - 2.5*ss, cy, cx + 2.5*ss, cy], fill=fg, width=max(2, int(1.3*ss)))
        d.line([cx, cy - 2.5*ss, cx, cy + 2.5*ss], fill=fg, width=max(2, int(1.3*ss)))

    def g_folder(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 7*ss, cy - 4*ss, cx + 7*ss, cy + 5.5*ss], radius=1.5*ss, outline=fg, width=max(2, int(1.4*ss)))
        d.line([cx - 6.5*ss, cy - 5.5*ss, cx - 1.5*ss, cy - 5.5*ss], fill=fg, width=max(2, int(1.6*ss)))

    def g_save(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 6.5*ss, cy - 6.5*ss, cx + 6.5*ss, cy + 6.5*ss], radius=1.5*ss, outline=fg, width=max(2, int(1.4*ss)))
        d.rectangle([cx - 3.5*ss, cy - 6.5*ss, cx + 3.5*ss, cy - 2*ss], outline=fg, width=max(1, int(1.2*ss)))

    def g_sliders(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        for dy, kx in [(-4.5, -2.0), (0.0, 2.5), (4.5, -1.0)]:
            y = cy + dy * ss
            d.line([cx - 6.5*ss, y, cx + 6.5*ss, y], fill=fg, width=max(2, int(1.3*ss)))
            d.ellipse([cx + (kx - 1.7)*ss, y - 1.7*ss, cx + (kx + 1.7)*ss, y + 1.7*ss], fill=fg)

    def g_undo(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.arc([cx - 5.5*ss, cy - 4.5*ss, cx + 6.5*ss, cy + 6.5*ss], start=195, end=45, fill=fg, width=max(2, int(1.5*ss)))
        d.polygon([(cx - 7*ss, cy - 2.5*ss), (cx - 2.5*ss, cy - 6*ss), (cx - 2.5*ss, cy + 0.5*ss)], fill=fg)

    def g_redo(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.arc([cx - 6.5*ss, cy - 4.5*ss, cx + 5.5*ss, cy + 6.5*ss], start=135, end=345, fill=fg, width=max(2, int(1.5*ss)))
        d.polygon([(cx + 7*ss, cy - 2.5*ss), (cx + 2.5*ss, cy - 6*ss), (cx + 2.5*ss, cy + 0.5*ss)], fill=fg)

    def g_metro(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.polygon([(cx - 5.5*ss, cy + 6.5*ss), (cx + 5.5*ss, cy + 6.5*ss), (cx + 2.5*ss, cy - 6.5*ss), (cx - 2.5*ss, cy - 6.5*ss)], outline=fg, width=max(2, int(1.4*ss)))
        d.line([cx, cy + 4*ss, cx + 5*ss, cy - 5*ss], fill=fg, width=max(2, int(1.4*ss)))

    def g_xfade(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.line([cx - 6.5*ss, cy + 5*ss, cx + 6.5*ss, cy - 5*ss], fill=fg, width=max(2, int(1.4*ss)))
        d.line([cx - 6.5*ss, cy - 5*ss, cx + 6.5*ss, cy + 5*ss], fill=fg, width=max(2, int(1.4*ss)))

    def g_group(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 6.5*ss, cy - 3.5*ss, cx + 0.5*ss, cy + 3.5*ss], radius=3*ss, outline=fg, width=max(2, int(1.4*ss)))
        d.rounded_rectangle([cx - 0.5*ss, cy - 3.5*ss, cx + 6.5*ss, cy + 3.5*ss], radius=3*ss, outline=fg, width=max(2, int(1.4*ss)))

    def g_ripple(mode: int):
        def fn(d, w, h, ss, fg):
            cx, cy = w / 2, h / 2
            for k in range(mode + 1):
                x = cx - 4.5*ss + k * 4.0*ss
                d.line([x, cy - 5.5*ss, x, cy + 5.5*ss], fill=fg, width=max(2, int(1.4*ss)))
            d.polygon([(cx + 6.5*ss, cy), (cx + 2.5*ss, cy - 3.5*ss), (cx + 2.5*ss, cy + 3.5*ss)], fill=fg)
        return fn

    def g_env(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        pts = [(cx - 6.5*ss, cy + 4*ss), (cx - 2*ss, cy - 4*ss), (cx + 2.5*ss, cy + 2*ss), (cx + 6.5*ss, cy - 5*ss)]
        d.line(pts, fill=fg, width=max(2, int(1.5*ss)))

    def g_grid(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        for off in [-4.5, 0.0, 4.5]:
            d.line([cx + off*ss, cy - 6*ss, cx + off*ss, cy + 6*ss], fill=fg, width=max(1, int(1.2*ss)))
            d.line([cx - 6*ss, cy + off*ss, cx + 6*ss, cy + off*ss], fill=fg, width=max(1, int(1.2*ss)))

    def g_adaptive_grid(d, w, h, ss, fg):
        # Progressive zoom-scaled vertical grid bars (wide -> medium -> fine) + top ruler bar
        cx, cy = w / 2, h / 2
        lw = max(1, int(1.25 * ss))
        d.line([cx - 6.5*ss, cy - 5.5*ss, cx + 6.5*ss, cy - 5.5*ss], fill=fg, width=max(2, int(1.4*ss)))
        for ox, top_h in [(-6.2, 5.5), (-0.8, 5.5), (3.0, 3.2), (5.8, 5.5)]:
            d.line([cx + ox*ss, cy - top_h*ss, cx + ox*ss, cy + 6.0*ss], fill=fg, width=lw)
        # Small horizontal <-> adaptive scale cue at bottom
        ay = cy + 3.2 * ss
        d.line([cx - 4.5*ss, ay, cx + 1.5*ss, ay], fill=fg, width=lw)

    def g_snap(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.arc([cx - 5*ss, cy - 6*ss, cx + 5*ss, cy + 4*ss], start=180, end=360, fill=fg, width=max(2, int(1.6*ss)))
        d.line([cx - 5*ss, cy - 1*ss, cx - 5*ss, cy + 5.5*ss], fill=fg, width=max(2, int(1.6*ss)))
        d.line([cx + 5*ss, cy - 1*ss, cx + 5*ss, cy + 5.5*ss], fill=fg, width=max(2, int(1.6*ss)))

    def g_lock(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 5.5*ss, cy - 1*ss, cx + 5.5*ss, cy + 6.5*ss], radius=1.5*ss, outline=fg, width=max(2, int(1.4*ss)))
        d.arc([cx - 3.5*ss, cy - 6.5*ss, cx + 3.5*ss, cy + 1*ss], start=180, end=360, fill=fg, width=max(2, int(1.4*ss)))

    def g_dock(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 6.5*ss, cy - 5.5*ss, cx + 6.5*ss, cy + 5.5*ss], radius=1.5*ss, outline=fg, width=max(2, int(1.3*ss)))
        d.rectangle([cx - 6.5*ss, cy + 1.5*ss, cx + 6.5*ss, cy + 5.5*ss], fill=fg)

    def g_txt(txt: str):
        def fn(d, w, h, ss, fg):
            fnt = load_font(int(h * 0.34), bold=True)
            bb = d.textbbox((0, 0), txt, font=fnt)
            tw2, th2 = bb[2] - bb[0], bb[3] - bb[1]
            d.text((w/2 - tw2/2 - bb[0], h/2 - th2/2 - bb[1]), txt, font=fnt, fill=fg)
        return fn

    save_tb("toolbar_new.png", False, g_doc_new)
    save_tb("toolbar_load.png", False, g_folder)
    save_tb("toolbar_save.png", False, g_save)
    save_tb("toolbar_revert.png", False, g_undo)
    save_tb("toolbar_projprop.png", False, g_sliders)
    save_tb("toolbar_undo.png", False, g_undo)
    save_tb("toolbar_redo.png", False, g_redo)
    save_tb("toolbar_metro_off.png", False, g_metro)
    save_tb("toolbar_metro_on.png", True, g_metro)
    save_tb("toolbar_xfade_off.png", False, g_xfade)
    save_tb("toolbar_xfade_on.png", True, g_xfade)
    save_tb("toolbar_group_off.png", False, g_group)
    save_tb("toolbar_group_on.png", True, g_group)
    save_tb("toolbar_ripple_off.png", False, g_ripple(0))
    save_tb("toolbar_ripple_one.png", True, g_ripple(1))
    save_tb("toolbar_ripple_all.png", True, g_ripple(2))
    save_tb("toolbar_envitem_off.png", False, g_env)
    save_tb("toolbar_envitem_on.png", True, g_env)
    save_tb("toolbar_grid_off.png", False, g_grid)
    save_tb("toolbar_grid_on.png", True, g_grid)
    save_tb("toolbar_snap_off.png", False, g_snap)
    save_tb("toolbar_snap_on.png", True, g_snap)
    save_tb("toolbar_relsnap_off.png", False, g_snap)
    save_tb("toolbar_relsnap_on.png", True, g_snap)
    save_tb("toolbar_lock_off.png", False, g_lock)
    save_tb("toolbar_lock_on.png", True, g_lock)
    save_tb("toolbar_dock_off.png", False, g_dock)
    save_tb("toolbar_dock_on.png", True, g_dock)
    save_tb("toolbar_filter_off.png", False, g_txt("FLT"))
    save_tb("toolbar_filter_on.png", True, g_txt("FLT"))
    save_tb("toolbar_quant_off.png", False, g_txt("Q"))
    save_tb("toolbar_quant_on.png", True, g_txt("Q"))
    def g_note_rect(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.rounded_rectangle([cx - 6.5*ss, cy - 3.2*ss, cx + 6.5*ss, cy + 3.2*ss], radius=1.8*ss, fill=fg)

    def g_note_tri(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.polygon([(cx - 5.5*ss, cy - 5.5*ss), (cx + 6.0*ss, cy), (cx - 5.5*ss, cy + 5.5*ss)], fill=fg)

    def g_note_dia(d, w, h, ss, fg):
        cx, cy = w / 2, h / 2
        d.polygon([(cx, cy - 6.0*ss), (cx + 6.0*ss, cy), (cx, cy + 6.0*ss), (cx - 6.0*ss, cy)], fill=fg)

    save_tb("toolbar_replacemode.png", False, g_txt("RPL"), toggle_single=True)
    save_tb("toolbar_midi_step.png", False, g_txt("STP"), toggle_single=True)
    save_tb("toolbar_midi_itemsel_off.png", False, g_txt("ITM"))
    save_tb("toolbar_midi_itemsel_on.png", True, g_txt("ITM"))
    save_tb("toolbar_midi_tracksel_off.png", False, g_txt("TRK"))
    save_tb("toolbar_midi_tracksel_on.png", True, g_txt("TRK"))
    save_tb("toolbar_midi_mode_piano_roll.png", False, g_txt("PR"), toggle_single=True)
    save_tb("toolbar_midi_mode_named_notes.png", False, g_txt("NM"), toggle_single=True)
    save_tb("toolbar_midi_mode_event_list.png", False, g_txt("EV"), toggle_single=True)
    save_tb("toolbar_midi_mode_musical_notation.png", False, g_txt("NT"), toggle_single=True)
    save_tb("toolbar_midi_events_mode_normal_rectangle.png", False, g_note_rect, toggle_single=True)
    save_tb("toolbar_midi_events_mode_drum_triangle.png", False, g_note_tri, toggle_single=True)
    save_tb("toolbar_midi_events_mode_drum_diamond.png", False, g_note_dia, toggle_single=True)
    save_tb("toolbar_midi_events_mode_cycle.png", False, g_note_rect)
    save_tb("toolbar_midi_all_off.png", False, g_txt("ALL"))
    save_tb("toolbar_midi_all_on.png", True, g_txt("ALL"))
    save_tb("toolbar_color_midi_channel.png", False, g_txt("CH"), toggle_single=True)
    save_tb("toolbar_midi_notes_force_snap_scale.png", False, g_txt("KEY"), toggle_single=True)
    save_tb("toolbar_midi_panic_all_notes_off.png", False, g_txt("!"))
    save_tb("toolbar_midi_properties.png", False, g_sliders)
    save_tb("toolbar_midi_list.png", False, g_txt("LST"), toggle_single=True)
    save_tb("toolbar_midi_show_all_note_rows.png", False, g_txt("ALL"), toggle_single=True)
    save_tb("toolbar_midi_hide_unused_note_rows.png", False, g_txt("USE"), toggle_single=True)
    save_tb("toolbar_midi_hide_unused_unnamed_note_rows.png", False, g_txt("NAM"), toggle_single=True)
    save_tb("toolbar_umbra_adaptive_grid.png", False, g_adaptive_grid, toggle_single=True)
    save_tb("toolbar_umbra_chords.png", False, g_txt("CHD"), toggle_single=True)


def accent_theme_colors(acc: dict) -> dict:
    """The .ReaperTheme colors that follow the accent (Umbra Settings rewrites exactly these keys)."""
    a, light, sel, fill = acc["a"], acc["light"], acc["sel"], acc["fill"]
    c = colorref_t
    return {
        "col_main_resize2": c(a),
        "col_toolbar_text_on": c(light),
        "toolbararmed_color": c(a),
        "genlist_selbg": c(sel),
        "genlist_hilite_sel": c(mix(a, LIST_GRAY, 0.50)),
        "col_fadearm3": c(a),
        "col_tl_bgsel": c(a),
        "col_tl_bgsel2": c(a),
        "col_peaksfade": c(a),
        "col_peaksfade2": c(light),
        "col_mi_fades": c(light),
        "fadezone_color": c(a),
        "col_mi_fade2": c(light),
        "item_grouphl": c(a),
        "col_stretchmarker_h1": c(a),
        "take_marker": c(light),
        "activetake_tag": c(a),
        "marquee_fill": c(a),
        "marquee_outline": c(light),
        "marqueezoom_fill": c(a),
        "marqueezoom_outline": c(light),
        "areasel_fill": c(a),
        "areasel_outline": c(light),
        "col_cursor": c(a),
        "col_cursor2": c(mix(a, BASE_DARK, 0.80)),
        "guideline_color": c(a),
        "region": c(mix(a, LIST_GRAY, 0.45)),
        "region_edge": c(a),
        "timesig_sel_bg": c(fill),
        "col_vumid": c(light),
        "col_vubot": c(a),
        "col_vumidi": c(light),
        "col_vuind2": c(a),
        "mcp_sends_normal": c(WHITE),
        "mcp_sends_levels": colorref_t((0, 0, 0)),
        "midi_selbg": c(a),
        "midi_ofsnsel": c(a),
        "midi_editcurs": c(a),
        "midi_notebg": c(a),
        "midi_pkey3": c(mix(a, parse_hex("#D2D5DC"), 0.28)),
        "midi_noteon_flash": c(a),
        "tcp_list_scrollbar_mouseover": c(a),
        "mcp_list_scrollbar_mouseover": c(a),
        "midieditorlist_selbg": c(sel),
        "midieditorlist_selbg2": c(mix(a, LIST_GRAY, 0.30)),
        "col_explorer_sel": c(a),
        "col_explorer_seledge": c(light),
        "explorer_pitchtext": c(light),
        "auto_item_unsel": c(a),
        "env_trim_vol": c(a),
        "env_item_vol": c(a),
        "env_item_pan": c(a),
        "env_item_pitch": c(a),
        **{f"col_env{i}": c(a) for i in range(1, 17) if i != 3},
    }


def build_reapertheme_text(acc: dict) -> str:
    colors = {
        # Coal-gray surfaces: deep neutral anthracite charcoal without blue-slate cast
        "col_main_bg": colorref("#2A2B2D", override_os=True),
        "col_main_bg2": colorref("#2E2F32"),
        "col_main_text": colorref("#EEF0F4"),
        "col_main_text2": colorref("#ABAFB8"),
        "col_main_textshadow": colorref("#17181A"),
        "col_main_3dhl": colorref("#3E4045"),
        "col_main_3dsh": colorref("#1C1D1F"),
        "col_main_resize2": colorref("#82C4F2"),
        "col_main_editbk": colorref("#202123"),
        "col_nodarkmodemiscwnd": 0,
        "col_transport_editbk": colorref("#2D2E31"),
        "col_toolbar_text": colorref("#D4D7DF"),
        "col_toolbar_text_on": colorref("#9AD4FA"),
        "col_toolbar_frame": colorref("#3B3D42"),
        "toolbararmed_color": colorref("#82C4F2"),
        "toolbararmed_drawmode": drawmode(0.32),
        "io_text": colorref("#ECEEF3"),
        "io_3dhl": colorref("#3E4045"),
        "io_3dsh": colorref("#1B1C1E"),
        "genlist_bg": colorref("#232427"),
        "genlist_fg": colorref("#ECEEF3"),
        "genlist_grid": colorref("#2E3034"),
        "genlist_selbg": colorref("#3A5A7D"),
        "genlist_selfg": colorref("#FFFFFF"),
        "genlist_seliabg": colorref("#323439"),
        "genlist_seliafg": colorref("#DCE0E8"),
        "genlist_hilite": colorref("#2B2D31"),
        "genlist_hilite_sel": colorref("#466B94"),
        "col_buttonbg": colorref("#343539"),
        "col_tcp_text": colorref("#F2F4F8"),
        "col_tcp_textsel": colorref("#FFFFFF"),
        "col_seltrack": colorref("#3E4046"),
        "col_seltrack2": colorref("#383A40"),
        "tcplocked_color": colorref("#18191B"),
        "tcplocked_drawmode": drawmode(0.42),
        "col_tracklistbg": colorref("#222325"),
        "col_mixerbg": colorref("#232426"),
        "col_arrangebg": colorref("#2E2F32"),
        "arrange_vgrid": colorref("#3A3C41"),
        "col_fadearm": colorref("#EA7B82"),
        "col_fadearm2": colorref("#7AD9B3"),
        "col_fadearm3": colorref("#85C4F2"),
        "col_tl_fg": colorref("#DADCE3"),
        "col_tl_fg2": colorref("#8F939E"),
        "col_tl_bg": colorref("#232426"),
        "col_tl_bgsel": colorref("#80C2F2"),
        "timesel_drawmode": drawmode(0.16),
        "col_tl_bgsel2": colorref("#80C2F2"),
        "col_trans_bg": colorref("#252628"),
        "col_trans_fg": colorref("#EEF0F5"),
        "playrate_edited": colorref("#ECC474"),
        "selitem_dot": colorref("#FFFFFF"),
        # Playlist clips: neutral luminous gray base so track colors tint clips brightly & softly
        "col_mi_label": colorref("#F8F9FB"),
        "col_mi_label_sel": colorref("#FFFFFF"),
        "col_mi_label_float": colorref("#E3E6EC"),
        "col_mi_label_float_sel": colorref("#FFFFFF"),
        "col_mi_bg": colorref("#8A8D94"),
        "col_mi_bg2": colorref("#7E8188"),
        "col_tr1_itembgsel": colorref("#A4A8B0"),
        "col_tr2_itembgsel": colorref("#A4A8B0"),
        "itembg_drawmode": drawmode(0.72),
        "col_mi_note": colorref("#191A1D"),
        "col_mi_note_sel": colorref("#FFFFFF"),
        "col_tr1_peaks": colorref("#191A1D"),
        "col_tr2_peaks": colorref("#191A1D"),
        "col_tr1_ps2": colorref("#232428"),
        "col_tr2_ps2": colorref("#232428"),
        "col_peaksedge": colorref("#1D1E22"),
        "col_peaksedge2": colorref("#1D1E22"),
        "col_peaksedgesel": colorref("#131417"),
        "col_peaksedgesel2": colorref("#131417"),
        "cc_chase_drawmode": drawmode(0.25),
        "col_peaksfade": colorref("#88C8F5"),
        "col_peaksfade2": colorref("#7AD0F5"),
        "col_mi_fades": colorref("#DCEEFF"),
        "fadezone_color": colorref("#88C8F5"),
        "fadezone_drawmode": drawmode(0.20),
        "fadearea_color": colorref("#18191B"),
        "fadearea_drawmode": drawmode(0.30),
        "col_mi_fade2": colorref("#A8DCFA"),
        "col_mi_fade2_drawmode": drawmode(0.30),
        "item_grouphl": colorref("#7EDBB7"),
        "col_offlinetext": colorref("#F08A90"),
        "col_stretchmarker": colorref("#EDD07B"),
        "col_stretchmarker_h0": colorref("#F7E6B0"),
        "col_stretchmarker_h1": colorref("#88CCF5"),
        "col_stretchmarker_h2": colorref("#F08D93"),
        "col_stretchmarker_b": colorref("#FFFFFF"),
        "col_stretchmarkerm": colorref("#EBC372"),
        "col_stretchmarker_text": colorref("#FAF0CA"),
        "take_marker": colorref("#88CCF5"),
        "take_marker_sel": colorref("#FFFFFF"),
        "selitem_tag": colorref("#FFFFFF"),
        "activetake_tag": colorref("#7EDBB7"),
        # Alternating coal-gray Playlist lanes
        "col_tr1_bg": colorref("#343538"),
        "col_tr2_bg": colorref("#303133"),
        "selcol_tr1_bg": colorref("#3D3E42"),
        "selcol_tr2_bg": colorref("#393A3E"),
        "col_tr1_divline": colorref("#212224"),
        "col_tr2_divline": colorref("#212224"),
        "envlane_bg": colorref("#262729"),
        "col_envlane1_divline": colorref("#1F2022"),
        "col_envlane2_divline": colorref("#1F2022"),
        "mute_overlay_col": colorref("#18191B"),
        "mute_overlay_mode": drawmode(0.55),
        "inactive_take_overlay_col": colorref("#1A1B1D"),
        "inactive_take_overlay_mode": drawmode(0.42),
        "locked_overlay_col": colorref("#18191B"),
        "locked_overlay_mode": drawmode(0.35),
        "marquee_fill": colorref("#82C4F2"),
        "marquee_drawmode": drawmode(0.18),
        "marquee_outline": colorref("#C2E4FC"),
        "marqueezoom_fill": colorref("#7AD9B3"),
        "marqueezoom_drawmode": drawmode(0.18),
        "marqueezoom_outline": colorref("#B6F0D8"),
        "areasel_fill": colorref("#84C6F5"),
        "areasel_drawmode": drawmode(0.18),
        "areasel_outline": colorref("#C6E6FF"),
        "areasel_outlinemode": drawmode(0.80),
        "col_cursor": colorref("#F0C878"),
        "col_cursor2": colorref("#E0B460"),
        "playcursor_color": colorref("#F8F9FB"),
        "playcursor_drawmode": drawmode(0.86),
        # Bar / beat / subdivision grid lines on coal gray
        "col_gridlines2": colorref("#19191B"),
        "col_gridlines2dm": drawmode(0.74),
        "col_gridlines3": colorref("#212224"),
        "col_gridlines3dm": drawmode(0.55),
        "col_gridlines": colorref("#27282B"),
        "col_gridlines1dm": drawmode(0.42),
        "guideline_color": colorref("#88CCF5"),
        "guideline_drawmode": drawmode(0.78),
        # Regions / Markers / Tempo lane
        "region": colorref("#4A6D94"),
        "region_lane_bg": colorref("#212224"),
        "region_lane_text": colorref("#EEF0F5"),
        "region_edge": colorref("#8AC8F2"),
        "region_edge_sel": colorref("#FFFFFF"),
        "marker": colorref("#E8C072"),
        "marker_lane_bg": colorref("#232426"),
        "marker_lane_text": colorref("#F7E6BA"),
        "marker_edge": colorref("#E8C072"),
        "marker_edge_sel": colorref("#FFFFFF"),
        "col_tsigmark": colorref("#BDA2F2"),
        "ts_lane_bg": colorref("#242527"),
        "ts_lane_text": colorref("#EAE0FC"),
        "timesig_sel_bg": colorref("#547BA6"),
        # VU & LUFS meters (continuous modern accent bar: col_vudoint=0 disables 1980s scanline stripes)
        "col_vudoint": 0,
        "col_vuclip": colorref("#EA737A"),
        "col_vutop": colorref("#ECC674"),
        "col_vumid": colorref("#8AC8F5"),
        "col_vubot": colorref("#6FA8F2"),
        "col_vuintcol": colorref("#1B1C1E"),
        "col_vumidi": colorref("#84C8F5"),
        "col_vuind1": colorref("#232427"),
        "col_vuind2": colorref("#76D9B2"),
        "col_vuind3": colorref("#ECC674"),
        "col_vuind4": colorref("#EA737A"),
        "vu_gr_bgcol": colorref("#212225"),
        "vu_gr_fgcol": colorref("#ECC674"),
        # Inline FX & Send slot text colors
        "mcp_sends_normal": colorref("#D8EEFC"),
        "mcp_sends_muted": colorref("#A5A9B3"),
        "mcp_send_midihw": colorref("#DED0FA"),
        "mcp_sends_levels": colorref("#84C8F5"),
        "mcp_fx_normal": colorref("#EEF0F5"),
        "mcp_fx_bypassed": colorref("#F2D28B"),
        "mcp_fx_offlined": colorref("#F29B9F"),
        "mcp_fxparm_normal": colorref("#DDE0E8"),
        "mcp_fxparm_bypassed": colorref("#AFB3BD"),
        "mcp_fxparm_offlined": colorref("#F29B9F"),
        # Coal-Gray Piano Roll palette
        "midi_rulerbg": colorref("#232427"),
        "midi_rulerfg": colorref("#DDE0E8"),
        "midi_trackbg1": colorref("#313235"),
        "midi_trackbg2": colorref("#2A2B2E"),
        "midi_trackbg_outer1": colorref("#222326"),
        "midi_trackbg_outer2": colorref("#1F2022"),
        "midi_selpitch1": colorref("#3E4046"),
        "midi_selpitch2": colorref("#37393F"),
        "midi_selbg": colorref("#82C4F2"),
        "midi_selbg_drawmode": drawmode(0.18),
        "midioct": colorref("#4B4E55"),
        "midi_grid2": colorref("#18191B"),
        "midi_griddm2": drawmode(0.76),
        "midi_grid3": colorref("#202124"),
        "midi_griddm3": drawmode(0.58),
        "midi_grid1": colorref("#26272B"),
        "midi_griddm1": drawmode(0.45),
        "midi_gridhc": colorref("#494C53"),
        "midi_gridhcdm": drawmode(0.85),
        "midi_gridh": colorref("#222326"),
        "midi_gridhdm": drawmode(0.60),
        "midi_ccbut": colorref("#2A2B2E"),
        "midi_ccbut_text": colorref("#E6E8EE"),
        "midi_ccbut_arrow": colorref("#BABDC6"),
        "midi_inline_trackbg1": colorref("#2E2F33"),
        "midi_inline_trackbg2": colorref("#28292C"),
        "midioct_inline": colorref("#45484F"),
        "midi_endpt": colorref("#ECC674"),
        "midi_notebg": colorref("#6FA8F2"),
        "midi_notefg": colorref("#162030"),
        "midi_notemute": colorref("#666972"),
        "midi_notemute_sel": colorref("#B8BCC6"),
        "midi_itemctl": colorref("#32343A"),
        "midi_ofsn": colorref("#5B687C"),
        "midi_ofsnsel": colorref("#8AC8F5"),
        "midi_editcurs": colorref("#6FA8F2"),
        "midi_pkey1": colorref("#E6E8EC"),
        "midi_pkey2": colorref("#1F2023"),
        "midi_pkey3": colorref("#BDC4D0"),
        "midi_noteon_flash": colorref("#6FA8F2"),
        "tcp_list_scrollbar": colorref("#9498A2"),
        "tcp_list_scrollbar_mode": drawmode(0.45),
        "tcp_list_scrollbar_mouseover": colorref("#6FA8F2"),
        "tcp_list_scrollbar_mouseover_mode": drawmode(0.85),
        "mcp_list_scrollbar": colorref("#9498A2"),
        "mcp_list_scrollbar_mode": drawmode(0.45),
        "mcp_list_scrollbar_mouseover": colorref("#6FA8F2"),
        "mcp_list_scrollbar_mouseover_mode": drawmode(0.85),
        "midi_leftbg": colorref("#222326"),
        "midifont_col_light_unsel": colorref("#F5F7FA"),
        "midifont_col_dark_unsel": colorref("#15241C"),
        "midifont_mode_unsel": drawmode(0.88),
        "midifont_col_light": colorref("#FFFFFF"),
        "midifont_col_dark": colorref("#241313"),
        "midifont_mode": drawmode(0.92),
        "midieditorlist_bg": colorref("#222326"),
        "midieditorlist_fg": colorref("#ECEEF3"),
        "midieditorlist_grid": colorref("#2F3034"),
        "midieditorlist_selbg": colorref("#3C5C80"),
        "midieditorlist_selfg": colorref("#FFFFFF"),
        "midieditorlist_seliabg": colorref("#303237"),
        "midieditorlist_seliafg": colorref("#DCE0E8"),
        "midieditorlist_bg2": colorref("#27282B"),
        "midieditorlist_fg2": colorref("#BABDC6"),
        "midieditorlist_selbg2": colorref("#355273"),
        "midieditorlist_selfg2": colorref("#EEF0F5"),
        # Media explorer & Dockers
        "col_explorer_sel": colorref("#6EAEE0"),
        "col_explorer_seldm": drawmode(0.32),
        "col_explorer_seledge": colorref("#92CCF7"),
        "explorer_grid": colorref("#303136"),
        "explorer_pitchtext": colorref("#A8D8FA"),
        "docker_shadow": colorref("#18191B"),
        "docker_selface": colorref("#323338"),
        "docker_unselface": colorref("#222326"),
        "docker_text": colorref("#A5A9B3"),
        "docker_text_sel": colorref("#F5F7FA"),
        "docker_bg": colorref("#1F2022"),
        "windowtab_bg": colorref("#1F2022"),
        # All 16 Automation Envelopes: default Volume & 1st FX Parameter follow the Accent color; remaining slots use softened pastels
        "auto_item_unsel": colorref("#6FA8F2"),
        "col_env1": colorref("#6FA8F2"),   # Track Volume — default Accent color
        "col_env2": colorref("#F0BC7A"),   # Track Pan — soft warm apricot
        "env_trim_vol": colorref("#6FA8F2"),
        "col_env3": colorref("#EE8D92"),   # Mute — soft rose coral
        "col_env4": colorref("#7AD9B3"),   # Pre-FX Vol — soft seafoam mint
        "env_track_mute": colorref("#EE8D92"),
        "col_env5": colorref("#6FA8F2"),   # FX Param 1 (default parameter automation) — Accent color
        "col_env6": colorref("#9AC6F7"),   # FX Param 2 — light Accent sky
        "col_env7": colorref("#EDD282"),   # FX Param 3 — soft honey gold
        "col_env8": colorref("#EE9EC9"),   # FX Param 4 — soft blossom pink
        "col_env9": colorref("#94BEF5"),   # FX Param 5 — soft periwinkle
        "col_env10": colorref("#9ED994"),  # FX Param 6 — soft pistachio sage
        "col_env11": colorref("#F2AA85"),  # FX Param 7 — soft peach
        "col_env12": colorref("#CCA8F0"),  # FX Param 8 — soft lilac
        "col_env13": colorref("#82D6C4"),  # FX Param 9 — soft eucalyptus
        "col_env14": colorref("#E8C589"),  # FX Param 10 — soft warm sand
        "col_env15": colorref("#8CCCEB"),  # FX Param 11 — soft powder cyan
        "col_env16": colorref("#EB9EB5"),  # FX Param 12 — soft dusty rose
        "env_item_vol": colorref("#7AD9B3"),
        "env_item_pan": colorref("#F0BC7A"),
        "env_item_mute": colorref("#EE8D92"),
        "env_item_pitch": colorref("#BFA3F2"),
        "pinned_track_gap": colorref("#3C3E44"),
        "pinned_track_gap_unreachable": colorref("#52373B"),
        "pinned_track_gap_mode": drawmode(0.85),
    }

    colors.update(accent_theme_colors(acc))

    lines = ["[color theme]"]
    for k, v in colors.items():
        lines.append(f"{k}={v}")

    lines.append("[REAPER]")
    lines.append(f"lb_font={encode_logfont(12, 500, 'IBM Plex Sans')}")
    lines.append(f"lb_font2={encode_logfont(11, 400, 'IBM Plex Sans')}")
    lines.append(f"tl_font={encode_logfont(12, 600, 'IBM Plex Sans')}")
    lines.append(f"trans_font={encode_logfont(12, 500, 'Fira Mono')}")
    lines.append(f"mi_font={encode_logfont(11, 600, 'IBM Plex Sans')}")
    # Font slots 1..5 (100%), 6..10 (150%), 11..15 (200%)
    # Slots 1/2/3 = IBM Plex Sans (UI labels & titles); slots 4/5 = Fira Mono (dB readouts & Transport clock)
    font_specs = [
        (0, 11, 500, "IBM Plex Sans"),
        # 100% scale: 1=small(11), 2=reg(12), 3=bold-title(12), 4=readout-mono(11), 5=clock-mono(15)
        (1, 11, 500, "IBM Plex Sans"), (2, 12, 400, "IBM Plex Sans"), (3, 12, 600, "IBM Plex Sans"),
        (4, 11, 500, "Fira Mono"),     (5, 15, 700, "Fira Mono"),
        # 150% scale: font 6..10
        (6, 16, 500, "IBM Plex Sans"), (7, 18, 400, "IBM Plex Sans"), (8, 18, 600, "IBM Plex Sans"),
        (9, 16, 500, "Fira Mono"),     (10, 22, 700, "Fira Mono"),
        # 200% scale: font 11..15
        (11, 22, 500, "IBM Plex Sans"), (12, 24, 400, "IBM Plex Sans"), (13, 24, 600, "IBM Plex Sans"),
        (14, 22, 500, "Fira Mono"),     (15, 30, 700, "Fira Mono"),
    ]
    for idx, sz, wt, face in font_specs:
        lines.append(f"user_font{idx}={encode_logfont(sz, wt, face)}")
    lines.append("ui_img=Umbra")
    return "\n".join(lines) + "\n"


# Flat macOS-style SWELL chrome in neutral coal gray: combo_bg == combo_bg2 (no Vista two-tone gradient)
# and *_hilight == *_shadow (clean 1px flat border instead of Win95/Vista 3D raised/sunken bevels!)
SWELL_NEUTRAL = [
    ("_3dface", "#2A2B2D"), ("_3dshadow", "#36383C"), ("_3dhilight", "#36383C"), ("_3ddkshadow", "#202123"),
    ("button_bg", "#343539"), ("button_text", "#F4F5F8"), ("button_text_disabled", "#82858E"),
    ("button_shadow", "#424449"), ("button_hilight", "#424449"),
    ("checkbox_text", "#F4F5F8"), ("checkbox_text_disabled", "#82858E"), ("checkbox_inter", "#3D3F44"), ("checkbox_bg", "#212224"),
    ("scrollbar", "#232426"), ("scrollbar_fg", "#6A6D75"), ("scrollbar_bg", "#232426"),
    ("edit_bg", "#202123"), ("edit_bg_disabled", "#28292C"), ("edit_text", "#F5F6F9"), ("edit_text_disabled", "#82858E"),
    ("edit_text_sel", "#FFFFFF"), ("edit_hilight", "#393B40"), ("edit_shadow", "#393B40"),
    ("info_bk", "#303135"), ("info_text", "#F5F6F9"),
    ("menu_bg", "#28292C"), ("menu_shadow", "#36383C"), ("menu_hilight", "#36383C"), ("menu_text", "#F2F4F7"),
    ("menu_text_disabled", "#7E818A"), ("menu_text_sel", "#FFFFFF"), ("menu_scroll", "#474950"),
    ("menu_scroll_arrow", "#C5C8D0"), ("menu_submenu_arrow", "#BABDC6"),
    ("menubar_bg", "#222325"), ("menubar_text", "#E6E8EE"), ("menubar_text_disabled", "#7B7E87"),
    ("menubar_bg_sel", "#34363A"), ("menubar_text_sel", "#FFFFFF"),
    ("trackbar_track", "#1F2022"), ("trackbar_mark", "#404248"), ("trackbar_knob", "#DCE0E8"),
    ("label_text", "#EEF0F4"), ("label_text_disabled", "#82858E"),
    ("combo_text", "#F4F5F8"), ("combo_text_disabled", "#82858E"), ("combo_bg", "#343539"), ("combo_bg2", "#343539"),
    ("combo_shadow", "#424449"), ("combo_hilight", "#424449"), ("combo_arrow", "#DCE0E8"), ("combo_arrow_press", "#FFFFFF"),
    ("listview_bg", "#232427"), ("listview_text", "#EEF0F4"), ("listview_text_sel", "#FFFFFF"),
    ("listview_bg_sel_inactive", "#323438"), ("listview_text_sel_inactive", "#E2E4EB"), ("listview_grid", "#2D2E32"),
    ("listview_hdr_arrow", "#C5C8D0"), ("listview_hdr_shadow", "#37393E"), ("listview_hdr_hilight", "#37393E"),
    ("listview_hdr_bg", "#2A2B2E"), ("listview_hdr_text", "#D4D7DF"),
    ("treeview_bg", "#232427"), ("treeview_text", "#EEF0F4"), ("treeview_text_sel", "#FFFFFF"),
    ("treeview_bg_sel_inactive", "#323438"), ("treeview_text_sel_inactive", "#E2E4EB"), ("treeview_arrow", "#BABDC6"),
    ("tab_shadow", "#3B3D42"), ("tab_hilight", "#3B3D42"), ("tab_text", "#EEF0F4"),
    ("group_text", "#D0D3DC"), ("group_shadow", "#36383D"), ("group_hilight", "#36383D"),
]


def swell_accent(acc: dict) -> dict:
    """The Linux menu/dialog colors that follow the accent (Umbra Settings rewrites exactly these keys)."""
    a, sel = acc["a"], acc["sel"]
    return {
        "checkbox_fg": hex_out(a),
        "edit_cursor": hex_out(acc["light"]),
        "edit_bg_sel": hex_out(mix(a, BASE_DARK, 0.50)),
        "menu_bg_sel": hex_out(sel),
        "progress": hex_out(a),
        "listview_bg_sel": hex_out(sel),
        "treeview_bg_sel": hex_out(sel),
        "focusrect": hex_out(a),
        "focus_hilight": hex_out(mix(a, BASE_DARK, 0.35)),
    }


def build_swell_text(acc: dict) -> str:
    lines = [
        "; Umbra studio-gray native UI theme for Linux REAPER (SWELL)",
        "; Copy as libSwell-user.colortheme into REAPER's resource path (Umbra Setup does this).",
        "",
        "default_font_face IBM Plex Sans", "default_font_size 13", "menubar_height 22", "menubar_font_size 12",
        "menubar_spacing_width 10", "menubar_margin_width 8", "scrollbar_width 12", "scrollbar_min_thumb_height 18",
        "combo_height 22", "",
    ]
    lines += [f"{k} {hex_out(parse_hex(v))}" for k, v in SWELL_NEUTRAL]
    lines += [f"{k} {v}" for k, v in swell_accent(acc).items()]
    return "\n".join(lines) + "\n"


def build_rtconfig_text(acc: dict) -> str:
    acc_r, acc_g, acc_b = tone(acc["a"])
    return """; Umbra Theme for REAPER 7+
; Minimal studio-gray, responsive WALTER configuration with nested folder hierarchy & inline FX/Sends.
; License: MIT

version 7.0
use_pngs 1
use_overlays 0
tcp_showborders 0
mcp_showborders 0
trans_showborders 0
peaksedges 0
tinttcp 332
tcp_folderindent 0
tcp_heights 4 28 58 64
tcp_master_minheight 44
envcp_min_height 28
mcp_min_height 240 84
tcp_vupeakwidth 2
mcp_vupeakheight 2
mcp_mastervupeakheight 3
no_meter_reclbl 1
tcp_voltext_flags 12
mcp_voltext_flags 5
mcp_master_voltext_flags 5

tcp_vol_zeroline FF6E7178
tcp_pan_zeroline 996E7178
mcp_vol_zeroline FF6E7178
mcp_pan_zeroline 996E7178
trans_speed_zeroline 996E7178
gen_vol_zeroline FF6E7178
gen_pan_zeroline FF6E7178

misc_dpi_translate 50 100
misc_dpi_translate 134 150
misc_dpi_translate 174 200

adjuster_script "Umbra Settings.lua"

; ----------------- CUSTOMISABLE THEME PARAMETERS -----------------
define_parameter umbra_folder_indent    'Folder: Indent width (px)'                 16 0 32
define_parameter umbra_folder_mode      'Folder: Mode (0=Stepped, 1=Flat, 2=Smart)' 0  0 2
define_parameter umbra_folder_lines     'Folder: Hierarchy guide bar'               0  0 1
define_parameter umbra_tcp_tint         'TCP: Track color tint (%)'                 75 0 100
define_parameter umbra_tcp_sel_boost    'TCP: Selected brightness boost (%)'        18 0 50
define_parameter umbra_tcp_sel_bar      'TCP: Selected track accent bar'            1  0 1
define_parameter umbra_tcp_meter_w      'TCP: Meter width (px)'                     12 4 36
define_parameter umbra_tcp_fx_w         'TCP: Inline FX & Sends width (px)'         148 70 300
define_parameter umbra_tcp_show_sends   'TCP: Show inline Sends block'              1  0 1
define_parameter umbra_mcp_tint         'MCP: Strip color tint (%)'                 75 0 100
define_parameter umbra_mcp_meter_w      'MCP: Meter width (px)'                     16 8 36
define_parameter umbra_trans_center     'Transport: Center main controls'           1  0 1
; Accent color (set by Umbra Settings together with the accent-colored images)
define_parameter umbra_acc_r            'Accent: red'                               @ACC_R@ 0 255
define_parameter umbra_acc_g            'Accent: green'                             @ACC_G@ 0 255
define_parameter umbra_acc_b            'Accent: blue'                              @ACC_B@ 0 255

macro calcScale s
    set s 1
endmacro

; ===================================================================
; TRACK CONTROL PANEL (TCP) — Clean + Inline FX & Sends + Responsive
; ===================================================================
macro drawUmbraTcp Scale
    clear tcp.*
    set tcp.size * Scale [320 58 170]
    set font_sm   Scale==1 [1] Scale==1.5 [6]  [11]
    set font_reg  Scale==1 [2] Scale==1.5 [7]  [12]
    set font_bold Scale==1 [3] Scale==1.5 [8]  [13]
    set font_val  Scale==1 [4] Scale==1.5 [9]  [14]

    ; Track color, lifted a little toward white so it reads clearly on coal gray
    set soft_tr    + 48 * 0.76 trackcolor_r
    set soft_tg    + 49 * 0.76 trackcolor_g
    set soft_tb    + 51 * 0.76 trackcolor_b
    ; Panel color: the track color (lifted toward white) over coal gray, brighter when selected
    set base_r     ?track_selected 64 48
    set base_g     ?track_selected 65 49
    set base_b     ?track_selected 69 52
    set t_ratio    ?trackcolor_valid / umbra_tcp_tint 100 0
    set boost      ?track_selected * umbra_tcp_sel_boost 0.7 0
    set bg_r       + + * base_r - 1 t_ratio * soft_tr t_ratio boost
    set bg_g       + + * base_g - 1 t_ratio * soft_tg t_ratio boost
    set bg_b       + + * base_b - 1 t_ratio * soft_tb t_ratio boost
    set bg_r       bg_r{0}>255 255 bg_r
    set bg_g       bg_g{0}>255 255 bg_g
    set bg_b       bg_b{0}>255 255 bg_b
    ; Name field: a rounded, lighter shade of the panel (tcp_main_namebg.png, 18% white); text dark or
    ; white, whichever reads better on it
    set nm_lum     + 46 * 0.82 + + * 0.299 bg_r * 0.587 bg_g * 0.114 bg_b
    set nm_dark    nm_lum{0}>150 1 0

    set th_super  * Scale 14
    set th_slim   * Scale 46
    set th_tall   * Scale 78
    set is_super  h<th_super{0} 1 0
    set is_slim   h<th_slim{0}  1 0
    set is_tall   h>=th_tall{0} 1 0

    ; --- Folder Indentation (Stepped / Flat / Smart-balanced) ---
    set raw_depth  ?trackpinned 0 folderdepth<0 0 folderdepth
    set eff_depth  umbra_folder_mode==1 0 \
                   umbra_folder_mode==2 - maxfolderdepth raw_depth \
                   raw_depth
    set indent_px  * Scale * eff_depth umbra_folder_indent

    ; --- Index & Folder Chevron Column (generous width so "[23]" never crowds the left edge) ---
    set idx_x      + indent_px * Scale 6
    set idx_w      * Scale 26
    set slim_fcy   - h * Scale 14
    set norm_fcy   - h * Scale 20
    set fcomp_x    + idx_x * Scale 5
    set s14        * Scale 14
    set s16        * Scale 16
    set s18        * Scale 18
    set s5         * Scale 5
    set idx_cy     folderstate==1 * Scale 2 * 0.5 - h s18
    set tcp.trackidx ?is_super{0} [0] ?is_slim{0} [idx_x idx_cy idx_w s18] [idx_x s5 idx_w s18]
    set tcp.trackidx.font font_sm
    set tcp.trackidx.margin [0 0 0 0 0.5]
    set tcp.trackidx.color ?track_selected [255 255 255] ?nm_dark{0} [30 33 40] [232 238 248]

    set tcp.foldercomp ?is_super{0} [0] folderstate!=1 [0] ?is_slim{0} [fcomp_x slim_fcy{0} s16 s14] [fcomp_x norm_fcy{0} s16 s16]
    set tcp.folder [0]

    ; --- Right Edge Stereo Meter (clean modern twin bars without cramped scale numbers unless widened >= 28px) ---
    set m_pad      * Scale 3
    set mw         * Scale umbra_tcp_meter_w
    set mx         - - w mw m_pad
    set mh_pad     - h * m_pad 2
    set show_tscale umbra_tcp_meter_w>=28 1 0
    set tcp.meter  ?is_super{0} [0] [mx m_pad mw mh_pad]
    set tcp.meter.vu.div [2]
    set tcp.meter.readout.color !show_tscale{0} [0 0 0 0 0 0 0 0] [225 232 242 230 0 0 0 0]
    set tcp.meter.scale.color.lit.top !show_tscale{0} [0 0 0 0 0 0 0 0] [255 255 255 200 0 0 0 0]
    set tcp.meter.scale.color.lit.bottom !show_tscale{0} [0 0 0 0 0 0 0 0] [180 190 205 160 0 0 0 0]
    set tcp.meter.scale.color.unlit.top !show_tscale{0} [0 0 0 0 0 0 0 0] [140 150 168 140 0 0 0 0]
    set tcp.meter.scale.color.unlit.bottom !show_tscale{0} [0 0 0 0 0 0 0 0] [120 130 148 120 0 0 0 0]

    ; --- Responsive Inline FX & Sends Rack (between main controls and meter) ---
    set main_x     + idx_x + idx_w * Scale 4
    set avail_w    - - mx main_x * Scale 6
    set min_rack_a * Scale 205
    set wide_avail * Scale 360

    set want_rack  ?is_super{0} 0 avail_w{0}<min_rack_a{0} 0 1
    set slim_rw    * Scale 96
    set norm_rw    * Scale umbra_tcp_fx_w
    set base_rw    ?is_slim{0} slim_rw norm_rw
    set extra_rw   avail_w{0}>wide_avail{0} * 0.40 - avail_w wide_avail 0
    set rack_w     !want_rack{0} 0 + base_rw extra_rw
    set max_rw     * 0.50 avail_w
    set rack_w     rack_w{0}>max_rw{0} max_rw rack_w
    set rack_x     - - mx rack_w * Scale 5
    set ctrl_w     !want_rack{0} avail_w - - rack_x main_x * Scale 6

    set has_fx     !tcp_fxlist_enabled 0 1
    set has_sends  !tcp_sends_enabled 0 !umbra_tcp_show_sends 0 ?is_slim{0} 0 1
    set split_th   * Scale 168
    set side_split rack_w{0}>=split_th{0} 1 0

    set fx_half_w  * 0.52 rack_w
    set snd_x      + rack_x + fx_half_w * Scale 3
    set snd_w      - - rack_w fx_half_w * Scale 3
    set rack_y     * Scale 3
    set rack_h     - h * Scale 6
    set half_h     - * 0.5 rack_h * Scale 1
    set snd_y      + rack_y + half_h * Scale 2
    set snd_rem_h  - rack_h + half_h * Scale 2

    set tcp.fxlist !want_rack{0} [0] !has_fx{0} [0] \
                   !has_sends{0} [rack_x rack_y rack_w rack_h] \
                   ?side_split{0} [rack_x rack_y fx_half_w rack_h] \
                   [rack_x rack_y rack_w half_h]
    set tcp.fxlist.font   + font_sm * Scale [0 18 44 160]
    set tcp.fxlist.margin * Scale [5 0 5 0 0 0 14 2]

    set tcp.sendlist !want_rack{0} [0] !has_sends{0} [0] \
                     !has_fx{0} [rack_x rack_y rack_w rack_h] \
                     ?side_split{0} [snd_x rack_y snd_w rack_h] \
                     [rack_x snd_y rack_w snd_rem_h]
    set tcp.sendlist.font   + font_sm * Scale [0 18 44 150]
    set tcp.sendlist.margin * Scale [6 0 4 0 0 16 0 2]

    ; --- Row 1: Track Name + (Slim Vol Knob) + RecArm / Mute / Solo ---
    set btn_s      * Scale 20
    set btn_gap    * Scale 3
    set slim_ry    * 0.5 - h btn_s
    set norm_ry    * Scale 6
    set r1_y       ?is_slim{0} slim_ry norm_ry

    set cw_70      * Scale 70
    set cw_92      * Scale 92
    set cw_125     * Scale 125
    set cw_145     * Scale 145

    set s_x        - + main_x ctrl_w btn_s
    set m_x        - - s_x btn_s btn_gap
    set rec_x      - - m_x btn_s btn_gap
    set show_rec   ?is_slim{0} 0 ctrl_w{0}<cw_125{0} 0 1
    set show_svol  !is_slim{0} 0 ctrl_w{0}<cw_145{0} 0 1
    set svol_x     - - m_x btn_s btn_gap

    set tcp.solo   ?is_super{0} [0] ctrl_w{0}<cw_70{0} [0] [s_x r1_y btn_s btn_s]
    set tcp.mute   ?is_super{0} [0] ctrl_w{0}<cw_92{0} [0] [m_x r1_y btn_s btn_s]
    set tcp.recarm ?is_super{0} [0] !show_rec{0} [0] [rec_x r1_y btn_s btn_s]

    set right_btns ?show_svol{0} svol_x ?show_rec{0} rec_x m_x
    set lbl_w      - - right_btns main_x * Scale 5
    set lbl_w      ctrl_w{0}<cw_70{0} ctrl_w lbl_w
    set tcp.label  ?is_super{0} [0] [main_x r1_y lbl_w btn_s]
    set tcp.label.font font_bold
    set tcp.label.margin * Scale [5 0 5 0 0]

    set tcp.label.color ?nm_dark{0} [24 26 31] [255 255 255]

    ; --- Row 2 (Default Height >= 46px): Volume Fader + Readout + Pan + I/O + FX pill ---
    set r2_y       * Scale 31
    set fx_btn_w   * Scale 26
    set byp_w      * Scale 16
    set io_w       * Scale 28
    set pan_w      * Scale 20
    set cw_185     * Scale 185
    set cw_150     * Scale 150
    set cw_120     * Scale 120
    set cw_165     * Scale 165
    set vw_min     * Scale 22
    set vw_knob    * Scale 44

    set show_r2    ?is_super{0} 0 ?is_slim{0} 0 1
    set show_fxbtn !show_r2{0} 0 ctrl_w{0}<cw_185{0} 0 1
    set show_iobtn !show_r2{0} 0 ctrl_w{0}<cw_150{0} 0 1
    set show_pan   !show_r2{0} 0 ctrl_w{0}<cw_120{0} 0 1

    set cur_rx     + main_x ctrl_w
    set cur_rx     ?show_fxbtn{0} - cur_rx byp_w cur_rx
    set tcp.fxbyp  !show_fxbtn{0} [0] [cur_rx r2_y byp_w btn_s]
    set cur_rx     ?show_fxbtn{0} - - cur_rx fx_btn_w * Scale 1 cur_rx
    set tcp.fx     !show_fxbtn{0} [0] [cur_rx r2_y fx_btn_w btn_s]

    set cur_rx     ?show_iobtn{0} - - cur_rx io_w ?show_fxbtn{0} btn_gap 0 cur_rx
    set tcp.io     !show_iobtn{0} [0] [cur_rx r2_y io_w btn_s]

    set cur_rx     ?show_pan{0} - - cur_rx pan_w btn_gap cur_rx
    set tcp.pan    !show_pan{0} [0] [cur_rx r2_y pan_w btn_s]
    set tcp.pan.fadermode [1]

    set vol_lbl_w  ctrl_w{0}>=cw_165{0} * Scale 54 0
    set cur_rx     vol_lbl_w{0}>0 - - cur_rx vol_lbl_w * Scale 2 cur_rx
    set tcp.volume.label !show_r2{0} [0] vol_lbl_w{0}<=0 [0] [cur_rx r2_y vol_lbl_w btn_s]
    set tcp.volume.label.font font_val
    set tcp.volume.label.color [218 225 236]
    set tcp.volume.label.margin [0 0 0 0 0.5]

    set vol_w      - - cur_rx main_x * Scale 4
    set vol_y      + r2_y * Scale 1
    set vol_h      * Scale 18
    set tcp.volume ?show_svol{0} [svol_x r1_y btn_s btn_s] \
                   !show_r2{0} [0] vol_w{0}<vw_min{0} [0] [main_x vol_y vol_w vol_h]
    set tcp.volume.fadermode ?show_svol{0} [1] vol_w{0}<vw_knob{0} [1] [0]

    ; --- Row 3 (Expanded Height >= 78px): Input + Monitor + Automation + Phase + RecMode ---
    set r3_y       * Scale 55
    set show_r3    ?is_super{0} 0 !is_tall{0} 0 1
    set ph_w       * Scale 18
    set env_w      * Scale 28
    set rm_w       * Scale 24
    set mon_w      * Scale 18
    set cw_190     * Scale 190
    set cw_160     * Scale 160
    set cw_220     * Scale 220
    set inp_min    * Scale 40

    set r3_rx      + main_x ctrl_w
    set show_ph    !show_r3{0} 0 ctrl_w{0}<cw_190{0} 0 1
    set r3_rx      ?show_ph{0} - r3_rx ph_w r3_rx
    set tcp.phase  !show_ph{0} [0] [r3_rx r3_y ph_w btn_s]

    set show_env   !show_r3{0} 0 ctrl_w{0}<cw_160{0} 0 1
    set r3_rx      ?show_env{0} - - r3_rx env_w btn_gap r3_rx
    set tcp.env    !show_env{0} [0] [r3_rx r3_y env_w btn_s]

    set show_rm    !show_r3{0} 0 ctrl_w{0}<cw_220{0} 0 1
    set r3_rx      ?show_rm{0} - - r3_rx rm_w btn_gap r3_rx
    set tcp.recmode !show_rm{0} [0] [r3_rx r3_y rm_w btn_s]

    set r3_rx      ?show_r3{0} - - r3_rx mon_w btn_gap r3_rx
    set tcp.recmon !show_r3{0} [0] [r3_rx r3_y mon_w btn_s]

    set inp_w      - - r3_rx main_x btn_gap
    set tcp.recinput !show_r3{0} [0] inp_w{0}<inp_min{0} [0] [main_x r3_y inp_w btn_s]
    set tcp.recinput.font font_sm
    set tcp.recinput.color [185 194 210]
    set tcp.recinput.margin * Scale [6 0 6 0 0]

    ; Optional embedded FX UI when track height is dragged extra tall
    set emb_y      ?show_r3{0} * Scale 80 * Scale 56
    set emb_h      - - h emb_y * Scale 6
    set emb_w      - - mx main_x * Scale 6
    set emb_min    * Scale 36
    set show_emb   !tcp_fxembed 0 emb_h{0}<emb_min{0} 0 1
    set tcp.fxembed !show_emb{0} [0] [main_x emb_y emb_w emb_h]
    set tcp.fxembedheader.color [190 198 214]

    ; --- Background Custom Surfaces (declared at bottom so they sit BEHIND all controls!) ---
    ; Clean left hierarchy: NO redundant stacked bars — just a clean indent gutter with one subtle centered
    ; guide line, plus a crisp 3px left selection edge on the active track.
    set div_y      - h 1
    set pnl_w      - w indent_px
    set s2         * Scale 2
    set s3         * Scale 3

    custom tcp.custom.cardFrame '' 0 '' 'custom_tcp_card_frame'
    set tcp.custom.cardFrame ?is_super{0} [0] [indent_px 0 pnl_w h]

    custom tcp.custom.bottomDiv
    set tcp.custom.bottomDiv [indent_px div_y pnl_w 1]
    set tcp.custom.bottomDiv.color [0 0 0 0 29 30 31 255]

    custom tcp.custom.selStrip
    set show_sel   !umbra_tcp_sel_bar 0 !track_selected 0 1
    set tcp.custom.selStrip !show_sel{0} [0] [indent_px 0 s3 h]
    set tcp.custom.selStrip.color [0 0 0 0 255 255 255 240]

    custom tcp.custom.folderGuide
    set min_ind    * Scale 8
    set show_guide !umbra_folder_lines 0 raw_depth{0}<=0 0 indent_px{0}<min_ind{0} 0 1
    set half_step  * 0.5 * Scale umbra_folder_indent
    set guide_x    - indent_px half_step
    set tcp.custom.folderGuide !show_guide{0} [0] [guide_x 0 1 h]
    set tcp.custom.folderGuide.color [0 0 0 0 255 255 255 48]

    custom tcp.custom.indentWell
    set tcp.custom.indentWell [0 0 indent_px h]
    set tcp.custom.indentWell.color [0 0 0 0 29 30 31 255]

    custom tcp.custom.panelBg
    set tcp.custom.panelBg [indent_px 0 pnl_w h]
    set tcp.custom.panelBg.color [0 0 0 0 bg_r bg_g bg_b 255]
endmacro

drawUmbraTcp 1.0

Layout "A - Standard"
    drawUmbraTcp 1.0
    Layout "150%_A - Standard" "150"
        drawUmbraTcp 1.5
    EndLayout
    Layout "200%_A - Standard" "200"
        drawUmbraTcp 2.0
    EndLayout
EndLayout

; ===================================================================
; MASTER TRACK CONTROL PANEL (Master TCP)
; ===================================================================
macro drawUmbraMasterTcp Scale
    clear master.tcp.*
    set master.tcp.size * Scale [320 56 180]
    set font_bold Scale==1 [3] Scale==1.5 [8]  [13]
    set font_val  Scale==1 [4] Scale==1.5 [9]  [14]

    set s4  * Scale 4
    set s6  * Scale 6
    set s16 * Scale 16
    set s18 * Scale 18
    set s22 * Scale 22
    set s26 * Scale 26
    set s28 * Scale 28
    set s48 * Scale 48
    set s110 * Scale 110
    set mw  * Scale 18
    set mx  - - w mw s4
    set mh  - h * Scale 8
    set master.tcp.meter [mx s4 mw mh]
    set master.tcp.meter.vu.div [1]
    set master.tcp.meter.readout.color [235 240 248 240 0 0 0 0]

    set lx * Scale 12
    set btn_s * Scale 20
    set master.tcp.label [lx s6 s110 btn_s]
    set master.tcp.label.font font_bold
    set master.tcp.label.color [248 250 252]
    set master.tcp.label.margin * Scale [4 0 4 0 0]

    set r_edge - mx * Scale 8
    set xbyp - r_edge s16
    set xfx  - r_edge * Scale 43
    set xio  - r_edge * Scale 74
    set xenv - r_edge * Scale 105
    set xmon - r_edge * Scale 130
    set master.tcp.fxbyp [xbyp s6 s16 btn_s]
    set master.tcp.fx    [xfx  s6 s26 btn_s]
    set master.tcp.io    [xio  s6 s28 btn_s]
    set master.tcp.env   [xenv s6 s28 btn_s]
    set master.tcp.mono  [xmon s6 s22 btn_s]

    set r2_y * Scale 30
    set xvl  - r_edge s48
    set master.tcp.volume.label [xvl r2_y s48 btn_s]
    set master.tcp.volume.label.font font_val
    set master.tcp.volume.label.color [180 190 206]
    set master.tcp.volume.label.margin [0 0 0 0 0.5]

    set mvol_w - - r_edge * Scale 54 lx
    set mvol_y + r2_y * Scale 1
    set mh_min * Scale 44
    set master.tcp.volume h<mh_min{0} [0] [lx mvol_y mvol_w s18]
    set master.tcp.volume.fadermode [0]

    custom master.tcp.custom.accent
    set master.tcp.custom.accent [0 0 s4 h]
    set master.tcp.custom.accent.color [0 0 0 0 umbra_acc_r umbra_acc_g umbra_acc_b 255]

    custom master.tcp.custom.bg
    set master.tcp.custom.bg [0 0 w h]
    set master.tcp.custom.bg.color [0 0 0 0 50 51 55 255]
endmacro

drawUmbraMasterTcp 1.0

; ===================================================================
; ENVELOPE CONTROL PANEL (Automation Lanes)
; ===================================================================
macro drawUmbraEnvcp Scale
    clear envcp.*
    set envcp.size * Scale [320 32 160]
    set font_reg Scale==1 [2] Scale==1.5 [7] [12]
    set font_val Scale==1 [4] Scale==1.5 [9] [14]

    set raw_depth ?trackpinned 0 folderdepth<0 0 folderdepth
    set indent_px + * Scale * raw_depth umbra_folder_indent * Scale 8

    set btn_s * Scale 20
    set s16   * Scale 16
    set s18   * Scale 18
    set s20   * Scale 20
    set cy    * 0.5 - h btn_s
    set lx    + indent_px * Scale 6

    set x_hide - w * Scale 26
    set x_byp  - w * Scale 45
    set x_arm  - w * Scale 68
    set envcp.hide   [x_hide cy s20 btn_s]
    set envcp.bypass [x_byp  cy s16 btn_s]
    set envcp.arm    [x_arm  cy s20 btn_s]

    set val_w * Scale 48
    set x_val - w * Scale 120
    set envcp.value [x_val cy val_w btn_s]
    set envcp.value.font font_val
    set envcp.value.color [214 222 236]
    set envcp.value.margin [0 0 0 0 0.5]

    set fad_w * Scale 56
    set ew_th * Scale 260
    set show_fad w>=ew_th{0} 1 0
    set x_fad - w * Scale 180
    set y_fad + cy * Scale 1
    set envcp.fader !show_fad{0} [0] [x_fad y_fad fad_w s18]
    set envcp.fader.fadermode [0]

    set lbl_r ?show_fad{0} - w * Scale 186 - w * Scale 124
    set lbl_w - lbl_r lx
    set envcp.label [lx cy lbl_w btn_s]
    set envcp.label.font font_reg
    set envcp.label.color [236 240 247]
    set envcp.label.margin * Scale [4 0 4 0 0]

    set div_y - h 1
    set pnl_w - w indent_px
    custom envcp.custom.div
    set envcp.custom.div [indent_px div_y pnl_w 1]
    set envcp.custom.div.color [0 0 0 0 23 24 26 230]

    custom envcp.custom.indentBg
    set envcp.custom.indentBg [0 0 indent_px h]
    set envcp.custom.indentBg.color [0 0 0 0 29 30 31 255]

    custom envcp.custom.bg
    set envcp.custom.bg [indent_px 0 pnl_w h]
    set envcp.custom.bg.color [0 0 0 0 43 44 47 255]
endmacro

drawUmbraEnvcp 1.0

; ===================================================================
; MIXER CONTROL PANEL (MCP) — Extended FX/Sends + Clean Dark Strip
; ===================================================================
macro drawUmbraMcp Scale
    clear mcp.*
    set strip_w * Scale 86
    set mcp_h0  * Scale 360
    set mcp_hm  * Scale 220
    set mcp.size [strip_w mcp_h0 0 mcp_hm]
    set font_sm   Scale==1 [1] Scale==1.5 [6]  [11]
    set font_bold Scale==1 [3] Scale==1.5 [8]  [13]
    set font_val  Scale==1 [4] Scale==1.5 [9]  [14]

    set s4  * Scale 4
    set s5  * Scale 5
    set s6  * Scale 6
    set s10 * Scale 10
    set s16 * Scale 16
    set s18 * Scale 18
    set s20 * Scale 20
    set s22 * Scale 22
    set s24 * Scale 24
    set s28 * Scale 28
    set s30 * Scale 30
    set s32 * Scale 32
    set s34 * Scale 34
    set s38 * Scale 38
    set s53 * Scale 53
    set s58 * Scale 58
    set s59 * Scale 59

    ; Track color, lifted a little toward white so it reads clearly on coal gray
    set soft_tr    + 48 * 0.76 trackcolor_r
    set soft_tg    + 49 * 0.76 trackcolor_g
    set soft_tb    + 51 * 0.76 trackcolor_b
    ; Strip color: the track color (lifted toward white) over coal gray, brighter when selected
    set base_r     ?track_selected 58 42
    set base_g     ?track_selected 59 43
    set base_b     ?track_selected 63 46
    set t_ratio    ?trackcolor_valid / umbra_mcp_tint 100 0
    set bg_r       + * base_r - 1 t_ratio * soft_tr t_ratio
    set bg_g       + * base_g - 1 t_ratio * soft_tg t_ratio
    set bg_b       + * base_b - 1 t_ratio * soft_tb t_ratio
    ; Name field: a rounded, lighter shade of the strip (mcp_main_namebg.png); text dark or white
    set nm_lum     + 46 * 0.82 + + * 0.299 bg_r * 0.587 bg_g * 0.114 bg_b
    set nm_dark    nm_lum{0}>150 1 0

    ; Extended Mixer (FX + Sends rack in upper half)
    set mcp.extmixer.mode [1]
    set ext_min * Scale 90
    set ext_max * Scale 220
    set ext_h * 0.36 h
    set ext_h ext_h{0}<ext_min{0} ext_min ext_h{0}>ext_max{0} ext_max ext_h
    set ext_w - strip_w * Scale 8
    set mcp.extmixer.position [s4 s4 ext_w ext_h]
    set mcp.fxlist.font + font_sm * Scale [0 18 60 120]
    set mcp.fxlist.margin * Scale [4 0 4 0 0 0 14 2]
    set mcp.sendlist.font + font_sm * Scale [0 18 60 120]
    set mcp.sendlist.margin * Scale [5 0 4 0 0 15 0 2]
    set mcp.fxparm.font + font_sm * Scale [0 18 60 120]
    set mcp.fxparm.margin * Scale [4 0 4 0 0 0 0 2]

    set y1 + ext_h * Scale 8
    set btn_h * Scale 20
    set mcp.fx    [s5  y1 s28 btn_h]
    set mcp.fxbyp [s34 y1 s16 btn_h]
    set mcp.io    [s53 y1 s28 btn_h]

    set y2 + y1 * Scale 23
    set mcp.env   [s5  y2 s30 btn_h]
    set mcp.phase [s38 y2 s18 btn_h]
    set mcp.mono  [s59 y2 s22 btn_h]

    set y3 + y2 * Scale 24
    set pan_w - strip_w * Scale 12
    set mcp.pan [s6 y3 pan_w s16]
    set mcp.pan.fadermode [0]

    set foot_h * Scale 42
    set foot_y - h foot_h
    set lbl_w  - strip_w * Scale 8
    set mcp.label [s4 foot_y lbl_w s20]
    set mcp.label.font font_bold
    set mcp.label.color ?nm_dark{0} [24 26 31] [255 255 255]
    set mcp.label.margin [2 0 2 0 0.5]

    set idx_y + foot_y s20
    set idx_w - strip_w * Scale 44
    set mcp.trackidx [s22 idx_y idx_w s16]
    set mcp.trackidx.font font_sm
    set mcp.trackidx.color [200 208 222]
    set mcp.trackidx.margin [0 0 0 0 0.5]
    set mcp.foldercomp folderstate!=1 [0] [s4 idx_y s16 s16]

    set ms_y - foot_y * Scale 24
    set mcp.recarm [s6  ms_y s22 btn_h]
    set mcp.mute   [s32 ms_y s22 btn_h]
    set mcp.solo   [s58 ms_y s22 btn_h]

    set db_y - ms_y * Scale 20
    set db_w - strip_w * Scale 12
    set mcp.volume.label [s6 db_y db_w s18]
    set mcp.volume.label.font font_val
    set mcp.volume.label.color [222 228 238]
    set mcp.volume.label.margin [0 0 0 0 0.5]

    set body_y + y3 * Scale 20
    set body_h - - db_y body_y * Scale 4
    set mw * Scale umbra_mcp_meter_w
    set mx - - strip_w mw * Scale 8
    set show_mscale umbra_mcp_meter_w>=28 1 0
    set mcp.meter [mx body_y mw body_h]
    set mcp.meter.vu.div [2]
    set mcp.meter.readout.color [235 240 248 230 0 0 0 0]
    set mcp.meter.scale.color.lit.top !show_mscale{0} [0 0 0 0 0 0 0 0] [255 255 255 200 0 0 0 0]
    set mcp.meter.scale.color.lit.bottom !show_mscale{0} [0 0 0 0 0 0 0 0] [180 190 205 160 0 0 0 0]
    set mcp.meter.scale.color.unlit.top !show_mscale{0} [0 0 0 0 0 0 0 0] [150 160 178 150 0 0 0 0]
    set mcp.meter.scale.color.unlit.bottom !show_mscale{0} [0 0 0 0 0 0 0 0] [125 135 152 130 0 0 0 0]

    set mcp.volume [s10 body_y s24 body_h]

    ; Background & dividers (at bottom so they sit behind all MCP widgets)

    set cb_y - h s5
    set div_x - strip_w 1
    custom mcp.custom.colorBar
    set mcp.custom.colorBar [0 cb_y strip_w s5]
    set mcp.custom.colorBar.color ?trackcolor_valid [0 0 0 0 soft_tr soft_tg soft_tb 255] [0 0 0 0 108 112 120 255]

    custom mcp.custom.rightDiv
    set mcp.custom.rightDiv [div_x 0 1 h]
    set mcp.custom.rightDiv.color [0 0 0 0 24 25 27 255]

    custom mcp.custom.bg
    set mcp.custom.bg [0 0 strip_w h]
    set mcp.custom.bg.color [0 0 0 0 bg_r bg_g bg_b 255]
endmacro

drawUmbraMcp 1.0

Layout "A - Standard"
    drawUmbraMcp 1.0
    Layout "150%_A - Standard" "150"
        drawUmbraMcp 1.5
    EndLayout
    Layout "200%_A - Standard" "200"
        drawUmbraMcp 2.0
    EndLayout
EndLayout

; ===================================================================
; MASTER MIXER STRIP (Master MCP)
; ===================================================================
macro drawUmbraMasterMcp Scale
    clear master.mcp.*
    set strip_w * Scale 106
    set mh0     * Scale 360
    set mhm     * Scale 220
    set master.mcp.size [strip_w mh0 0 mhm]
    set font_sm   Scale==1 [1] Scale==1.5 [6]  [11]
    set font_bold Scale==1 [3] Scale==1.5 [8]  [13]
    set font_val  Scale==1 [4] Scale==1.5 [9]  [14]

    set s4  * Scale 4
    set s5  * Scale 5
    set s6  * Scale 6
    set s10 * Scale 10
    set s16 * Scale 16
    set s18 * Scale 18
    set s20 * Scale 20
    set s22 * Scale 22
    set s24 * Scale 24
    set s26 * Scale 26
    set s28 * Scale 28
    set s35 * Scale 35
    set s44 * Scale 44
    set s54 * Scale 54
    set s80 * Scale 80

    set master.mcp.extmixer.mode [1]
    set ext_min * Scale 84
    set ext_max * Scale 200
    set ext_h * 0.34 h
    set ext_h ext_h{0}<ext_min{0} ext_min ext_h{0}>ext_max{0} ext_max ext_h
    set ext_w - strip_w * Scale 10
    set master.mcp.extmixer.position [s5 s4 ext_w ext_h]
    set master.mcp.fxlist.font + font_sm * Scale [0 18 68 130]
    set master.mcp.fxlist.margin * Scale [4 0 4 0 0 0 14 2]
    set master.mcp.sendlist.font + font_sm * Scale [0 18 68 130]

    set y1 + ext_h * Scale 8
    set btn_h * Scale 20
    set master.mcp.fx    [s6  y1 s28 btn_h]
    set master.mcp.fxbyp [s35 y1 s16 btn_h]
    set master.mcp.io    [s54 y1 s24 btn_h]
    set master.mcp.mono  [s80 y1 s20 btn_h]

    set foot_h * Scale 36
    set foot_y - h foot_h
    set lbl_w  - strip_w * Scale 12
    set master.mcp.label [s6 foot_y lbl_w s22]
    set master.mcp.label.font font_bold
    set master.mcp.label.color [248 250 252]
    set master.mcp.label.margin [0 0 0 0 0.5]

    set db_y - foot_y * Scale 22
    set master.mcp.volume.label [s6 db_y lbl_w s18]
    set master.mcp.volume.label.font font_val
    set master.mcp.volume.label.color [196 206 222]
    set master.mcp.volume.label.margin [0 0 0 0 0.5]

    set body_y + y1 * Scale 26
    set body_h - - db_y body_y * Scale 4
    set mtr_w  - strip_w * Scale 52
    set master.mcp.volume [s10 body_y s26 body_h]
    set master.mcp.meter  [s44 body_y mtr_w body_h]
    set master.mcp.meter.vu.div [1]
    set master.mcp.meter.readout.color [235 240 248 240 0 0 0 0]

    set cb_y - h s5
    set div_x - strip_w 1
    custom master.mcp.custom.bar
    set master.mcp.custom.bar [0 cb_y strip_w s5]
    set master.mcp.custom.bar.color [0 0 0 0 umbra_acc_r umbra_acc_g umbra_acc_b 255]

    custom master.mcp.custom.div
    set master.mcp.custom.div [div_x 0 1 h]
    set master.mcp.custom.div.color [0 0 0 0 24 25 27 255]

    custom master.mcp.custom.bg
    set master.mcp.custom.bg [0 0 strip_w h]
    set master.mcp.custom.bg.color [0 0 0 0 48 49 53 255]
endmacro

drawUmbraMasterMcp 1.0

; ===================================================================
; TRANSPORT BAR — Centered Responsive Controls + Umbra Settings Cog
; ===================================================================
macro drawUmbraTransport Scale
    clear trans.*
    set th * Scale 38
    set trans.size [1200 th]
    set trans.size.minmax [360 th 10000 th]
    set trans.size.dockedheight th

    set font_reg   Scale==1 [2] Scale==1.5 [7]  [12]
    set font_bold  Scale==1 [3] Scale==1.5 [8]  [13]
    set font_clock Scale==1 [5] Scale==1.5 [10] [15]

    set bh * Scale 26
    set by * 0.5 - h bh
    set bw * Scale 28
    set pw * Scale 32
    set gap * Scale 4
    set min_bx * Scale 10
    set s32 * Scale 32
    set s48 * Scale 48
    set s56 * Scale 56

    set grp_w * Scale 212
    set center_x - * 0.5 w * 0.5 grp_w
    set bx !umbra_trans_center min_bx center_x{0}<min_bx{0} min_bx center_x

    set trans.rew    [bx by bw bh]
    set bx           + + bx bw gap
    set trans.fwd    [bx by bw bh]
    set bx           + + bx bw gap
    set trans.stop   [bx by bw bh]
    set bx           + + bx bw gap
    set trans.play   [bx by pw bh]
    set bx           + + bx pw gap
    set trans.pause  [bx by bw bh]
    set bx           + + bx bw gap
    set trans.rec    [bx by bw bh]
    set bx           + + bx bw gap
    set trans.repeat [bx by bw bh]
    set btns_end     + + bx bw * Scale 10

    ; Position / Clock readout
    set st_w * Scale 200
    set st_x btns_end
    set rem_after_btns - w st_x
    set st_need * Scale 215
    set show_st rem_after_btns{0}>st_need{0} 1 0
    set trans.status !show_st{0} [0] [st_x by st_w bh]
    set trans.status.font font_clock
    set trans.status.color [236 240 248]
    set trans.status.margin * Scale [8 0 8 0 0.5]

    ; Right-side cluster: BPM + Tap + Time Signature + Umbra Settings Gear (Action 42234)
    custom trans.custom.settings '' 42234 'Umbra Theme Settings' 'transport_settings'
    set gear_x - - w bw * Scale 8
    set trans.custom.settings [gear_x by bw bh]
    front trans.custom.settings

    set sig_x - - gear_x s48 * Scale 6
    set st_end + st_x st_w
    set bpm_gap - sig_x st_end
    set bpm_need * Scale 130
    set show_bpm bpm_gap{0}>bpm_need{0} 1 0
    set trans.curtimesig !show_bpm{0} [0] [sig_x by s48 bh]
    set trans.curtimesig.font font_bold
    set trans.curtimesig.color [226 232 242]

    set tap_x - - sig_x s32 * Scale 4
    set trans.bpm.tap !show_bpm{0} [0] [tap_x by s32 bh]
    set trans.bpm.tap.font font_reg
    set trans.bpm.tap.color [210 218 230]
    set trans.bpm.tap.margin [0 0 0 0 0.5]

    set bpm_x - - tap_x s56 * Scale 3
    set trans.bpm.edit !show_bpm{0} [0] [bpm_x by s56 bh]
    set trans.bpm.edit.font font_bold
    set trans.bpm.edit.color [236 240 248]
    set trans.bpm.edit.margin [0 0 0 0 0.5]

    ; Left selection info when centered and wide
    set sel_avail - - !umbra_trans_center 0 center_x * Scale 20
    set sel_min * Scale 140
    set sel_max * Scale 260
    set sel_w sel_avail{0}>sel_max{0} sel_max sel_avail
    set trans.sel sel_avail{0}<sel_min{0} [0] [min_bx by sel_w bh]
    set trans.sel.font font_reg
    set trans.sel.color [196 204 218]

    custom trans.custom.topBorder
    set trans.custom.topBorder [0 0 w 1]
    set trans.custom.topBorder.color [0 0 0 0 58 60 65 255]

    custom trans.custom.bg
    set trans.custom.bg [0 0 w h]
    set trans.custom.bg.color [0 0 0 0 32 33 34 255]
endmacro

drawUmbraTransport 1.0

Layout "A - Standard"
    drawUmbraTransport 1.0
    Layout "150%_A - Standard" "150"
        drawUmbraTransport 1.5
    EndLayout
    Layout "200%_A - Standard" "200"
        drawUmbraTransport 2.0
    EndLayout
EndLayout
""".replace("@ACC_R@", str(acc_r)).replace("@ACC_G@", str(acc_g)).replace("@ACC_B@", str(acc_b))


def main():
    accents = {name: accent_palette(hexv) for name, _, hexv in ACCENTS}
    default = accents[DEFAULT_ACCENT]

    # Fresh output (stale artifacts from the old single-file build are removed too)
    if THEMES_OUT.exists():
        shutil.rmtree(THEMES_OUT)
    (DIST_DIR / "Umbra.ReaperThemeZip").unlink(missing_ok=True)
    IMG_DIR.mkdir(parents=True)

    (THEMES_OUT / "Umbra.ReaperTheme").write_text(build_reapertheme_text(default), encoding="utf-8")
    (IMG_DIR / "rtconfig.txt").write_text(build_rtconfig_text(default), encoding="utf-8")
    for sub, sc in SCALES:
        generate_scaled_assets(IMG_DIR / sub if sub else IMG_DIR, sc, default)
    make_midi_colormap(default).save(IMG_DIR / "midi_note_colormap.png")
    make_scrollbar(default).save(IMG_DIR / "scrollbar.png")
    (DIST_DIR / "libSwell-user.colortheme").write_text(build_swell_text(default), encoding="utf-8")

    # One set of accent-colored images and colors per accent choice
    index = []
    for name, label, _ in ACCENTS:
        acc = accents[name]
        d = ACCENT_DIR / name
        for sub, sc in SCALES:
            generate_scaled_assets(d / sub if sub else d, sc, acc, accent_only=True)
        make_midi_colormap(acc).save(d / "midi_note_colormap.png")
        make_scrollbar(acc).save(d / "scrollbar.png")
        (d / "theme_colors.txt").write_text("".join(f"{k}={v}\n" for k, v in accent_theme_colors(acc).items()), encoding="utf-8")
        (d / "swell.txt").write_text("".join(f"{k} {v}\n" for k, v in swell_accent(acc).items()), encoding="utf-8")
        r, g, b = tone(acc["a"])
        index.append(f"{name}|{label}|{r} {g} {b}")
    (ACCENT_DIR / "accents.txt").write_text("\n".join(index) + "\n", encoding="utf-8")

    n_files = sum(1 for p in THEMES_OUT.rglob("*") if p.is_file())
    size = sum(p.stat().st_size for p in THEMES_OUT.rglob("*") if p.is_file())
    print(f"Built {THEMES_OUT} ({n_files} files, {size / 1e6:.1f} MB), default accent: {DEFAULT_ACCENT}")


if __name__ == "__main__":
    main()
