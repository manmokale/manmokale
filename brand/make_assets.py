#!/usr/bin/env python3
"""Generates every logo size the app uses from the two source images here.

    python3 brand/make_assets.py        (needs Pillow)

heart-source.png     the mark: app icon, favicon, BrandMark in the app
wordmark-source.png  the name "preetoo": shown where the app's name is

Writes into app/: in-app assets, Android launcher icons and splash, iOS app
icon and launch image, and the web favicon, icons and loading-screen images.
"""
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"
BG = (255, 247, 250, 255)  # #FFF7FA, the app's light background
# App icon background: a diagonal peach -> lilac gradient behind the heart.
# Android draws the same gradient as a vector (drawable/ic_launcher_background.xml).
ICON_FROM = (0xFF, 0xE8, 0xD6)  # top left, #FFE8D6
ICON_TO = (0xEE, 0xD6, 0xFF)  # bottom right, #EED6FF


def trimmed(name):
    """The source image cropped to its opaque part (drops empty margins)."""
    im = Image.open(ROOT / "brand" / name).convert("RGBA")
    box = im.getchannel("A").point(lambda v: 255 if v > 128 else 0).getbbox()
    return im.crop(box)


HEART = trimmed("heart-source.png")
WORD = trimmed("wordmark-source.png")


def fit(im, w, h):
    """im scaled to fit inside w x h, keeping its aspect ratio."""
    s = min(w / im.width, h / im.height)
    return im.resize((max(1, round(im.width * s)), max(1, round(im.height * s))), Image.LANCZOS)


def centered(im, size, frac, bg=(0, 0, 0, 0)):
    """A size x size square with im centred, taking frac of the side."""
    canvas = Image.new("RGBA", (size, size), bg)
    logo = fit(im, size * frac, size * frac)
    canvas.alpha_composite(logo, ((size - logo.width) // 2, (size - logo.height) // 2))
    return canvas


def gradient(size):
    """A size x size square of the icon gradient, top left to bottom right."""
    ramp = Image.new("RGB", (256, 1))
    for i in range(256):
        ramp.putpixel((i, 0), tuple(round(a + (b - a) * i / 255) for a, b in zip(ICON_FROM, ICON_TO)))
    # Diagonal: rotate a horizontal ramp by 45 degrees and crop the middle.
    big = ramp.resize((size * 2, size * 2)).rotate(-45, resample=Image.BICUBIC, expand=False)
    return big.crop((size // 2, size // 2, size // 2 + size, size // 2 + size)).convert("RGBA")


def icon(size, frac, rounded=False):
    """The heart on the gradient: an app icon."""
    out = gradient(size)
    logo = fit(HEART, size * frac, size * frac)
    out.alpha_composite(logo, ((size - logo.width) // 2, (size - logo.height) // 2))
    if rounded:  # for places that show the image as is (old Android launchers)
        mask = Image.new("L", (size, size), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, size - 1, size - 1), radius=size * 0.22, fill=255)
        out.putalpha(mask)
    return out


def lockup(width):
    """Heart above the wordmark (splash screens), transparent, `width` px wide."""
    heart = fit(HEART, width * 0.62, width)
    word = fit(WORD, width, width)
    gap = round(width * 0.12)
    out = Image.new("RGBA", (width, heart.height + gap + word.height), (0, 0, 0, 0))
    out.alpha_composite(heart, ((width - heart.width) // 2, 0))
    out.alpha_composite(word, ((width - word.width) // 2, heart.height + gap))
    return out


def save(im, path, opaque=False):
    path = APP / path
    path.parent.mkdir(parents=True, exist_ok=True)
    (im.convert("RGB") if opaque else im).save(path, optimize=True)


# In the app (Flutter assets); sized for 3x screens.
save(fit(HEART, 480, 480), "assets/brand/logo.png")
save(fit(WORD, 1200, 400), "assets/brand/wordmark.png")

# iOS: app icon (opaque, as iOS requires; it rounds the corners) and launch image.
icons = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
for f in icons.glob("Icon-App-*.png"):
    pt, scale = f.stem.removeprefix("Icon-App-").split("@")
    px = round(float(pt.split("x")[0]) * int(scale.removesuffix("x")))
    save(icon(px, 0.72), f.relative_to(APP), opaque=True)
launch = "ios/Runner/Assets.xcassets/LaunchImage.imageset/LaunchImage"
LAUNCH_PT = 180  # width in points; LaunchScreen.storyboard has the same size
for scale, suffix in ((1, ""), (2, "@2x"), (3, "@3x")):
    save(lockup(LAUNCH_PT * scale), f"{launch}{suffix}.png")
print("iOS launch image:", lockup(LAUNCH_PT).size, "points")

# Android: launcher icons, legacy splash, and the Android 12+ splash.
res = "android/app/src/main/res"
for d, k in (("mdpi", 1), ("hdpi", 1.5), ("xhdpi", 2), ("xxhdpi", 3), ("xxxhdpi", 4)):
    save(icon(round(48 * k), 0.72, rounded=True), f"{res}/mipmap-{d}/ic_launcher.png")
    # Adaptive icon: 108dp, of which the launcher mask may show only the
    # centre 66dp, so the mark stays inside that. The gradient behind it is
    # drawable/ic_launcher_background.xml.
    save(centered(HEART, round(108 * k), 0.56), f"{res}/mipmap-{d}/ic_launcher_foreground.png")
    # Before Android 12: heart + name centred on the launch background.
    save(lockup(round(180 * k)), f"{res}/drawable-{d}/splash_lockup.png")
    # Android 12+: the icon is 288dp, shown inside a 192dp circle...
    save(centered(HEART, round(288 * k), 0.5), f"{res}/drawable-{d}/splash_icon.png")
    # ...and the name as the branding image (200 x 80dp, at the bottom).
    brand = Image.new("RGBA", (round(200 * k), round(80 * k)), (0, 0, 0, 0))
    word = fit(WORD, brand.width * 0.8, brand.height * 0.6)
    brand.alpha_composite(word, ((brand.width - word.width) // 2, (brand.height - word.height) // 2))
    save(brand, f"{res}/drawable-{d}/splash_branding.png")

# Web: favicon, PWA icons, and the loading screen shown before Flutter starts.
save(centered(HEART, 64, 0.94), "web/favicon.png")
for px in (192, 512):
    save(icon(px, 0.72), f"web/icons/Icon-{px}.png", opaque=True)
    # Maskable: the browser may crop to a circle of 80%, so keep it smaller.
    save(icon(px, 0.56), f"web/icons/Icon-maskable-{px}.png", opaque=True)
save(icon(180, 0.72), "web/icons/apple-touch-icon.png", opaque=True)
save(lockup(480), "web/splash.png")
print("done")
