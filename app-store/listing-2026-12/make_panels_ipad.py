#!/usr/bin/env python3
"""The iPad App Store screenshots: the iPhone set's look (make_panels.py:
white field, two-line Futura headline) around the current app on an iPad.

Seven 2064x2752 panels (APP_IPAD_PRO_3GEN_129; every other iPad size falls
back to it). App Review rejected 1.14 (192) under 2.3.3 on 2026-11-20 for
an out-of-date iPad set, so each panel shows a real screen of this version
on an iPad. Panel 1 also has the iPhone in front: see hero().

    ~/.venvs/marracat/bin/python app-store/listing-2026-12/make_panels_ipad.py

Screens: raw-ipad/, captured by AppStoreTourUITests on an iPad Pro 13-inch
simulator in the light look with the status bar set to 9:41:

    TEST_RUNNER_MARRACAT_TOUR=1 TEST_RUNNER_MARRACAT_SHOT_DIR=$PWD/app-store/listing-2026-12/raw-ipad \\
      xcodebuild test -project Marracat.xcodeproj -scheme Marracat -destination "id=<iPad Pro 13-inch>" \\
      -only-testing:MarracatUITests/AppStoreTourUITests/testAppStoreTour

Upload:

    ~/.venvs/marracat/bin/python scripts/asc_listing_media.py --display APP_IPAD_PRO_3GEN_129 \\
        --screens app-store/listing-2026-12/out/ipad/*.png
"""
from pathlib import Path
from PIL import Image, ImageDraw

from make_panels import font, rounded, shadow, tracked

HERE = Path(__file__).resolve().parent
RAW, OUT = HERE / "raw-ipad", HERE / "out" / "ipad"
W, H = 2064, 2752
SW = 1520                      # screen width in a panel
TOP = 640                      # iPad screen top
BEZEL, RIM = 30, 4
PHONE_RAW = HERE / "raw"       # the iPhone captures, for panel 1's phone
HERO_PAD = 1760                # panel 1: the iPad's screen width, behind
HERO_PHONE = 880               # ...and the iPhone's, in front
HERO_PHONE_TOP = 800

# (capture, headline): the iPhone set's headlines, on the iPad's own screens.
PANELS = [
    ("home", "DISCOVER YOUR\nNEXT FAVORITE"),
    ("hair-aisles", "EVERY AISLE,\nEVERY BRAND"),
    ("jewelry-results", "SEARCH THAT\nGETS YOU"),
    ("fragrance-detail", "MEET THE\nMAKERS"),
    ("fragrance-detail-scrolled", "TRACK EVERY\nPRICE DROP"),
    ("brand-sale-alert", "NEVER MISS\nA SALE"),
    ("cart", "ONE CART,\nEVERY BRAND"),
]


def field():
    canvas = Image.new("RGBA", (W, H))
    grad = Image.linear_gradient("L").resize((1, H))
    wash = Image.composite(Image.new("RGB", (1, H), (236, 236, 240)), Image.new("RGB", (1, H), (255, 255, 255)), grad)
    canvas.paste(wash.resize((W, H)), (0, 0))
    return canvas


def headline_on(canvas, headline):
    d = ImageDraw.Draw(canvas)
    hf = font(150)
    for k, line in enumerate(headline.split("\n")):
        tracked(d, W / 2, 190 + k * 190, line, hf, (17, 17, 17), 20)


def device(canvas, shot, sx, top, sw, bezel, radius, corner, blur=50, alpha=90):
    """One device: a rim, a black bezel and the screen, with a soft shadow."""
    screen = shot.resize((sw, round(shot.height * sw / shot.width)), Image.LANCZOS)
    fx0, fy0 = sx - bezel - RIM, top - bezel - RIM
    fx1, fy1 = sx + sw + bezel + RIM, top + screen.height + bezel + RIM
    shadow(canvas, (fx0, fy0, fx1, fy1), radius, blur=blur, alpha=alpha, dy=30)
    d = ImageDraw.Draw(canvas)
    d.rounded_rectangle((fx0, fy0, fx1, fy1), radius=radius, fill=(200, 200, 206))
    d.rounded_rectangle((fx0 + RIM, fy0 + RIM, fx1 - RIM, fy1 - RIM), radius=radius - RIM, fill=(8, 8, 9))
    canvas.alpha_composite(rounded(screen, corner), (sx, top))


def panel(name, headline):
    canvas = field()
    headline_on(canvas, headline)
    device(canvas, Image.open(RAW / f"{name}.png").convert("RGB"), (W - SW) // 2, TOP, SW, BEZEL, 64, 32)
    return canvas.convert("RGB")


def hero(headline):
    """Panel 1: the iPhone in front, the iPad's Home behind it. Messages
    draws this panel, whole, as the picture on an App Store link's card, and
    the owner wants a phone there (2026-12-02: "The preview should be an
    iPhone not an iPad"). The iPad behind is a real screen of this version,
    so the set still shows the app in use on an iPad (guideline 2.3.3)."""
    canvas = field()
    headline_on(canvas, headline)
    device(canvas, Image.open(RAW / "home.png").convert("RGB"), (W - HERO_PAD) // 2, TOP, HERO_PAD, BEZEL, 64, 32)
    phone = Image.open(PHONE_RAW / "home.png").convert("RGB")
    device(canvas, phone, (W - HERO_PHONE) // 2, HERO_PHONE_TOP, HERO_PHONE, 26, 150, 122, blur=70, alpha=150)
    return canvas.convert("RGB")


def build():
    OUT.mkdir(parents=True, exist_ok=True)
    panels = []
    for i, (name, headline) in enumerate(PANELS):
        p = hero(headline) if i == 0 else panel(name, headline)
        p.save(OUT / f"{i + 1:02d}.png")
        panels.append(p)
    # Overview: the strip as the App Store shows it.
    h = 900
    w = round(W * h / H)
    strip = Image.new("RGB", (len(panels) * w + (len(panels) + 1) * 24, h + 48), (233, 233, 238))
    for i, p in enumerate(panels):
        strip.paste(p.resize((w, h), Image.LANCZOS), (24 + i * (w + 24), 24))
    strip.save(HERE / "out" / "overview-ipad.png")
    return HERE / "out" / "overview-ipad.png"


if __name__ == "__main__":
    print(build())
