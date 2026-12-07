"""Writes agterm.ico, agterm.res and agterm.png from a 1024 px render of the macOS icon (make-icon.sh), or from agterm.png.

The tile is recoloured per AppIconColor; the .res holds one icon group per color, in its case order from group 1, which
Explorer shows for the exe and agterm-win loads for Settings ▸ Interface ▸ App icon. The .ico and .png are the first.
"""
import colorsys
import io
import struct
import sys

from PIL import Image

SIZES = (16, 20, 24, 32, 40, 48, 64, 256)
RT_ICON, RT_GROUP_ICON = 3, 14
# (hue in degrees, saturation factor, lightness factor) for the tile, None for the macOS blue as rendered
COLORS = (("indigo", (248, 0.70, 0.82)), ("emerald", (162, 0.85, 0.70)), ("blue", None),
          # Linux distributions' brand tiles (#458): Ubuntu, Red Hat, Debian, Fedora, Alpine, Linux Mint
          ("terracotta", (16, 0.83, 1.07)), ("red", (0, 1.0, 0.96)), ("crimson", (339, 0.92, 0.91)),
          ("navy", (220, 0.47, 0.63)), ("ocean", (200, 0.82, 0.56)), ("lime", (90, 0.61, 1.09)))


def master(source):
    im = Image.open(source).convert("RGBA")
    # macOS draws the squircle inside a margin for its shadow; a Windows icon fills its canvas
    left, top, right, bottom = im.getchannel("A").point(lambda a: 255 if a > 128 else 0).getbbox()
    pad = (right - left) // 50
    return im.crop((left - pad, top - pad, right + pad, bottom + pad)).resize((1024, 1024), Image.LANCZOS)


def recolor(icon, tone):
    """The tile in `tone`'s hue; the white glyph and the edge's grey stay, being nearly unsaturated."""
    if tone is None:
        return icon
    hue, saturation, lightness = tone[0] / 360, tone[1], tone[2]
    data = bytearray(icon.tobytes())
    for i in range(0, len(data), 4):
        h, l, s = colorsys.rgb_to_hls(data[i] / 255, data[i + 1] / 255, data[i + 2] / 255)
        if s >= 0.25:
            data[i:i + 3] = bytes(round(c * 255) for c in colorsys.hls_to_rgb(hue, min(1, l * lightness), min(1, s * saturation)))
    return Image.frombytes("RGBA", icon.size, bytes(data))


def dib(image):
    """A 32-bit icon bitmap: BITMAPINFOHEADER with doubled height, bottom-up BGRA, then an all-zero AND mask."""
    w, h = image.size
    header = struct.pack("<IiiHHIIiiII", 40, w, h * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    rows = [image.crop((0, y, w, y + 1)).tobytes("raw", "BGRA") for y in range(h - 1, -1, -1)]
    return header + b"".join(rows) + b"\0" * (((w + 31) // 32) * 4 * h)


def image_data(icon, size):
    image = icon.resize((size, size), Image.LANCZOS)
    if size < 256:
        return dib(image)
    buffer = io.BytesIO()
    image.save(buffer, "PNG")
    return buffer.getvalue()


def entry(size, data):
    side = 0 if size >= 256 else size
    return struct.pack("<BBBBHHI", side, side, 0, 0, 1, 32, len(data))


def ico(images):
    offset = 6 + 16 * len(images)
    directory, blobs = b"", b""
    for size, data in images:
        directory += entry(size, data) + struct.pack("<I", offset + len(blobs))
        blobs += data
    return struct.pack("<HHH", 0, 1, len(images)) + directory + blobs


def resource(kind, name, data, flags):
    header = struct.pack("<IIHHHHIHHII", len(data), 32, 0xFFFF, kind, 0xFFFF, name, 0, flags, 0x0409, 0, 0)
    return header + data + b"\0" * (-len(data) % 4)


def res(groups):
    out = resource(0, 0, b"", 0)
    index = 0
    for name, images in enumerate(groups, 1):
        group = struct.pack("<HHH", 0, 1, len(images))
        for size, data in images:
            index += 1
            out += resource(RT_ICON, index, data, 0x1010)
            group += entry(size, data) + struct.pack("<H", index)
        # group 1 is what Explorer, the taskbar and shortcuts show, and what LoadIcon(instance, 1) loads
        out += resource(RT_GROUP_ICON, name, group, 0x1030)
    return out


def main(source, out):
    base = master(source)
    icons = [recolor(base, tone) for _, tone in COLORS]
    icons[0].resize((512, 512), Image.LANCZOS).save(f"{out}/agterm.png")
    groups = [[(size, image_data(icon, size)) for size in SIZES] for icon in icons]
    with open(f"{out}/agterm.ico", "wb") as f:
        f.write(ico(groups[0]))
    with open(f"{out}/agterm.res", "wb") as f:
        f.write(res(groups))


main(*sys.argv[1:])
