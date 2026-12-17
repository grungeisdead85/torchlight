# make_torchlight_sheet.py
# Draws torchlight's sprite sheet: graphics/images/torchlight.png (32x32 cells).
#
# HOW THE COLOURS WORK (measured off vanilla, 2026-12-15)
# DF tints art by swapping EXACT ramp colours for the material's, not by
# multiplying: vanilla's wooden bowl (item_tool.png 0:2 base, 1:2 wood) is
# one drawing in two ramps, every colour's pixel count identical between
# the two cells. Art in any other colour is drawn as it is. The first torch
# was flat grey on neither ramp and came out plain grey in play.
#   NEUTRAL  the base ramp: tool base cells, and a workshop's base layer,
#            which DF tints with the building's material
#   WOOD     a tool's TOOL_GRAPHICS_WOOD cell, the same drawing
# So wood is drawn on the ramps (by step, 0 dark to 8 light), and iron,
# pitch and flame in fixed colours, which nothing tints.
#
# A 1x1 workshop's graphics are two cells tall: row 0 is the overhang drawn
# over the tile above (where vanilla workshops put their tops), row 1 is
# the building's own tile. The first build drew the whole stand in row 0,
# one tile north of the building, so clicking the art hit an empty tile.
#
# CELLS (column, row):
#   0,0  torch item, NEUTRAL      1,0  torch item, WOOD (same drawing)
#   2,0-1  stand base (the wooden handle, NEUTRAL; tinted by the building)
#   3,0-1  stand overlay, lit (iron stand, pitch head, flame)
#   4,0-1  stand overlay, unlit (while being built)
#   5,0  stand icon (build menu, fixed colours)
#   6,0  stand top, lit: base 2,0 and overlay 3,0 in one cell
#   7,0  stand top, unlit: base 2,0 and overlay 4,0 in one cell
# THE TOPS (2026-12-15): in play the overlay's overhang row (y 0) did not
# draw (no flame or head showed, the stand's own tile did), while in the
# first build a base layer y 0 cell did. Inference, not confirmed: DF
# draws the overhang for the base layer only. So the whole top goes in the
# base layer, its handle on the ramp (tinted) and its iron, pitch and flame
# in fixed colours (left alone, if the tint swaps ramp colours only).
# (The wall torch was dropped 2026-12-15: a stand beside a wall does the
# same job and looks better.)
#
# Light comes from the flame, above: faces turned up and towards it are
# lit, faces turned away fall to the dark end.
#
# Usage: python3 make_torchlight_sheet.py <out.png>

import random
import sys

from PIL import Image

T = 32
COLS, ROWS = 8, 3


def hexc(h):
    return ((h >> 16) & 255, (h >> 8) & 255, h & 255)


# ---- THE RAMPS (RM_Adaptive_Sprites.md, checked against item_tool.png) ----
NEUTRAL = [hexc(h) for h in (0x2F3038, 0x3C3E46, 0x494C54, 0x5A5E65, 0x6B7076,
                             0x8A9091, 0xA5A6A5, 0xC7C4B4, 0xFFFFFF)]
WOOD = [hexc(h) for h in (0x2F3038, 0x463E3D, 0x4E4743, 0x564F49, 0x605852,
                          0x746A63, 0x94877E, 0xB3A59E, 0xD7D3D2)]

# ---- FIXED COLOURS ----
IRON = [(28, 27, 31), (46, 45, 51), (68, 66, 74), (96, 94, 102), (132, 128, 136)]
IRON_WARM = (176, 128, 86)          # iron catching the flame
PITCH = [(30, 22, 17), (50, 36, 26), (74, 54, 38), (104, 78, 52)]
CHAR = [(26, 21, 19), (44, 36, 32), (64, 54, 48)]   # a spent, unlit head
FLAME = [(255, 252, 230), (255, 232, 140), (255, 186, 64), (236, 118, 34), (176, 60, 22)]
WOOD_FIXED = [(58, 37, 21), (84, 55, 31), (112, 76, 44), (142, 100, 60), (172, 128, 82)]  # icons only
# Neutral pale-ivory glass for belt lanterns & lampposts so the sprite never clashes with light tinting.
LANTERN_GLASS = [(255, 254, 248), (240, 238, 228), (212, 210, 200), (172, 170, 162)]
LANTERN_DARK = [(46, 50, 56), (68, 72, 78), (94, 98, 106)]
LANTERN_HALO = (240, 238, 224)


class Canvas:
    """A w x h RGBA canvas; ramp(x, y, step) paints a ramp step, put() a fixed colour."""

    def __init__(self, w, h, ramp=NEUTRAL):
        self.img = Image.new('RGBA', (w, h), (0, 0, 0, 0))
        self.ramp = ramp

    def put(self, x, y, c, a=255):
        if 0 <= x < self.img.width and 0 <= y < self.img.height:
            self.img.putpixel((x, y), (c[0], c[1], c[2], a))

    def step(self, x, y, k):
        self.put(x, y, self.ramp[max(0, min(8, k))])

    def empty(self, x, y):
        return self.img.getpixel((x, y))[3] == 0


# ---- THE FLAME (fixed colours, overlay) ----
# A teardrop 7 wide at the base tapering over 12 rows, its tip licking to
# the right, banded hot to cool from the core out; a few embers above.
def flame(cv, cx, base_y, seed):
    rng = random.Random(seed)
    rows = 12
    for i in range(rows):
        y = base_y - i
        t = i / (rows - 1)
        half = 3.6 * (1 - t ** 1.6) + 0.4
        lean = int(round(1.5 * t * t))
        for x in range(int(cx - half - 1), int(cx + half + 2)):
            d = abs(x - (cx + lean)) / max(half, 0.6)
            if d > 1.05:
                continue
            band = d + t * 0.55 + rng.uniform(-0.08, 0.08)
            k = 0 if band < 0.35 else 1 if band < 0.62 else 2 if band < 0.9 else 3 if band < 1.15 else 4
            cv.put(x, y, FLAME[k])
    for (ex, ey) in [(cx - 2, base_y - 14), (cx + 2, base_y - 15), (cx + 1, base_y - 13)]:
        cv.put(int(ex), int(ey), FLAME[2], 200)


def glow(cv, cx, cy, radius):
    for y in range(cv.img.height):
        for x in range(cv.img.width):
            d = ((x - cx) ** 2 + (y - cy) ** 2) ** 0.5
            if d < radius and cv.empty(x, y):
                a = int(64 * (1 - d / radius) ** 2)
                if a > 0:
                    cv.put(x, y, FLAME[2], a)


# ---- THE HEAD (fixed colours, overlay): 5 wide, 4 tall, a binding across ----
def head(cv, x0, y_top, lit):
    pal = PITCH if lit else CHAR
    for dy in range(4):
        for dx in range(5):
            k = 2 if dx in (1, 2) else 1
            if dy == 0:
                k = min(k + 1, len(pal) - 1)   # top face catches the flame
            if dx == 4:
                k = 0
            if dy == 2 and dx in (1, 2, 3):
                k = max(k - 1, 0)              # a binding
            cv.put(x0 + dx, y_top + dy, pal[k])
    if lit:
        for dx in range(1, 4):
            cv.put(x0 + dx, y_top, FLAME[3])   # embers on the rim


# ---- THE HANDLE (ramp steps, base layer): 3 wide, lit from the upper left ----
def handle(cv, x0, y_top, y_bot, seed):
    rng = random.Random(seed)
    for y in range(y_top, y_bot + 1):
        near = y < y_top + 4                    # nearer the flame, lighter
        g = rng.random() < 0.25                 # a grain mark
        cv.step(x0, y, (7 if near else 6) - (1 if g else 0))
        cv.step(x0 + 1, y, (5 if near else 4) - (1 if g else 0))
        cv.step(x0 + 2, y, 2 if near else 1)
    cv.step(x0 + 1, y_bot + 1, 0)               # the end grain's shadow


# =====================================================================
# THE TORCH ITEM (one drawing, both ramps)
# =====================================================================
# A stick lying diagonally, 3 px thick, its upper edge light, middle mid,
# lower edge dark, with a little grain. The head is a pitch-wrapped knot in
# fixed colours, so it stays dark whatever the wood.
def torch_item(ramp):
    cv = Canvas(T, T, ramp)
    rng = random.Random(7)
    for i in range(19):
        x, y = 5 + i, 27 - i
        cv.step(x, y - 1, 7)
        cv.step(x, y, 5 if rng.random() > 0.2 else 4)
        cv.step(x + 1, y, 3)
        cv.step(x + 1, y + 1, 1)
    cv.step(5, 28, 0)
    cv.step(4, 27, 0)
    hx, hy = 24, 8
    for dy in range(-5, 6):
        for dx in range(-5, 6):
            u = (dx - dy) / 1.414      # along the stick
            v = (dx + dy) / 1.414      # across it
            if (u / 4.6) ** 2 + (v / 3.1) ** 2 > 1:
                continue
            k = 3 if v < -1.2 else 2 if v < 1.0 else 1
            if int(round(u)) % 3 == 0 and abs(v) < 2.6:
                k = max(k - 1, 0)       # a binding across the wrap
            cv.put(hx + dx, hy + dy, PITCH[k])
    cv.put(hx - 3, hy - 2, PITCH[3])
    return cv.img


# =====================================================================
# THE TORCH STAND (32 x 64: row 0 the overhang, row 1 the building's tile)
# =====================================================================
# Feet on rows 58-62, shaft 40-57, cup 37-39, handle 31-36, head 27-30,
# flame from row 26 up to about 12. The stand's body is on its own tile;
# the torch and flame rise into the overhang above.
CX = 15


def stand_base():
    cv = Canvas(T, 2 * T)
    handle(cv, CX - 1, 31, 37, seed=3)
    return cv.img


def stand_overlay(lit):
    cv = Canvas(T, 2 * T)
    for (fx, fy, dx) in [(CX - 6, 62, 1), (CX + 6, 62, -1), (CX, 62, 0)]:
        for k in range(5):
            x, y = fx + dx * k, fy - (k // 2)
            cv.put(x, y, IRON[1])
            cv.put(x, y - 1, IRON[2])
    for y in range(40, 60):
        cv.put(CX - 1, y, IRON_WARM if (lit and y < 44) else IRON[3])
        cv.put(CX, y, IRON[2])
        cv.put(CX + 1, y, IRON[0])
    for x in range(CX - 2, CX + 3):
        cv.put(x, 50, IRON[3] if x < CX else IRON[1])
    for x in range(CX - 3, CX + 4):
        cv.put(x, 39, IRON[1])
        cv.put(x, 38, IRON[3] if x < CX else IRON[2])
    cv.put(CX - 4, 37, IRON[3]); cv.put(CX + 4, 37, IRON[1])
    if lit:
        for x in range(CX - 3, CX + 2):
            cv.put(x, 37, IRON_WARM)
    head(cv, CX - 2, 27, lit)
    if lit:
        flame(cv, CX, 27, seed=11)
        glow(cv, CX, 21, 12)
    return cv.img


# =====================================================================
# THE ICONS (build menu: one cell, fixed colours, no tint)
# =====================================================================
# The building drawn whole, its wood in a mid oak brown, then the 64 rows
# cut to the 32 that show the torch: rows 16-47.
def icon(base, overlay):
    full = Image.new('RGBA', (T, 2 * T), (0, 0, 0, 0))
    b = base.copy()
    px = b.load()
    for y in range(b.height):
        for x in range(b.width):
            r, g, bl, a = px[x, y]
            if a and (r, g, bl) in NEUTRAL:
                k = NEUTRAL.index((r, g, bl))
                px[x, y] = WOOD_FIXED[min(4, k * 5 // 9)] + (a,)
    full.alpha_composite(b)
    full.alpha_composite(overlay)
    return full.crop((0, 16, T, 48))


def main(out):
    sheet = Image.new('RGBA', (T * COLS, T * ROWS), (0, 0, 0, 0))

    def paste(img, col, row):
        sheet.alpha_composite(img, (col * T, row * T))

    paste(torch_item(NEUTRAL), 0, 0)
    paste(torch_item(WOOD), 1, 0)
    sb, sl, su = stand_base(), stand_overlay(True), stand_overlay(False)
    for col, img in [(2, sb), (3, sl), (4, su)]:
        paste(img, col, 0)
    paste(icon(sb, sl), 5, 0)
    for col, ov in [(6, sl), (7, su)]:
        top = sb.crop((0, 0, T, T))
        top.alpha_composite(ov.crop((0, 0, T, T)))
        paste(top, col, 0)

    # ---- CAMPFIRE (32 x 64, packed into row 1's free cells) ----
    STONE = [(40, 38, 42), (62, 59, 64), (88, 84, 90), (116, 111, 118)]

    def campfire_base():
        cv = Canvas(T, 2 * T)
        rng = random.Random(19)
        for i in range(17):
            x, y = 7 + i, 55 - i // 2
            g = 1 if rng.random() < 0.25 else 0
            cv.step(x, y - 1, 7 - g); cv.step(x, y, 5 - g); cv.step(x, y + 1, 2)
        for i in range(16):
            x, y = 8 + i, 47 + i // 2
            g = 1 if rng.random() < 0.25 else 0
            cv.step(x, y - 1, 6 - g); cv.step(x, y, 4 - g); cv.step(x, y + 1, 1)
        for y in range(45, 53):
            cv.step(14, y, 6); cv.step(15, y, 4); cv.step(16, y, 2)
        return cv.img

    def campfire_overlay(lit):
        cv = Canvas(T, 2 * T)
        rng = random.Random(23)
        stones = [
            (15, 45, 3, 2), (9, 46, 3, 2), (21, 46, 3, 2),
            (5, 50, 2, 2), (25, 50, 2, 2),
            (6, 54, 3, 2), (24, 54, 3, 2),
            (10, 57, 3, 2), (20, 57, 3, 2), (15, 58, 3, 2),
        ]
        for (sx, sy, rw, rh) in stones:
            for dy in range(-rh, rh + 1):
                for dx in range(-rw, rw + 1):
                    if (dx / (rw + 0.3)) ** 2 + (dy / (rh + 0.3)) ** 2 > 1.0:
                        continue
                    px, py = sx + dx, sy + dy
                    inward = (px - CX) * (sx - CX) + (py - 51) * (sy - 51) < 0
                    if lit and inward and dy <= 0:
                        cv.put(px, py, IRON_WARM)
                    else:
                        k = 3 if dy < 0 else 2 if dy == 0 else 1 if dy < rh else 0
                        cv.put(px, py, STONE[k])
        if not lit:
            for (ax, ay) in [(13, 52), (15, 53), (18, 52), (14, 50), (16, 51)]:
                cv.put(ax, ay, CHAR[1])
            return cv.img
        for y in range(50, 55):
            for x in range(10, 22):
                if ((x - CX) / 5.5) ** 2 + ((y - 52) / 2.6) ** 2 <= 1.0 and rng.random() < 0.45:
                    cv.put(x, y, FLAME[1 if rng.random() < 0.25 else 3 if rng.random() < 0.65 else 4])
        for (tx, by, rows, hw, s) in [(12, 51, 14, 2.6, 31), (19, 51, 15, 2.8, 37), (15, 50, 21, 4.2, 41)]:
            trng = random.Random(s)
            for i in range(rows):
                y = by - i
                t = i / (rows - 1)
                half = hw * (1 - t ** 1.5) + 0.4
                lean = int(round(1.4 * t * t * (1 if tx >= CX else -1)))
                for x in range(int(tx - half - 1), int(tx + half + 2)):
                    d = abs(x - (tx + lean)) / max(half, 0.6)
                    if d > 1.05:
                        continue
                    band = d + t * 0.52 + trng.uniform(-0.08, 0.08)
                    k = 0 if band < 0.35 else 1 if band < 0.62 else 2 if band < 0.9 else 3 if band < 1.15 else 4
                    cv.put(x, y, FLAME[k])
        for (ex, ey) in [(13, 27), (17, 25), (15, 23), (18, 28)]:
            cv.put(ex, ey, FLAME[2], 200)
        glow(cv, CX, 43, 14)
        return cv.img

    def campfire_icon(base, overlay):
        full = Image.new('RGBA', (T, 2 * T), (0, 0, 0, 0))
        b = base.copy()
        px = b.load()
        for y in range(b.height):
            for x in range(b.width):
                r, g, bl, a = px[x, y]
                if a and (r, g, bl) in NEUTRAL:
                    k = NEUTRAL.index((r, g, bl))
                    px[x, y] = WOOD_FIXED[min(4, k * 5 // 9)] + (a,)
        full.alpha_composite(b)
        full.alpha_composite(overlay)
        return full.crop((0, 28, T, 60))

    cb, cl, cu = campfire_base(), campfire_overlay(True), campfire_overlay(False)
    paste(cb.crop((0, T, T, 2 * T)), 0, 1)
    paste(cu.crop((0, T, T, 2 * T)), 1, 1)
    paste(cl.crop((0, T, T, 2 * T)), 5, 1)
    ctop = cb.crop((0, 0, T, T))
    ctop.alpha_composite(cl.crop((0, 0, T, T)))
    paste(ctop, 6, 1)
    paste(campfire_icon(cb, cl), 7, 1)

    def neutral_glow(cv, cx, cy, radius, peak_alpha=56):
        for y in range(cv.img.height):
            for x in range(cv.img.width):
                d = ((x - cx) ** 2 + (y - cy) ** 2) ** 0.5
                if d < radius and cv.empty(x, y):
                    a = int(peak_alpha * (1 - d / radius) ** 2)
                    if a > 0:
                        cv.put(x, y, LANTERN_HALO, a)

    # ---- BELT LANTERN (32 x 32 at 0,2: NEUTRAL metal housing + neutral pale glass) ----
    def belt_lantern():
        cv = Canvas(T, T, NEUTRAL)
        # Belt hook / ring at top
        for x in range(13, 19):
            cv.step(x, 4, 6 if x < 16 else 3)
        cv.step(12, 5, 5); cv.step(19, 5, 2)
        cv.step(12, 6, 4); cv.step(19, 6, 1)
        # Cap / chimney
        for x in range(13, 19):
            cv.step(x, 7, 7 if x < 16 else 4)
        for x in range(11, 21):
            cv.step(x, 8, 6 if x < 15 else 4 if x < 18 else 2)
            cv.step(x, 9, 5 if x < 15 else 3 if x < 18 else 1)
        for x in range(9, 23):
            cv.step(x, 10, 7 if x < 14 else 5 if x < 19 else 2)
            cv.step(x, 11, 4 if x < 16 else 1)
        # Neutral luminous glass chamber (fixed pale ivory)
        for y in range(12, 24):
            for x in range(11, 21):
                dx = abs(x - 15.5) / 4.5
                dy = abs(y - 18.0) / 5.5
                d = (dx * dx + dy * dy) ** 0.5
                k = 0 if d < 0.38 else 1 if d < 0.68 else 2 if d < 0.94 else 3
                cv.put(x, y, LANTERN_GLASS[k])
        # Metal side struts & vertical guard bar
        for y in range(12, 24):
            cv.step(10, y, 6); cv.step(11, y, 3)
            cv.step(20, y, 3); cv.step(21, y, 1)
            cv.step(15, y, 5); cv.step(16, y, 2)
        # Base plate / oil reservoir
        for x in range(9, 23):
            cv.step(x, 24, 6 if x < 15 else 4 if x < 19 else 2)
            cv.step(x, 25, 4 if x < 15 else 2 if x < 19 else 0)
        for x in range(11, 21):
            cv.step(x, 26, 5 if x < 16 else 2)
            cv.step(x, 27, 2 if x < 16 else 0)
        neutral_glow(cv, 15.5, 18.0, 11)
        return cv.img

    # ---- LAMPPOST (32 x 64, packed into row 2 cols 1..6) ----
    # Base layer carries the NEUTRAL-ramp metal post, plinth, and lamp housing
    # so the whole post tints with the belt lantern's metal. Overhang (y 0)
    # holds the full lamp head + neutral glass in base layer (DF base-only y 0).
    def lamppost_base():
        cv = Canvas(T, 2 * T, NEUTRAL)
        # Stepped plinth base (rows 57..62)
        for x in range(CX - 5, CX + 6):
            cv.step(x, 62, 1 if x > CX + 1 else 3 if x > CX - 2 else 5)
            cv.step(x, 61, 2 if x > CX + 1 else 4 if x > CX - 2 else 6)
        for x in range(CX - 3, CX + 4):
            cv.step(x, 60, 2 if x > CX else 5)
            cv.step(x, 59, 3 if x > CX else 6)
        for x in range(CX - 2, CX + 3):
            cv.step(x, 58, 3 if x > CX else 6)
            cv.step(x, 57, 2 if x > CX else 5)
        # Tall slender metal shaft (rows 30..56) with mid collar
        for y in range(30, 57):
            cv.step(CX - 1, y, 6 if y < 38 else 5)
            cv.step(CX, y, 4 if y < 38 else 3)
            cv.step(CX + 1, y, 1)
        for x in range(CX - 2, CX + 3):
            cv.step(x, 45, 6 if x < CX else 4 if x == CX else 2)
            cv.step(x, 46, 4 if x < CX else 2 if x == CX else 1)
        # Upper crossbar / lantern cradle (rows 27..29)
        for x in range(CX - 4, CX + 5):
            cv.step(x, 29, 5 if x < CX else 3 if x < CX + 3 else 1)
            cv.step(x, 28, 7 if x < CX else 4 if x < CX + 3 else 2)
        for x in range(CX - 3, CX + 4):
            cv.step(x, 27, 6 if x < CX else 2)
        # Lantern cage frame (rows 15..26)
        for y in range(15, 27):
            cv.step(CX - 4, y, 6); cv.step(CX - 3, y, 3)
            cv.step(CX + 3, y, 3); cv.step(CX + 4, y, 1)
            cv.step(CX, y, 5)
        # Lantern peaked cap + finial (rows 8..14)
        for x in range(CX - 5, CX + 6):
            cv.step(x, 14, 7 if x < CX else 4 if x < CX + 3 else 1)
            cv.step(x, 13, 6 if x < CX else 3 if x < CX + 3 else 1)
        for x in range(CX - 3, CX + 4):
            cv.step(x, 12, 7 if x < CX else 3)
            cv.step(x, 11, 6 if x < CX else 2)
        for x in range(CX - 1, CX + 2):
            cv.step(x, 10, 7 if x <= CX else 3)
        cv.step(CX, 9, 7); cv.step(CX, 8, 5)
        return cv.img

    def lamppost_overlay(lit):
        cv = Canvas(T, 2 * T, NEUTRAL)
        # Glass panes inside lantern cage (rows 15..26, leaving frame struts untouched)
        for y in range(15, 27):
            for x in range(CX - 2, CX + 3):
                if x == CX:
                    continue
                if lit:
                    dx = abs(x - CX) / 3.0
                    dy = abs(y - 20.5) / 6.0
                    d = (dx * dx + dy * dy) ** 0.5
                    k = 0 if d < 0.4 else 1 if d < 0.72 else 2 if d < 0.96 else 3
                    cv.put(x, y, LANTERN_GLASS[k])
                else:
                    k = 2 if y < 19 else 1 if y < 23 else 0
                    cv.put(x, y, LANTERN_DARK[k])
        # Subtle pale highlight on upper shaft collar when lit (y 1 tile)
        if lit:
            for y in range(32, 37):
                cv.put(CX - 1, y, LANTERN_GLASS[1], 110)
            neutral_glow(cv, CX, 20.5, 13, peak_alpha=60)
        return cv.img

    def lamppost_icon(base, overlay):
        full = Image.new('RGBA', (T, 2 * T), (0, 0, 0, 0))
        b = base.copy()
        px = b.load()
        for y in range(b.height):
            for x in range(b.width):
                r, g, bl, a = px[x, y]
                if a and (r, g, bl) in NEUTRAL:
                    k = NEUTRAL.index((r, g, bl))
                    px[x, y] = IRON[min(4, k * 5 // 9)] + (a,)
        full.alpha_composite(b)
        full.alpha_composite(overlay)
        return full.crop((0, 7, T, 39))

    paste(belt_lantern(), 0, 2)
    lpb, lpl, lpu = lamppost_base(), lamppost_overlay(True), lamppost_overlay(False)
    paste(lpb.crop((0, T, T, 2 * T)), 1, 2)
    paste(lpu.crop((0, T, T, 2 * T)), 2, 2)
    paste(lpl.crop((0, T, T, 2 * T)), 3, 2)
    for col, ov in [(4, lpl), (5, lpu)]:
        top = lpb.crop((0, 0, T, T))
        top.alpha_composite(ov.crop((0, 0, T, T)))
        paste(top, col, 2)
    paste(lamppost_icon(lpb, lpl), 6, 2)
    sheet.save(out)
    print('wrote', out, sheet.size)


if __name__ == '__main__':
    main(sys.argv[1])
