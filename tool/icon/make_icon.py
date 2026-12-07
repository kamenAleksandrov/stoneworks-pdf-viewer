"""Stoneworks PDF Viewer icon: an open book carved from stone, gold ribbon bookmark,
on the app's navy reading background. Drawn at 2048 px and downsampled."""
import random
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 2048
NAVY_TOP, NAVY_BOT = (36, 48, 66), (20, 27, 38)
STONE_L, STONE_D = (176, 172, 162), (122, 119, 113)
EDGE = (78, 76, 74)
GOLD, GOLD_D = (214, 172, 86), (150, 112, 46)
CREAM = (230, 220, 200)


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(3))


def make(full_bleed=False):
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    # Background: rounded square with vertical gradient.
    grad = Image.new("RGB", (S, S))
    gd = ImageDraw.Draw(grad)
    for y in range(S):
        gd.line([(0, y), (S, y)], fill=lerp(NAVY_TOP, NAVY_BOT, y / S))
    mask = Image.new("L", (S, S), 0)
    if full_bleed:
        mask.paste(255, (0, 0, S, S))
    else:
        ImageDraw.Draw(mask).rounded_rectangle([40, 40, S - 40, S - 40], radius=420, fill=255)
    img.paste(grad, (0, 0), mask)

    d = ImageDraw.Draw(img)
    cx = S // 2
    top_out, top_in = 640, 720  # page tops: outer corners higher than the spine
    bot_out, bot_in = 1460, 1540
    xo = 360  # outer x of left page
    depth = 110  # slab thickness

    left = [(xo, top_out), (cx - 18, top_in), (cx - 18, bot_in), (xo, bot_out)]
    right = [(S - x, y) for x, y in left]

    # Slab thickness (the stone block under each page).
    for page in (left, right):
        under = [page[3], page[2], (page[2][0], page[2][1] + depth), (page[3][0], page[3][1] + depth)]
        d.polygon(under, fill=EDGE)
        side = [page[0], page[3], (page[3][0], page[3][1] + depth), (page[0][0], page[0][1] + depth)]
        d.polygon(side, fill=lerp(EDGE, (0, 0, 0), 0.25))
    # Spine block.
    d.rectangle([cx - 18, top_in + 40, cx + 18, bot_in + depth], fill=lerp(EDGE, (0, 0, 0), 0.35))

    # Page faces with a light-to-dark gradient and chisel texture.
    for page, flip in ((left, False), (right, True)):
        face = Image.new("RGB", (S, S))
        fd = ImageDraw.Draw(face)
        for x in range(S):
            t = x / S if not flip else 1 - x / S
            fd.line([(x, 0), (x, S)], fill=lerp(STONE_L, STONE_D, 0.15 + 0.7 * abs(t - 0.5) * 2 * 0.6))
        rnd = random.Random(7 if flip else 3)
        # Chisel facets: soft lighter/darker triangles.
        for _ in range(70):
            x = rnd.randint(xo if not flip else cx, cx if not flip else S - xo)
            y = rnd.randint(top_out, bot_in)
            r = rnd.randint(40, 120)
            shade = rnd.choice([18, -18, 10, -10])
            col = tuple(max(0, min(255, c + shade)) for c in STONE_L)
            fd.polygon([(x, y), (x + r, y + rnd.randint(-r, r) // 2), (x + rnd.randint(-r, r) // 2, y + r)],
                       fill=lerp(col, STONE_D, 0.35))
        face = face.filter(ImageFilter.GaussianBlur(6))
        pm = Image.new("L", (S, S), 0)
        ImageDraw.Draw(pm).polygon(page, fill=255)
        img.paste(face, (0, 0), pm)
        # Light top edge (bevel).
        d.line([page[0], page[1]], fill=(222, 218, 208), width=22)
        d.line([page[0], page[3]], fill=(200, 196, 186), width=14)

        # Engraved text lines: dark groove with a light lip below.
        x0, x1 = (xo + 90, cx - 110) if not flip else (cx + 110, S - xo - 90)
        for k in range(6):
            yy = 850 + k * 105
            if k == 5:
                x1e = x0 + (x1 - x0) * 0.55
            else:
                x1e = x1
            def y_at(x):
                # follow the page slant
                if not flip:
                    return yy + (x - xo) / (cx - xo) * (top_in - top_out) - 40
                return yy + (S - x - xo) / (cx - xo) * (top_in - top_out) - 40
            d.line([(x0, y_at(x0)), (x1e, y_at(x1e))], fill=(92, 89, 84), width=26)
            d.line([(x0, y_at(x0) + 16), (x1e, y_at(x1e) + 16)], fill=(196, 192, 182), width=8)

    # Gold ribbon bookmark from the spine, hanging below the book.
    rw = 92
    rx = cx + 120
    rib = [(rx - rw / 2, top_in + 30), (rx + rw / 2, top_in + 30), (rx + rw / 2, bot_in + 330),
           (rx, bot_in + 260), (rx - rw / 2, bot_in + 330)]
    d.polygon(rib, fill=GOLD)
    d.polygon([(rx + rw / 2 - 30, top_in + 30), (rx + rw / 2, top_in + 30), (rx + rw / 2, bot_in + 330),
               (rx + rw / 2 - 30, bot_in + 300)], fill=GOLD_D)

    if not full_bleed:
        img.putalpha(ImageChops.multiply(img.getchannel("A"), mask))
    return img


if __name__ == "__main__":
    out = sys.argv[1]
    make().save(f"{out}/icon_master.png")
    make(full_bleed=True).save(f"{out}/icon_square.png")
