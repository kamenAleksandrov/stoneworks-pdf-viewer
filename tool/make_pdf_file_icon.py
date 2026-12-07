"""Builds windows/runner/resources/pdf_file_icon.ico: the icon Explorer shows
for .pdf files while this app is their default (a plain PDF document, not the
app's own icon). Run: python tool/make_pdf_file_icon.py
"""

from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "windows" / "runner" / "resources" / "pdf_file_icon.ico"
S = 1024  # drawn large, then downsampled per size


def font(size):
    for name in ("segoeuib.ttf", "arialbd.ttf"):
        try:
            return ImageFont.truetype(f"C:/Windows/Fonts/{name}", size)
        except OSError:
            pass
    return ImageFont.load_default()


def draw(show_text=True):
    im = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    left, right, top, bottom = 170, 854, 40, 984
    fold = 230
    page = [(left, top), (right - fold, top), (right, top + fold), (right, bottom), (left, bottom)]
    # soft shadow, then the page with a thin grey edge
    d.polygon([(x + 14, y + 18) for x, y in page], fill=(0, 0, 0, 60))
    d.polygon(page, fill=(250, 250, 250, 255), outline=(150, 150, 150, 255), width=14)
    # folded corner
    d.polygon([(right - fold, top), (right - fold, top + fold), (right, top + fold)],
              fill=(210, 210, 210, 255), outline=(150, 150, 150, 255), width=14)
    # text lines
    for i in range(4):
        y = 330 + i * 80
        d.rounded_rectangle([left + 90, y, right - 90 - (120 if i == 3 else 0), y + 30], 15, fill=(200, 200, 200, 255))
    # red PDF label
    band = [90, 640, 780, 900]
    d.rounded_rectangle(band, 60, fill=(208, 36, 36, 255))
    if show_text:
        f = font(230)
        cx, cy = (band[0] + band[2]) / 2, (band[1] + band[3]) / 2
        d.text((cx, cy), "PDF", font=f, fill="white", anchor="mm")
    return im


def main():
    big = draw()
    small = draw(show_text=False)  # text is unreadable at 16 px: keep just the band
    sizes = [256, 128, 64, 48, 32, 24, 16]
    frames = [(small if s < 24 else big).resize((s, s), Image.LANCZOS) for s in sizes]
    frames[0].save(OUT, format="ICO", sizes=[(s, s) for s in sizes], append_images=frames[1:])
    big.resize((256, 256), Image.LANCZOS).save(ROOT / "tool" / "pdf_file_icon_preview.png")
    print("wrote", OUT)


if __name__ == "__main__":
    main()
