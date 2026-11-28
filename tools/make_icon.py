#!/usr/bin/env python3
"""Build every app icon from the Fuzion Frenzy logo: white logo on a dark backdrop, the top pip lit in Xbox green,
the F in yellow-gold.

    python3 tools/make_icon.py [logo.png]        # default: icons/source-logo.png

Run from anywhere; paths are relative to the repo. Needs Pillow, NumPy and SciPy; the .icns also needs iconutil
(macOS). The outputs are checked in, so a build needs none of this. Writes:

    icon-1024.png                 base icon: rounded square inset on a transparent canvas, with a soft shadow (the
                                  macOS shape); macOS, Windows and Linux icons are made from it
    icons/FuzionFrenzy.icns       macOS, 16 to 1024 px
    icons/FuzionFrenzy.ico        Windows, 16 to 256 px
    icons/FuzionFrenzy-256.png    Linux window and .desktop icon
    icons/tvos/Assets.xcassets    tvOS: layered App Icon (400x240 @1x/@2x, 1280x768 App Store) and Top Shelf
                                  images, compiled by actool. tvOS rounds and lights its icons itself, so these
                                  are full-bleed 5:3 layers built from the logo, not from icon-1024.png:
                                  back = the backdrop, middle = white logo and gold F, front = green pip and glow.
"""

from __future__ import annotations

import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFilter
from scipy import ndimage

ROOT = Path(__file__).resolve().parent.parent
ICONS = ROOT / "icons"
SIZE = 1024
XBOX_GREEN = (16, 124, 16)     # #107C10, the Xbox brand green
GREEN_HOT = (155, 240, 11)     # #9BF00B, the original Xbox's bright lime, for the lit core
GOLD_TOP = (255, 216, 77)      # #FFD84D, warm yellow-gold where the light catches the F
GOLD_BOTTOM = (224, 154, 18)   # #E09A12, deeper gold at its foot
PIP_SEED = (760, 150)          # (x, y) inside the top pip of the 1280x1211 source logo
F_SEED = (700, 600)            # (x, y) inside the F's top bar
GLOW_REF = 758                 # logo size (px, longest side) the glow radii below were tuned at


def lerp(a, b, t):
    return a + (b - a) * t


def backdrop(w: int, h: int) -> Image.Image:
    """Near-black radial gradient with a faint green cast toward the centre."""
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    r = np.hypot(x - w * 0.5, y - h * 0.42) / (max(w, h) * 0.75)
    t = np.clip(r, 0, 1)[..., None]
    rgb = lerp(np.array([24, 32, 26], np.float32), np.array([6, 8, 7], np.float32), t)
    return Image.fromarray(np.dstack([rgb, np.full((h, w, 1), 255, np.float32)]).astype(np.uint8))


def shape_masks(logo: Image.Image, *seeds: tuple[int, int]) -> list[np.ndarray]:
    """The mask of each logo shape (connected component) holding a seed point, same size as the logo."""
    labels, _ = ndimage.label(np.array(logo)[..., 3] > 0)
    masks = []
    for x, y in seeds:
        if not labels[y, x]:
            sys.exit(f"make_icon: seed {(x, y)} is not inside a logo shape - is this the expected 1280x1211 logo?")
        masks.append(labels == labels[y, x])
    return masks


def without(logo: Image.Image, *masks: np.ndarray) -> Image.Image:
    """The logo with the masked shapes cut out."""
    rest = np.array(logo)
    for m in masks:
        rest[m, 3] = 0
    return Image.fromarray(rest)


def gold_f(logo: Image.Image, mask: np.ndarray) -> Image.Image:
    """The F filled with a top-to-bottom yellow-gold gradient."""
    h, w = mask.shape
    ys, _ = np.nonzero(mask)
    t = np.clip((np.arange(h, dtype=np.float32) - ys.min()) / max(1, np.ptp(ys)), 0, 1)[:, None, None]
    rgb = np.broadcast_to(lerp(np.array(GOLD_TOP, np.float32), np.array(GOLD_BOTTOM, np.float32), t), (h, w, 3))
    alpha = np.array(logo)[..., 3].astype(np.float32) * mask
    return Image.fromarray(np.dstack([rgb, alpha]).astype(np.uint8))


def lit_pip(logo: Image.Image, mask: np.ndarray) -> Image.Image:
    """The pip filled green, bright at its centroid and deepening to Xbox green at the edges."""
    h, w = mask.shape
    ys, xs = np.nonzero(mask)
    cy, cx = ys.mean(), xs.mean()
    span = max(np.ptp(xs), np.ptp(ys)) * 0.6
    y, x = np.mgrid[0:h, 0:w].astype(np.float32)
    t = np.clip(np.hypot(x - cx, y - cy) / span, 0, 1)[..., None] ** 1.4
    rgb = lerp(np.array(GREEN_HOT, np.float32), np.array(XBOX_GREEN, np.float32), t)
    alpha = np.array(logo)[..., 3].astype(np.float32) * mask
    return Image.fromarray(np.dstack([rgb, alpha]).astype(np.uint8))


def glow(layer: Image.Image, radius: float, strength: float) -> Image.Image:
    """A blurred, brightened green halo from the layer's alpha."""
    a = layer.getchannel("A").filter(ImageFilter.GaussianBlur(radius))
    a = a.point(lambda v: min(255, int(v * strength)))
    halo = Image.new("RGBA", layer.size, XBOX_GREEN + (0,))
    halo.putalpha(a)
    return halo


class Logo:
    """The source logo split into its parts: the white shapes, the gold F and the lit pip."""

    def __init__(self, path: Path):
        logo = Image.open(path).convert("RGBA")
        pip_mask, f_mask = shape_masks(logo, PIP_SEED, F_SEED)
        self.box = logo.getbbox()
        self.rest = without(logo, pip_mask, f_mask)
        self.f = gold_f(logo, f_mask)
        self.pip = lit_pip(logo, pip_mask)

    def parts(self, w: int, h: int, logo_px: float) -> tuple[Image.Image, Image.Image, Image.Image, Image.Image]:
        """(backdrop, glow, white logo and gold F, pip) on a w x h canvas, the logo's longest side logo_px, centred."""
        scale = logo_px / max(self.box[2] - self.box[0], self.box[3] - self.box[1])

        def place(img: Image.Image) -> Image.Image:
            img = img.crop(self.box)
            img = img.resize((max(1, round(img.width * scale)), max(1, round(img.height * scale))), Image.LANCZOS)
            canvas = Image.new("RGBA", (w, h), (0, 0, 0, 0))
            canvas.alpha_composite(img, ((w - img.width) // 2, (h - img.height) // 2))
            return canvas

        k = logo_px / GLOW_REF
        middle = place(self.rest)
        middle.alpha_composite(place(self.f))
        pip = place(self.pip)
        halo = glow(pip, 60 * k, 1.1)                  # wide soft bloom
        halo.alpha_composite(glow(pip, 18 * k, 1.6))   # tighter glow hugging the pip
        return backdrop(w, h), halo, middle, pip

    def layers(self, w: int, h: int, logo_px: float) -> tuple[Image.Image, Image.Image, Image.Image]:
        """tvOS parallax layers (back, middle, front): the glow travels with the pip in the front layer."""
        back, halo, middle, pip = self.parts(w, h, logo_px)
        halo.alpha_composite(pip)
        return back, middle, halo

    def flat(self, w: int, h: int, logo_px: float) -> Image.Image:
        """One image: the glow sits under the white segments beside the pip, as on the approved icon."""
        back, halo, middle, pip = self.parts(w, h, logo_px)
        for layer in (halo, middle, pip):
            back.alpha_composite(layer)
        return back


def macos_shape(square: Image.Image) -> Image.Image:
    """The macOS icon grid: an 824 px rounded square centred on 1024, with a soft drop shadow."""
    body, radius = 824, 185
    inset = (SIZE - body) // 2
    mask = Image.new("L", (SIZE, SIZE), 0)
    ImageDraw.Draw(mask).rounded_rectangle((inset, inset, inset + body - 1, inset + body - 1), radius, fill=255)
    art = square.resize((body, body), Image.LANCZOS)
    tile = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    tile.paste(art, (inset, inset))
    tile.putalpha(ImageChops.multiply(tile.getchannel("A"), mask))

    shadow = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    shadow.putalpha(mask.point(lambda v: v * 0.45).filter(ImageFilter.GaussianBlur(14)))
    out = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
    out.alpha_composite(shadow, (0, 10))
    out.alpha_composite(tile)
    return out


def write_icns(base: Image.Image, out: Path) -> None:
    if not shutil.which("iconutil"):
        print("make_icon: no iconutil (not macOS) - skipping the .icns", file=sys.stderr)
        return
    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "FuzionFrenzy.iconset"
        iconset.mkdir()
        for pt in (16, 32, 128, 256, 512):
            base.resize((pt, pt), Image.LANCZOS).save(iconset / f"icon_{pt}x{pt}.png")
            base.resize((pt * 2, pt * 2), Image.LANCZOS).save(iconset / f"icon_{pt}x{pt}@2x.png")
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(out)], check=True)


def contents(path: Path, data: dict) -> None:
    path.mkdir(parents=True, exist_ok=True)
    data["info"] = {"author": "xcode", "version": 1}
    (path / "Contents.json").write_text(json.dumps(data, indent=2) + "\n")


def write_tvos(logo: Logo, xcassets: Path) -> None:
    """The tvOS asset catalog: the layered App Icon stacks and the Top Shelf images."""
    shutil.rmtree(xcassets, ignore_errors=True)
    contents(xcassets, {})
    brand = xcassets / "App Icon & Top Shelf Image.brandassets"
    contents(brand, {"assets": [
        {"filename": "App Icon - App Store.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "1280x768"},
        {"filename": "App Icon.imagestack", "idiom": "tv", "role": "primary-app-icon", "size": "400x240"},
        {"filename": "Top Shelf Image Wide.imageset", "idiom": "tv", "role": "top-shelf-image-wide", "size": "2320x720"},
        {"filename": "Top Shelf Image.imageset", "idiom": "tv", "role": "top-shelf-image", "size": "1920x720"},
    ]})

    def stack(name: str, scales: dict[str, tuple[int, int]]) -> None:
        # the logo fills 72% of the icon's height: the focus zoom and parallax crop the edges
        names = ("Back", "Middle", "Front")
        per_scale = {s: logo.layers(w, h, h * 0.72) for s, (w, h) in scales.items()}
        root = brand / f"{name}.imagestack"
        contents(root, {"layers": [{"filename": f"{n}.imagestacklayer"} for n in reversed(names)]})
        for i, layer in enumerate(names):
            images = []
            imageset = root / f"{layer}.imagestacklayer" / "Content.imageset"
            for s, imgs in per_scale.items():
                fn = f"{layer.lower()}{'' if s == '1x' else '@' + s}.png"
                imageset.mkdir(parents=True, exist_ok=True)
                imgs[i].save(imageset / fn)
                images.append({"filename": fn, "idiom": "tv", "scale": s})
            contents(root / f"{layer}.imagestacklayer", {})
            contents(imageset, {"images": images})

    stack("App Icon", {"1x": (400, 240), "2x": (800, 480)})
    stack("App Icon - App Store", {"1x": (1280, 768)})

    for name, (w, h) in (("Top Shelf Image", (1920, 720)), ("Top Shelf Image Wide", (2320, 720))):
        imageset = brand / f"{name}.imageset"
        images = []
        for s, k in (("1x", 1), ("2x", 2)):
            fn = f"topshelf{'-wide' if 'Wide' in name else ''}{'' if k == 1 else '@2x'}.png"
            imageset.mkdir(parents=True, exist_ok=True)
            logo.flat(w * k, h * k, h * k * 0.62).convert("RGB").save(imageset / fn)
            images.append({"filename": fn, "idiom": "tv", "scale": s})
        contents(imageset, {"images": images})


def main() -> int:
    if len(sys.argv) > 2 or (len(sys.argv) == 2 and sys.argv[1] in ("-h", "--help")):
        print(__doc__.strip(), file=sys.stderr)
        return 2
    src = Path(sys.argv[1]) if len(sys.argv) == 2 else ICONS / "source-logo.png"
    logo = Logo(src)
    ICONS.mkdir(exist_ok=True)

    base = macos_shape(logo.flat(SIZE, SIZE, SIZE * 0.74))
    base.save(ROOT / "icon-1024.png")
    write_icns(base, ICONS / "FuzionFrenzy.icns")
    base.save(ICONS / "FuzionFrenzy.ico", sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (256, 256)])
    base.resize((256, 256), Image.LANCZOS).save(ICONS / "FuzionFrenzy-256.png")
    write_tvos(logo, ICONS / "tvos" / "Assets.xcassets")
    print(f"make_icon: wrote icon-1024.png and the platform icons in {ICONS.relative_to(ROOT)}/")
    return 0


if __name__ == "__main__":
    sys.exit(main())
