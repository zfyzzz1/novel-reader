#!/usr/bin/env python3
# 生成「小说阅读器」App 图标
from PIL import Image, ImageDraw, ImageFont, ImageFilter

S = 1024
img = Image.new("RGB", (S, S), "#1c5e4c")
px = img.load()
# 对角渐变
c1 = (58, 161, 126)
c2 = (20, 78, 62)
for y in range(S):
    for x in range(S):
        t = (x + y) / (2.0 * S)
        px[x, y] = (
            int(c1[0] * (1 - t) + c2[0] * t),
            int(c1[1] * (1 - t) + c2[1] * t),
            int(c1[2] * (1 - t) + c2[2] * t),
        )

d = ImageDraw.Draw(img, "RGBA")

# 柔光圆
d.ellipse((80, 60, 720, 700), fill=(255, 255, 255, 16))
d.ellipse((420, 420, 1040, 1040), fill=(0, 0, 0, 25))

# 两页书
page = (247, 241, 224, 255)
page_shade = (226, 216, 190, 255)
left = [(170, 300), (500, 262), (500, 768), (170, 806)]
right = [(524, 262), (854, 300), (854, 806), (524, 768)]
# 阴影
d.polygon([(x + 10, y + 16) for x, y in left], fill=(0, 0, 0, 60))
d.polygon([(x + 10, y + 16) for x, y in right], fill=(0, 0, 0, 60))
d.polygon(left, fill=page)
d.polygon(right, fill=page)
# 书页内阴影（靠书脊处）
d.polygon([(440, 268), (500, 262), (500, 768), (440, 774)], fill=page_shade)
d.polygon([(524, 262), (584, 268), (584, 774), (524, 768)], fill=page_shade)
# 中间书脊
d.line((512, 262, 512, 768), fill=(180, 168, 140, 255), width=10)

# 文字横线
line_color = (150, 168, 160, 255)
for i, y in enumerate(range(360, 720, 62)):
    x_end = 440 if i < 4 else 360
    d.rounded_rectangle((210, y, x_end, y + 18), radius=9, fill=line_color)
    d.rounded_rectangle((584, y, 854 - (0 if i < 4 else 80), y + 18), radius=9, fill=line_color)

# TXT 徽标
try:
    font = ImageFont.truetype("/usr/share/fonts/truetype/lato/Lato-Bold.ttf", 150)
except Exception:
    font = ImageFont.load_default(size=150)
badge = (130, 760, 400, 900)
d.rounded_rectangle(badge, radius=40, fill=(255, 205, 90, 255))
tb = d.textbbox((0, 0), "TXT", font=font)
tw, th = tb[2] - tb[0], tb[3] - tb[1]
d.text(((badge[0] + badge[2]) / 2 - tw / 2 - tb[0], (badge[1] + badge[3]) / 2 - th / 2 - tb[1]),
       "TXT", font=font, fill=(40, 60, 50, 255))

img = img.filter(ImageFilter.SMOOTH_MORE)
img.save("AppIcon1024.png")

sizes = {
    "AppIcon20x20@2x.png": 40, "AppIcon20x20@3x.png": 60,
    "AppIcon29x29@2x.png": 58, "AppIcon29x29@3x.png": 87,
    "AppIcon40x40@2x.png": 80, "AppIcon40x40@3x.png": 120,
    "AppIcon60x60@2x.png": 120, "AppIcon60x60@3x.png": 180,
    "AppIcon83.5x83.5@2x.png": 167,
}
for name, sz in sizes.items():
    img.resize((sz, sz), Image.LANCZOS).save(name)
print("icons ok")
