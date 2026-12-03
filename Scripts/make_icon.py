from PIL import Image, ImageDraw, ImageFilter
import os

S = 1024
img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
margin = 96
box = (margin, margin, S - margin, S - margin)
radius = 196

# Rounded background with vertical gradient
grad = Image.new("RGB", (1, S - 2 * margin))
top = (33, 37, 44)
bottom = (11, 12, 15)
for y in range(grad.height):
    t = y / max(1, grad.height - 1)
    grad.putpixel((0, y), tuple(int(top[i] * (1 - t) + bottom[i] * t) for i in range(3)))
grad = grad.resize((S - 2 * margin, S - 2 * margin))

mask = Image.new("L", (S, S), 0)
ImageDraw.Draw(mask).rounded_rectangle(box, radius=radius, fill=255)
bg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
bg.paste(grad, (margin, margin))
img = Image.composite(bg, img, mask)
draw = ImageDraw.Draw(img)

# Inner hairline
draw.rounded_rectangle((margin + 3, margin + 3, S - margin - 3, S - margin - 3), radius=radius - 2,
                       outline=(255, 255, 255, 38), width=2)

# Four workbench panels
size = 286
gap = 26
x0 = (S - (size * 2 + gap)) // 2
y0 = (S - (size * 2 + gap)) // 2

def rounded_tile(x, y, w, h, color_top, color_bottom, r=46, glow=None):
    tile = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    m = Image.new("L", (S, S), 0)
    ImageDraw.Draw(m).rounded_rectangle((x, y, x + w - 1, y + h - 1), radius=r, fill=255)
    g = Image.new("RGB", (w, h))
    for yy in range(h):
        t = yy / max(1, h - 1)
        c = tuple(int(color_top[i] * (1 - t) + color_bottom[i] * t) for i in range(3))
        for xx in range(w):
            g.putpixel((xx, yy), c)
    tile.paste(g, (x, y))
    # top gloss
    gloss = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(gloss)
    gd.rounded_rectangle((x + 5, y + 5, x + w - 5, y + int(h * 0.48)), radius=r - 6,
                         fill=(255, 255, 255, 34))
    gloss = gloss.filter(ImageFilter.GaussianBlur(16))
    tile = Image.alpha_composite(tile, Image.composite(gloss, Image.new("RGBA", (S, S), (0, 0, 0, 0)), m))
    img.alpha_composite(Image.composite(tile, Image.new("RGBA", (S, S), (0, 0, 0, 0)), m))

# top-left amber, top-right coral
rounded_tile(x0, y0, size, size, (255, 198, 108), (221, 138, 58))
rounded_tile(x0 + size + gap, y0, size, size, (255, 158, 124), (207, 94, 72))
# bottom-left sky, bottom-right violet
rounded_tile(x0, y0 + size + gap, size, size, (144, 198, 247), (73, 125, 190))
rounded_tile(x0 + size + gap, y0 + size + gap, size, size, (196, 176, 255), (119, 94, 190))

d = ImageDraw.Draw(img)
# amber panel: four dark mini-cells (the quadrants)
inner_x = x0 + 52
inner_y = y0 + 52
cell = 74
space = 20
for row in range(2):
    for col in range(2):
        cx = inner_x + col * (cell + space)
        cy = inner_y + row * (cell + space)
        d.rounded_rectangle((cx, cy, cx + cell, cy + cell), radius=18, fill=(61, 40, 17, 70))
# muted glyph dots on other panels
for (px, py, color) in [
    (x0 + size + gap + 40, y0 + 40, (255, 158, 124, 150)),
    (x0 + 40, y0 + size + gap + 40, (144, 198, 247, 150)),
    (x0 + size + gap + 40, y0 + size + gap + 40, (196, 176, 255, 150)),
]:
    d.ellipse((px, py, px + 18, py + 18), fill=color)
    d.rounded_rectangle((px + 30, py + 5, px + 30 + 120, py + 13), radius=4, fill=(255, 255, 255, 32))

# clip to the rounded square so nothing leaks out
img = Image.composite(img, Image.new("RGBA", (S, S), (0, 0, 0, 0)), mask)
img.save("Resources/AppIcon-1024.png")

iconset = "Resources/AppIcon.iconset"
os.makedirs(iconset, exist_ok=True)
for size_pt, name in [(16, "16x16"), (32, "32x32"), (128, "128x128"), (256, "256x256"), (512, "512x512")]:
    img.resize((size_pt, size_pt), Image.LANCZOS).save(f"{iconset}/icon_{name}.png")
    img.resize((size_pt * 2, size_pt * 2), Image.LANCZOS).save(f"{iconset}/icon_{name}@2x.png")
print("icon rendered")
