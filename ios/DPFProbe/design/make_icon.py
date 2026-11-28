"""Иконка DPF Probe: силуэт внедорожника + сажевый фильтр (соты) с пламенем. Оригинальный рисунок, без чужих логотипов."""
import math
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

N = 1024
SS = 4  # суперсэмплинг для гладких краёв
W = N * SS


def s(v):
    return int(v * SS)


img = Image.new("RGB", (W, W))
px = img.load()
# Фон: глубокий британский зелёный, вертикальный градиент.
top, bot = (24, 74, 56), (8, 34, 26)
grad = Image.new("RGB", (1, W))
for y in range(W):
    t = y / (W - 1)
    grad.putpixel((0, y), tuple(int(top[i] * (1 - t) + bot[i] * t) for i in range(3)))
img = grad.resize((W, W))
d = ImageDraw.Draw(img)

WHITE = (244, 244, 238)
ORANGE = (255, 140, 30)
YELLOW = (255, 206, 70)

# --- Силуэт внедорожника (вид сбоку): длинная плоская крыша, вертикальная задняя стойка, короткий капот.
body = [
    (150, 490), (170, 430), (300, 400),            # бампер, капот
    (390, 310), (430, 265), (760, 260),            # лобовое, крыша
    (850, 275), (875, 330), (880, 430),            # задняя стойка
    (875, 490), (860, 520), (165, 520),            # задний бампер, низ
]
d.polygon([(s(x), s(y)) for x, y in body], fill=WHITE)
# Окна (цвет фона): два стекла с тонкой стойкой между ними.
win_col = (20, 64, 48)
d.polygon([(s(x), s(y)) for x, y in [(410, 400), (448, 295), (585, 290), (585, 400)]], fill=win_col)
d.polygon([(s(x), s(y)) for x, y in [(612, 400), (612, 290), (780, 290), (830, 310), (842, 400)]], fill=win_col)
# Колёса: вырез под арку цветом фона + колесо.
for cx in (300, 730):
    d.ellipse([s(cx - 92), s(520 - 92), s(cx + 92), s(520 + 92)], fill=(12, 44, 34))
    d.ellipse([s(cx - 74), s(520 - 74), s(cx + 74), s(520 + 74)], fill=WHITE)
    d.ellipse([s(cx - 36), s(520 - 36), s(cx + 36), s(520 + 36)], fill=(12, 44, 34))

# --- Сажевый фильтр: соты в скруглённом прямоугольнике внизу, над ними пламя.
fx0, fy0, fx1, fy1 = 230, 690, 794, 880
d.rounded_rectangle([s(fx0), s(fy0), s(fx1), s(fy1)], radius=s(36), fill=(12, 44, 34), outline=WHITE, width=s(10))
r = 26
hex_w = math.sqrt(3) * r
for row in range(4):
    y = fy0 + 42 + row * r * 1.5
    offs = hex_w / 2 if row % 2 else 0
    x = fx0 + 46 + offs
    while x < fx1 - 40:
        pts = [(x + r * 0.86 * math.cos(math.radians(60 * k + 30)), y + r * 0.86 * math.sin(math.radians(60 * k + 30))) for k in range(6)]
        d.polygon([(s(a), s(b)) for a, b in pts], outline=(120, 150, 138), width=s(5))
        x += hex_w

# Пламя-капля в центре фильтра: «фильтр прожигается».
def drop(cx, cy, w, h, col, m=1.6):
    pts=[]
    for k in range(361):
        a=math.radians(k)
        x=cx + w*math.sin(a)*(math.sin(a/2)**m)
        y=cy - h*math.cos(a)
        pts.append((s(x), s(y)))
    d.polygon(pts, fill=col)

drop(512, 760, 120, 150, (12, 44, 34))   # тёмная обводка
drop(512, 772, 98, 128, ORANGE)
drop(512, 812, 56, 78, YELLOW)

img = img.resize((N, N), Image.LANCZOS)
img.save(sys.argv[1], "PNG")
print("saved", sys.argv[1], img.size)
