"""Draws the Kaizen Player app icon (graphite squircle, glowing magenta-to-ember play glyph) and builds the .icns."""
import math, os, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFilter, ImageChops

S = 1024
OUT = sys.argv[1]

def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))

def squircle_mask(size, inset, radius):
    m = Image.new("L", (size, size), 0)
    ImageDraw.Draw(m).rounded_rectangle([inset, inset, size - inset, size - inset], radius=radius, fill=255)
    return m

def gradient(size, c1, c2, angle_deg):
    g = Image.new("RGB", (size, size))
    px = g.load()
    a = math.radians(angle_deg); dx, dy = math.cos(a), math.sin(a)
    for y in range(size):
        for x in range(size):
            t = ((x / size - .5) * dx + (y / size - .5) * dy) + .5
            px[x, y] = lerp(c1, c2, min(1, max(0, t)))
    return g

inset, radius = 100, 185
mask = squircle_mask(S, inset, radius)

# body: near-black graphite with a soft top light
body = gradient(S, (38, 38, 44), (10, 10, 13), 90)
glow = Image.new("RGB", (S, S), (0, 0, 0))
gd = ImageDraw.Draw(glow)
gd.ellipse([120, 60, 700, 560], fill=(150, 40, 85))
gd.ellipse([430, 470, 980, 1000], fill=(150, 70, 25))
glow = glow.filter(ImageFilter.GaussianBlur(150))
body = ImageChops.add(body, glow.point(lambda v: int(v * 0.55)))

# play triangle with rounded corners
tri = Image.new("L", (S, S), 0)
cx, cy, r = 540, 512, 250
pts = [(cx + r * math.cos(math.radians(a)), cy + r * math.sin(math.radians(a))) for a in (0, 120, 240)]
ImageDraw.Draw(tri).polygon(pts, fill=255)
tri = tri.filter(ImageFilter.GaussianBlur(26)).point(lambda v: 255 if v > 128 else 0).filter(ImageFilter.GaussianBlur(1.2))
fill = gradient(S, (232, 70, 128), (255, 145, 64), 35)

# glow under the glyph
halo = Image.new("RGB", (S, S), (0, 0, 0))
halo.paste(fill, (0, 0), tri)
halo = halo.filter(ImageFilter.GaussianBlur(60))
body = ImageChops.add(body, halo.point(lambda v: int(v * 0.75)))
body.paste(fill, (0, 0), tri)

# glass highlight on the glyph's upper half
hl = Image.new("L", (S, S), 0)
ImageDraw.Draw(hl).ellipse([cx - 420, cy - 520, cx + 300, cy - 20], fill=70)
hl = ImageChops.multiply(hl.filter(ImageFilter.GaussianBlur(30)), tri)
body.paste((255, 255, 255), (0, 0), hl)

# rim: bright top edge, darker bottom
rim = Image.new("L", (S, S), 0)
ImageDraw.Draw(rim).rounded_rectangle([inset, inset, S - inset, S - inset], radius=radius, outline=255, width=3)
grad_rim = gradient(S, (255, 255, 255), (60, 60, 70), 90)
body.paste(grad_rim, (0, 0), rim.point(lambda v: int(v * 0.35)))

icon = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow.paste((0, 0, 0, 150), (0, 12), mask)
shadow = shadow.filter(ImageFilter.GaussianBlur(18))
icon = Image.alpha_composite(icon, shadow)
icon.paste(body, (0, 0), mask)

tmp = tempfile.mkdtemp()
iconset = os.path.join(tmp, "AppIcon.iconset")
os.makedirs(iconset)
for size in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        px = size * scale
        name = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
        icon.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
icon.save(os.path.join(os.path.dirname(OUT), "icon-1024.png"))
subprocess.run(["iconutil", "-c", "icns", iconset, "-o", OUT], check=True)
print("wrote", OUT)
