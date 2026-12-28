#!/usr/bin/env python3
"""Makes the four window icons, icons.h and the Flow Launcher logo.

    python3 ui/app/icons/make_icons.py ART_FOLDER [--sheet SHEET.png]

ART_FOLDER holds the approved pictures: play-cristal.png, borde-rojo.png, play-incandescente.png and
original.png (Menta). From 48 pixels up an icon is that picture cut to its tile. Below, metal texture and
glow only blur, so each size is drawn from shapes that sit on its own pixels. Needs Pillow and numpy.
Nothing here runs when PlayCaddy is built: the .ico files and icons.h are kept in the repository.
"""
import argparse
import io
import pathlib
import struct

import numpy as np
from PIL import Image, ImageChops, ImageDraw

HERE = pathlib.Path(__file__).resolve().parent
DRAWN, CUT = (16, 20, 24, 32), (48, 64, 128, 256)
WORN = (16, 20, 24, 32, 48, 64, 128)

# In the order of BRAND_STYLES; the place, from 1, is the number of the icon in the program.
# The P fills the same share of all four: the last two are cut inside their tile, and get a new edge.
# name, picture, the cut, (tile top, tile foot, tile edge, recess, rim, play)
STYLES = [
    ("play-cristal", "play-cristal.png", (124, 125, 1125, 1122), ("#5a0a12", "#1c0205", "#8a2a30", "#170204", "#d8231c", "#ff3b30")),
    ("borde-rojo", "borde-rojo.png", (124, 125, 1125, 1122), ("#17161a", "#0c0b0e", "#4a484e", "#240405", "#ff3427", "#ffffff")),
    ("play-incandescente", "play-incandescente.png", (135, 135, 1122, 1122), ("#1d1311", "#0d0706", "#5e2e26", "#0c0403", None, "#ff6236")),
    ("menta", "original.png", (180, 183, 1078, 1081), ("#1b2227", "#0d1114", "#48535a", "#06231c", "#3fdcb4", "#ffffff")),
]

# Each drawn size on its own grid: the outside of the P, the inside, the triangle, the rim's width.
# Upright and level edges fall between pixels, so they stay sharp.
GRID = {
    16: ([(2, 4), (4, 2), (11, 2), (14.6, 7), (11, 12), (5, 12), (4, 13), (2, 15)],
         [(4, 4), (10.1, 4), (12.2, 7), (10.1, 10), (4, 10)], [(6, 4.4), (10.6, 7), (6, 9.6)], 0),
    20: ([(2, 5), (5, 2), (13.5, 2), (18, 8.5), (13.5, 15), (6, 15), (5, 16), (2, 19)],
         [(5, 5), (12.2, 5), (14.7, 8.5), (12.2, 12), (5, 12)], [(7, 5.3), (12.8, 8.5), (7, 11.7)], 0),
    24: ([(3, 6), (6, 3), (16, 3), (21.6, 10.5), (16, 18), (7, 18), (6, 19), (3, 22)],
         [(6, 6), (14.6, 6), (18, 10.5), (14.6, 15), (6, 15)], [(9, 7.2), (14.8, 10.5), (9, 13.8)], 1),
    32: ([(4, 8), (8, 4), (21.5, 4), (28.8, 14), (21.5, 24), (9.5, 24), (8, 25.5), (4, 29.5)],
         [(8, 8), (19.6, 8), (24.2, 14), (19.6, 20), (8, 20)], [(12, 9.6), (19.8, 14), (12, 18.4)], 1.25),
}
FINE = 16


def rgb(text):
    return tuple(int(text[i:i + 2], 16) for i in (1, 3, 5))


def ramp(size, top, foot):
    share = np.linspace(0, 1, size)[:, None, None]
    rows = np.array(rgb(top)) * (1 - share) + np.array(rgb(foot)) * share
    return Image.fromarray(np.repeat(rows, size, 1).round().astype("uint8"), "RGB")


def shape(size, points):
    mask = Image.new("L", (size * FINE,) * 2)
    ImageDraw.Draw(mask).polygon([(x * FINE, y * FINE) for x, y in points], fill=255)
    return mask


def drawn(size, colours):
    """One small size, from shapes only."""
    top, foot, edge, recess, rim, play = colours
    outside, inside, triangle, rim_width = GRID[size]
    big = size * FINE
    tile = Image.new("L", (big, big))
    ImageDraw.Draw(tile).rounded_rectangle((0, 0, big - 1, big - 1), radius=round(big * 0.225), fill=255)
    core = Image.new("L", (big, big))
    ImageDraw.Draw(core).rounded_rectangle((FINE, FINE, big - 1 - FINE, big - 1 - FINE), radius=round(big * 0.225) - FINE, fill=255)
    # A border one pixel wide weighs more the smaller the icon is.
    if size < 24:
        edge = "#" + "".join(f"{(a + b) // 2:02x}" for a, b in zip(rgb(edge), rgb(top)))
    out = Image.new("RGB", (big, big), rgb(edge))
    out.paste(ramp(big, top, foot), (0, 0), core)
    out.paste(ramp(big, "#fbfbfc", "#c3c6cc"), (0, 0), shape(size, outside))
    hole = shape(size, inside)
    out.paste(rgb(recess), (0, 0), hole)
    if rim and rim_width:
        line = Image.new("L", (big, big))
        loop = [(x * FINE, y * FINE) for x, y in inside + inside[:2]]
        ImageDraw.Draw(line).line(loop, fill=255, width=round(2 * rim_width * FINE), joint="curve")
        out.paste(rgb(rim), (0, 0), ImageChops.multiply(line, hole))
    elif rim and play == "#ffffff":
        # Too small for a rim: the whole recess takes its colour, deep enough for the triangle to stand out.
        out.paste(tuple(c * 6 // 10 for c in rgb(rim)), (0, 0), hole)
    out.paste(rgb(play), (0, 0), shape(size, triangle))
    return shrink(out, tile, size)


def shrink(picture, mask, size):
    """Scales with the colour weighed by its cover, so no dark fringe comes in from outside the tile."""
    cover = np.asarray(mask, dtype="float64")[..., None] / 255
    data = np.concatenate([np.asarray(picture, dtype="float64") * cover, cover * 255], axis=2)
    bands = [Image.fromarray(data[..., i].astype("float32"), "F").resize((size, size), Image.Resampling.LANCZOS if size >= 48 else Image.Resampling.BOX) for i in range(4)]
    data = np.stack([np.asarray(b, dtype="float64") for b in bands], axis=2)
    alpha = np.clip(data[..., 3:], 0, 255)
    colour = np.where(alpha > 0.5, data[..., :3] * 255 / np.maximum(alpha, 0.5), 0)
    return Image.fromarray(np.concatenate([np.clip(colour, 0, 255), alpha], axis=2).round().astype("uint8"), "RGBA")


def corner_of(light, box):
    """How far in from the left the lit edge of the tile starts, for each row of its top left quarter."""
    left, top, _, _ = box
    edge, last = [], light.shape[0] // 2
    for row in light[top:light.shape[0] // 2, :light.shape[0] // 2]:
        over = np.nonzero(row > 60)[0]
        if len(over):
            last = min(last, max(left, int(over[0])))
        edge.append(last - left)
    return edge


def tile_of(picture, box, corner):
    """The tile alone, and a mask with the same corner four times over."""
    grow = 4
    w, h = (box[2] - box[0]) * grow, (box[3] - box[1]) * grow
    quarter = [((x + 1) * grow, (y + 0.5) * grow) for y, x in enumerate(corner[:h // 2 // grow])]
    loop = quarter + [(x, h - y) for x, y in reversed(quarter)] + [(w - x, h - y) for x, y in quarter] + [(w - x, y) for x, y in reversed(quarter)]
    mask = Image.new("L", (w, h))
    ImageDraw.Draw(mask).polygon(loop, fill=255)
    return picture.crop(box), mask.resize((w // grow, h // grow), Image.Resampling.BOX)


def edged(tile, mask, colours):
    """A thin edge, brighter at the top, like the one that was cut away."""
    w, h = tile.size
    thin = max(3, round(w * 0.007))
    inner = Image.new("L", (w, h))
    inner.paste(mask.resize((w - 2 * thin, h - 2 * thin), Image.Resampling.LANCZOS), (thin, thin))
    line = ImageChops.subtract(mask, inner)
    out = tile.copy()
    out.paste(ramp(w, colours[2], colours[1]).resize((w, h)), (0, 0), line)
    return out


def bitmap(image):
    """The classic form of an icon picture: 32 bits, foot first, with a mask of one bit."""
    w, h = image.size
    pixels = np.asarray(image)[::-1]
    stride = (w + 31) // 32 * 4
    bits = np.zeros((h, stride * 8), "uint8")
    bits[:, :w] = pixels[..., 3] == 0
    head = struct.pack("<IiiHHIIiiII", 40, w, h * 2, 1, 32, 0, w * h * 4 + stride * h, 0, 0, 0, 0)
    return head + pixels[..., [2, 1, 0, 3]].tobytes() + np.packbits(bits, axis=1).tobytes()


def ico(images):
    parts = []
    for image in images:
        if image.size[0] >= 256:
            data = io.BytesIO()
            image.save(data, "PNG", optimize=True)
            parts.append(data.getvalue())
        else:
            parts.append(bitmap(image))
    out, at = struct.pack("<HHH", 0, 1, len(parts)), 6 + 16 * len(parts)
    for image, part in zip(images, parts):
        side = image.size[0] % 256
        out += struct.pack("<BBBBHHII", side, side, 0, 0, 1, 32, len(part), at)
        at += len(part)
    return out + b"".join(parts)


def words(files):
    """The pictures the window wears while PlayCaddy runs, as constants for feedback.c.

    Whole words, because Windows wants an icon picture aligned. 128 pixels is a large icon at 400 %."""
    out = ["// Written by make_icons.py; do not edit. 32-bit pictures, in the order of BRAND_STYLES."]
    for name, images in files:
        for size in WORN:
            data = bitmap(images[size])
            row = ",".join(f"0x{word:x}" for (word,) in struct.iter_unpack("<I", data))
            out.append(f"static const uint32_t {name.replace('-', '_')}_{size}[] = {{{row}}};")
    out.append("static const struct { int side; uint32_t bytes; const uint32_t *words; } brand_icons[%d][%d] = {" % (len(files), len(WORN)))
    for name, _ in files:
        cells = [f"{name.replace('-', '_')}_{size}" for size in WORN]
        out.append("    {" + ", ".join(f"{{{size}, sizeof {cell}, {cell}}}" for size, cell in zip(WORN, cells)) + "},")
    return "\n".join(out) + "\n};\n"


def vector():
    """The default style as an SVG, in the measures of the approved picture."""
    return '''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" role="img" aria-label="PlayCaddy">
  <defs>
    <linearGradient id="tile" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#5a0a12"/><stop offset="1" stop-color="#160204"/></linearGradient>
    <linearGradient id="metal" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fafafb"/><stop offset="1" stop-color="#b4b8bf"/></linearGradient>
    <linearGradient id="glass" x1="0" y1="0" x2="0.6" y2="1"><stop offset="0" stop-color="#ff5a4c"/><stop offset="1" stop-color="#a80d14"/></linearGradient>
  </defs>
  <rect x="4.5" y="4.5" width="247" height="247" rx="58" fill="url(#tile)" stroke="#8a2a30"/>
  <path d="M65 78V163L79 153H178L206 106 178 67H78Z" fill="#140203" stroke="#e02a20" stroke-width="12" stroke-linejoin="round"/>
  <path fill="url(#metal)" fill-rule="evenodd" d="M40 70 68 41H188L238 106 188 179H79L65 192 40 219ZM65 78V163L79 153H178L206 106 178 67H78Z"/>
  <path d="M105 82 161 110 105 138Z" fill="url(#glass)" stroke="#d8231c" stroke-width="3" stroke-linejoin="round"/>
  <path d="M109 90 123 97 109 113Z" fill="#fff" fill-opacity="0.5"/>
</svg>
'''


def sheet(icons, path):
    sizes = (16, 32, 48, 256)
    zoom = {16: 8, 32: 4, 48: 3, 256: 1}
    row = 280
    out = Image.new("RGB", (2 * 1330, row * len(icons)), "#ffffff")
    for half, ground in enumerate(("#f3f3f3", "#202020")):
        out.paste(ground, (half * 1330, 0, half * 1330 + 1330, out.size[1]))
        for y, images in enumerate(icons):
            x = half * 1330 + 16
            for size in sizes:
                image = images[size]
                out.paste(image, (x, y * row + 12), image)
                x += size + 14
                if zoom[size] > 1:
                    big = image.resize((size * zoom[size],) * 2, Image.Resampling.NEAREST)
                    out.paste(big, (x, y * row + 12), big)
                    x += big.size[0] + 22
    out.save(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("art", type=pathlib.Path)
    parser.add_argument("--sheet", type=pathlib.Path)
    asked = parser.parse_args()
    files, icons = [], []
    for name, picture, box, colours in STYLES:
        art = Image.open(asked.art / picture).convert("RGB")
        # The first shows the edge of its tile best, and all take its corner.
        if not files:
            corner = corner_of(np.asarray(art).max(axis=2), box)
            whole = box[3] - box[1]
        side = box[3] - box[1]
        own = corner if side == whole else [corner[min(y * whole // side, len(corner) - 1)] * side / whole for y in range(side // 2)]
        tile, mask = tile_of(art, box, own)
        if side != whole:
            tile = edged(tile, mask, colours)
        images = {size: drawn(size, colours) for size in DRAWN} | {size: shrink(tile, mask, size) for size in CUT}
        data = ico([images[size] for size in DRAWN + CUT])
        (HERE / f"{name}.ico").write_bytes(data)
        files.append((name, images))
        icons.append(images)
        print(name, len(data), "bytes")
    (HERE / "icons.h").write_text(words(files), encoding="ascii")
    (HERE.parents[2] / "flow-launcher-plugin/Images/playcaddy.svg").write_text(vector(), encoding="ascii")
    if asked.sheet:
        sheet(icons, asked.sheet)


if __name__ == "__main__":
    main()
