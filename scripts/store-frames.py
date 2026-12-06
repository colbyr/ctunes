#!/usr/bin/env python3
"""Frame the App Store screenshots: a headline over a capture in a device bezel.

Reads the bare simulator captures, lays each out as the mocks do (dark
ground, headline, the device under it filling the width and running off
the bottom edge) and renders the page with headless Chrome at the store's
pixel size:

    scripts/store-frames.py                 # every slide → build/store-frames/
    scripts/store-frames.py iphone-pro      # one set
    scripts/store-frames.py --out app-store-listing

A slide whose capture is missing renders with an empty device naming the
screen it wants, so the set can still be read through. The CarPlay slide
also draws the car's screen (raw/carplay/, shared by every set) in a frame
of its own in front of the device.

Needs Google Chrome and a network connection the first time (the headline
is Inter, from Google Fonts). The capture is resized to its exact pixel size
with sips before Chrome sees it, and placed on whole device pixels, so the
screen is resampled once.
"""

from __future__ import annotations

import argparse
import html
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RAW = ROOT / "app-store-listing" / "raw"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

GROUND = "#15120E"


@dataclass(frozen=True)
class Layout:
    """One artboard of the mocks, in points, and the device drawn on it."""

    canvas: tuple[int, int]
    scale: int  # device pixels per point: canvas × scale is the store's size
    pad: tuple[int, int]  # top, sides; the device runs off the bottom
    header: int  # the headline block's fixed height
    gap: int
    h1: int
    sub: int
    pill: tuple[int, int, int] | None  # font size, vertical and horizontal padding
    align: str  # "left" or "center"
    bezel: int  # the frame around the screen, in the artboard's points
    # The device, in its own points. `radii` are the screen's corners
    # clockwise from the top left: the circle that meets each corner of the
    # simulator's framebuffer mask on the diagonal (the masks are continuous
    # curves, a point or so off a circle, which the bezel hides).
    screen: tuple[int, int]
    radii: tuple[float, float, float, float]
    # What the hardware cuts out of the screen, as x, y, width, height: a
    # screenshot leaves these out, though the panel shows them. Measured
    # off a frame of `simctl io recordVideo`, which does carry them.
    cutouts: tuple[tuple[float, float, float, float], ...] = ()
    # A car's screen in front of the device: its frame's width and the air
    # under it. Two go side by side. `car_left` is the frame's left edge,
    # centred without one.
    car: tuple[int, int] = (0, 0)
    car_left: int | None = None


IPHONE = Layout(
    canvas=(402, 874), scale=3, pad=(52, 32), header=180, gap=28,
    h1=34, sub=17, pill=(14, 8, 14), align="left", bezel=9,
    screen=(402, 874), radii=(62.6,) * 4,
    cutouts=((153.67, 14, 94.67, 36.67),),  # the Dynamic Island
    car=(370, 28),
)
IPAD = Layout(
    canvas=(1032, 1376), scale=2, pad=(96, 88), header=250, gap=48,
    h1=68, sub=30, pill=(24, 12, 24), align="center", bezel=16,
    screen=(1032, 1376), radii=(30.7,) * 4,
    car=(432, 72),  # two of them, each screen at the 800 pixels it was taken at
)
# The Duo closed: the outer display, hinge on the left, so those two corners
# are nearly square.
DUO = Layout(
    canvas=(466, 678), scale=3, pad=(40, 32), header=118, gap=24,
    h1=32, sub=16, pill=None, align="left", bezel=9,
    screen=(466, 678), radii=(6.8, 58, 58, 6.8),
    cutouts=((399.67, 29.33, 37, 37),),  # the front camera, heading the strip
    # As wide as leaves the cover whole above it, and clear of the strip.
    car=(300, 24), car_left=32,
)
# The Duo open on its side: the inner display, which shows no cutout.
DUO_OPEN = Layout(
    canvas=(951, 669), scale=3, pad=(40, 48), header=104, gap=24,
    h1=40, sub=17, pill=(15, 8, 16), align="center", bezel=11,
    screen=(951, 669), radii=(52.9,) * 4,
)


@dataclass(frozen=True)
class Slide:
    name: str  # the output file, without its extension
    headline: str  # HTML; <em> is the amber
    capture: str  # the file under raw/<set>/, without its extension
    wants: str  # what the mock asks the capture to show
    sub: str | None = None
    pills: tuple[str, ...] = ()
    layout: Layout | None = None  # overrides the set's
    # Draw the whole device, smaller, instead of letting it run off the
    # bottom: for a screen whose point is at its foot.
    whole: bool = False
    # The car's screens to stand in front of the device, from raw/carplay/.
    cars: tuple[str, ...] = ()


PILLS = ("CarPlay", "Offline", "Mixes", "Pay once")
MUSIC_PLAYER = "A music player for your <em>Plex</em> library"


def slides(home: Slide, cars: tuple[str, ...] = ("now playing",)) -> list[Slide]:
    return [
        home,
        Slide(
            "02 mixes", "Load up a few albums and <em>hit shuffle</em>",
            "mix builder",
            "Mixes: albums selected, with the Mix Albums and Shuffle bar showing",
            sub="Pin your favorite mixes to the home screen",
        ),
        Slide(
            "03 listeners", "A library that adjusts to <em>who’s listening</em>",
            "home with listeners",
            "Home screen with two listeners on and some albums hidden",
            sub="Only the music that suits everyone listening",
        ),
        Slide(
            "04 carplay and offline", "<em>CarPlay</em> and offline downloads",
            "album downloaded", "CarPlay beside a downloaded album",
            sub="Download albums, playlists and favorites for the drive",
            cars=cars,
        ),
        Slide(
            "05 free to play", "Free to play. <em>Pay once</em> for the rest.",
            "now playing", "Now playing",
            sub="No subscription, no ads, no tracking",
        ),
    ]


SETS: dict[str, tuple[Layout, list[Slide]]] = {
    "iphone-pro": (IPHONE, slides(Slide(
        "01 music player", MUSIC_PLAYER, "home", "Home screen", pills=PILLS))),
    # The one artboard with room for two car screens at their own size.
    "ipad": (IPAD, slides(Slide(
        "01 music player", MUSIC_PLAYER, "home", "Home screen", pills=PILLS),
        cars=("mixes", "now playing"))),
    "iphone-duo": (DUO, slides(Slide(
        "01 music player", MUSIC_PLAYER, "open",
        "Open state, landscape: now playing beside the library",
        pills=PILLS, layout=DUO_OPEN))),
}


def snap(value: float, scale: int) -> float:
    """A length in points that is a whole number of device pixels."""
    return round(value * scale) / scale


def css_px(value: float) -> str:
    return f"{value:.4f}".rstrip("0").rstrip(".") + "px"


def device_html(layout: Layout, slide: Slide, capture: Path | None, work: Path) -> str:
    """The device from the headline down: its top edge, the screen filling
    the width between the bezels, the rest off the bottom of the artboard."""
    width, _ = layout.canvas
    top, side = layout.pad
    k = layout.scale
    screen_w, screen_h = layout.screen

    bezel = layout.bezel
    y = top + layout.header + layout.gap + bezel
    w = width - 2 * (side + bezel)
    if slide.whole:
        # As wide as leaves the foot of the device the side margin's air.
        room = layout.canvas[1] - y - bezel - side
        w = min(w, room * screen_w / screen_h)
    fit = w / screen_w
    # Whole pixels, so the capture is resampled once, by sips.
    pixel_w, pixel_h = round(w * k), round(screen_h * fit * k)
    w, h = pixel_w / k, pixel_h / k
    x = snap((width - w) / 2, k)

    def corners(grow: float) -> str:
        return " ".join(css_px(r * fit + grow) for r in layout.radii)

    def box(grow: float) -> str:
        return (f"left:{css_px(x - grow)};top:{css_px(y - grow)};"
                f"width:{css_px(w + 2 * grow)};height:{css_px(h + 2 * grow)};"
                f"border-radius:{corners(grow)}")

    if capture:
        resized = work / f"{capture.parent.name}-{capture.stem}.png"
        subprocess.run(
            ["sips", "-z", str(pixel_h), str(pixel_w), str(capture), "--out", str(resized)],
            check=True, capture_output=True,
        )
        screen = f'<img class="screen" src="{resized.as_uri()}" style="{box(0)}">'
    else:
        screen = f"""<div class="screen empty" style="{box(0)}">
<p style="font-size:{layout.sub - 1}px;font-weight:700;color:#E6DFD2">[{html.escape(slide.wants)}]</p>
<p style="font-size:{layout.sub - 3}px;font-weight:500;color:#BDB5A6">no capture yet: raw/…/{html.escape(slide.capture)}.png</p>
</div>"""

    cutouts = "".join(
        f'<div class="cutout" style="left:{css_px(x + cx * fit)};top:{css_px(y + cy * fit)};'
        f'width:{css_px(cw * fit)};height:{css_px(ch * fit)}"></div>'
        for cx, cy, cw, ch in (layout.cutouts if capture else ())
    )
    return f'<div class="bezel" style="{box(bezel)}"></div>\n{screen}\n{cutouts}\n'


def pixel_size(image: Path) -> tuple[int, int]:
    words = subprocess.run(
        ["sips", "-g", "pixelWidth", "-g", "pixelHeight", str(image)],
        check=True, capture_output=True, text=True,
    ).stdout.split()
    return int(words[words.index("pixelWidth:") + 1]), int(words[words.index("pixelHeight:") + 1])


def cars_html(layout: Layout, cars: list[Path], work: Path) -> str:
    """The car's screens in a row across the foot of the artboard, over the
    device, each in a frame the weight of the device's."""
    if not cars:
        return ""
    width, height = layout.canvas
    k = layout.scale
    outer, foot = layout.car
    bezel = layout.bezel
    gap = layout.gap / 2
    left = layout.car_left
    if left is None:
        left = (width - len(cars) * outer - (len(cars) - 1) * gap) / 2
    parts = []
    for index, car in enumerate(cars):
        source_w, source_h = pixel_size(car)
        pixel_w = round((outer - 2 * bezel) * k)
        pixel_h = round(pixel_w * source_h / source_w)
        w, h = pixel_w / k, pixel_h / k
        x = snap(left + index * (outer + gap) + bezel, k)
        y = snap(height - foot - bezel - h, k)
        resized = work / f"car-{car.stem}-{pixel_w}.png"
        subprocess.run(
            ["sips", "-z", str(pixel_h), str(pixel_w), str(car), "--out", str(resized)],
            check=True, capture_output=True,
        )
        radius = bezel * 1.5
        parts.append(
            f'<div class="bezel car" style="left:{css_px(x - bezel)};top:{css_px(y - bezel)};'
            f'width:{css_px(w + 2 * bezel)};height:{css_px(h + 2 * bezel)};'
            f'border-radius:{css_px(radius + bezel)}"></div>\n'
            f'<img class="screen" src="{resized.as_uri()}" style="left:{css_px(x)};top:{css_px(y)};'
            f'width:{css_px(w)};height:{css_px(h)};border-radius:{css_px(radius)}">\n'
        )
    return "".join(parts)


def page(layout: Layout, slide: Slide, capture: Path | None, cars: list[Path], work: Path) -> str:
    width, height = layout.canvas
    top, side = layout.pad
    flex = "flex-start" if layout.align == "left" else "center"

    under = ""
    if slide.pills and layout.pill:
        size, pad_y, pad_x = layout.pill
        spans = "".join(
            f'<span style="padding:{pad_y}px {pad_x}px;font-size:{size}px">{html.escape(p)}</span>'
            for p in slide.pills
        )
        under = f'<div class="pills">{spans}</div>'
    elif slide.sub:
        under = f'<p class="sub">{html.escape(slide.sub)}</p>'

    return f"""<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;700;800&display=block">
<style>
html, body {{ margin: 0; background: {GROUND}; }}
.canvas {{ position: relative; width: {width}px; height: {height}px; box-sizing: border-box;
  padding: {top}px {side}px 0; background: {GROUND};
  font-family: Inter, system-ui, sans-serif; overflow: hidden; }}
.head {{ height: {layout.header}px; display: flex; flex-direction: column;
  align-items: {flex}; text-align: {layout.align}; gap: 12px; }}
h1 {{ margin: 0; font-size: {layout.h1}px; line-height: 1.08; font-weight: 800;
  letter-spacing: -0.02em; color: #FAF7F0; }}
h1 em {{ font-style: normal; color: #EDB84A; }}
.sub {{ margin: 0; font-size: {layout.sub}px; line-height: 1.35; font-weight: 500; color: #BDB5A6; }}
.pills {{ display: flex; flex-wrap: wrap; gap: 8px; justify-content: {flex}; margin-top: 4px; }}
.pills span {{ border-radius: 999px; border: 1px solid #4A4338; font-weight: 500; color: #E6DFD2; }}
.bezel, .screen, .cutout {{ position: absolute; display: block; box-sizing: border-box; }}
.bezel {{ background: #2E2A25;
  box-shadow: 0 0 0 1px #4A4338, 0 -12px 60px rgba(0, 0, 0, 0.5); }}
.bezel.car {{ box-shadow: 0 0 0 1px #4A4338, 0 8px 60px rgba(0, 0, 0, 0.6); }}
.screen.empty {{ background: #211D18; display: flex; flex-direction: column; align-items: center;
  gap: 10px; padding: {height * 0.2:.0f}px 32px 0; text-align: center; }}
.screen.empty p {{ margin: 0; line-height: 1.4; }}
.cutout {{ background: #000; border-radius: 999px; }}
</style></head>
<body><div class="canvas">
<div class="head"><h1>{slide.headline}</h1>{under}</div>
{device_html(layout, slide, capture, work)}
{cars_html(layout, cars, work)}
</div></body></html>
"""


def render(layout: Layout, source: Path, out: Path, work: Path) -> None:
    width, height = layout.canvas
    subprocess.run(
        [
            CHROME, "--headless=new", "--hide-scrollbars", "--no-first-run",
            f"--user-data-dir={work / 'chrome'}",
            f"--force-device-scale-factor={layout.scale}",
            f"--window-size={width},{height}",
            "--virtual-time-budget=10000",
            f"--screenshot={out}",
            source.as_uri(),
        ],
        check=True, capture_output=True,
    )
    got = pixel_size(out)
    want = (width * layout.scale, height * layout.scale)
    if got != want:
        sys.exit(f"{out}: rendered {got[0]}×{got[1]}, the store wants {want[0]}×{want[1]}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("sets", nargs="*", choices=[*SETS, []], help="default: all")
    parser.add_argument("--raw", type=Path, default=RAW, help="the bare captures")
    parser.add_argument("--out", type=Path, default=ROOT / "build" / "store-frames")
    args = parser.parse_args()

    missing = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for name in args.sets or SETS:
            set_layout, set_slides = SETS[name]
            (args.out / name).mkdir(parents=True, exist_ok=True)
            for slide in set_slides:
                layout = slide.layout or set_layout
                capture = args.raw / name / f"{slide.capture}.png"
                if not capture.exists():
                    missing.append(capture)
                    capture = None
                cars = [args.raw / "carplay" / f"{car}.png" for car in slide.cars]
                missing += [car for car in cars if not car.exists()]
                cars = [car for car in cars if car.exists()]
                source = work / f"{name}-{slide.name}.html"
                source.write_text(page(layout, slide, capture, cars, work))
                out = args.out / name / f"{slide.name}.png"
                render(layout, source, out, work)
                print(out.relative_to(ROOT) if out.is_relative_to(ROOT) else out)

    for capture in missing:
        print(f"no capture: {capture}", file=sys.stderr)


if __name__ == "__main__":
    main()
