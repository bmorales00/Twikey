"""Renders the README's screenshots into docs/images/: every style, the themes
strip and the CRT pair, from ZSA's stock Moonlander layout in the default
`keyboard` theme, over a gradient backdrop.

    python3 tools/screenshots.py

Run from the repository's root. It builds the parity renderer
(`zig build parity-tool`), fetches the stock layout from Oryx into
parity/data/ if it isn't there, and needs Pillow and numpy.
"""
import copy
import json
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parent.parent
STOCK = ROOT / "parity/data/moonlander-stock.json"
OUT = ROOT / "docs/images"
STYLES = ["classic", "outline", "flat", "labels", "neon", "neon2", "terminal", "blueprint", "keycap",
          "dots", "arcade", "retro", "glass", "chiclet", "aurora", "soft", "grimoire", "overdrive", "liquid",
          "darknessflame", "eclipse"]
THEMES = ["keyboard", "nord", "dracula", "gruvbox", "grimoire", "overdrive", "darknessflame", "eclipse"]
FILTERS = ["crt", "crt-ingame", "glow", "halftone", "manga", "foil", "glitch"]
# Twikey's own colours, for those a theme leaves out (src/theme.zig).
DEFAULTS = {"background": "#101010", "foreground": "#cccccc", "black": "#000000", "dim": "#444444",
            "red": "#d70000", "green": "#789978", "yellow": "#abab77", "blue": "#7788aa",
            "magenta": "#ffaa88", "cyan": "#708090"}


def fetch_stock():
    """ZSA's stock Moonlander layout, as Keymapp's getLayout query returns it."""
    query = ('query { layout(hashId: "default", geometry: "moonlander", revisionId: "latest") '
             '{ hashId title geometry revision { hashId model layers { title position color keys } } } }')
    request = urllib.request.Request("https://oryx.zsa.io/graphql", json.dumps({"query": query}).encode(),
                                     {"Content-Type": "application/json"})
    with urllib.request.urlopen(request, timeout=30) as response:
        STOCK.write_text(json.dumps(json.load(response)["data"]["layout"]))


def theme(name):
    """A built-in theme's colours, and whether it shows Oryx key colours."""
    colours, oryx = dict(DEFAULTS), False
    for line in (ROOT / "src/themes" / name).read_text().splitlines():
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, value = (part.strip() for part in line.split("=", 1))
        if key == "key_colors":
            oryx = value == "oryx"
        else:
            colours[key] = value
    return colours, oryx


def scenarios():
    """The frames to render, built on the first parity scenario (W, A, Space
    and Tab held, Shift down, a key fading)."""
    base = json.loads((ROOT / "parity/scenarios.json").read_text())[0]
    frames = []

    def frame(name, style, theme_name, filter="none"):
        colours, oryx = theme(theme_name)
        scenario = copy.deepcopy(base)
        scenario.update(name=name, layout="moonlander-stock", style=style, filter=filter, theme_colors=colours,
                        oryx_colors=oryx, status="PHYSICAL · Layer 0", lever="1.0" if style == "arcade" else "0.0",
                        symbols=True)
        if style == "neon2":
            # Caught mid-ripple: rings spreading from two of the held keys.
            held = scenario["physical"]
            scenario["ripples"] = [{"key": held[0], "ago": 160}, {"key": held[1], "ago": 330}]
        if style == "darknessflame":
            scenario["flicker"] = "1.3"  # one of the flames' drawings
        if filter == "glitch":
            scenario["burst"] = ["0.8", 5]  # caught just after a press
        frames.append(scenario)

    for style in STYLES:
        frame(style, style, style if style in ("grimoire", "overdrive", "darknessflame", "eclipse") else "keyboard")
    for theme_name in THEMES:
        frame(f"theme-{theme_name}", "classic", theme_name)
    for name in FILTERS:
        frame(f"filter-{name}", "classic", "keyboard", filter=name)
    return frames


def backdrop(width, height):
    """A desktop-like wallpaper: a soft diagonal blue-violet gradient."""
    y, x = np.mgrid[0:height, 0:width]
    t = (x / width * 0.6 + y / height * 0.4)[..., None]
    start, end = np.array([36, 44, 72]), np.array([86, 58, 110])
    return Image.fromarray((start + (end - start) * t).astype("uint8")).convert("RGBA")


def save(image, path):
    # 256-colour PNGs: a fraction of the size, and the overlay's flat colours
    # survive it.
    image.quantize(colors=256, method=Image.Quantize.MEDIANCUT, dither=Image.Dither.NONE).save(path, optimize=True)


def main():
    subprocess.run(["zig", "build", "parity-tool"], cwd=ROOT, check=True)
    if not STOCK.exists():
        fetch_stock()
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        (work / "data").symlink_to(ROOT / "parity/data")
        (work / "scenarios.json").write_text(json.dumps(scenarios()))
        # The renderer reports every frame as different (there are no
        # references to compare with), so its exit status means nothing here.
        subprocess.run([ROOT / "zig-out/bin/parity", work], capture_output=True)

        def shot(name, size):
            frame = Image.open(work / "output" / f"{name}.png").convert("RGBA")
            image = backdrop(*frame.size)
            image.alpha_composite(frame)
            return image.convert("RGB").resize(size, Image.LANCZOS)

        OUT.mkdir(parents=True, exist_ok=True)
        for style in STYLES:
            save(shot(style, (720, 360)), OUT / f"style-{style}.png")
        strip = Image.new("RGB", (480 * len(THEMES), 240))
        for index, theme_name in enumerate(THEMES):
            strip.paste(shot(f"theme-{theme_name}", (480, 240)), (480 * index, 0))
        # In full colour: 256 are too few for every theme's own.
        strip.save(OUT / "themes.png", optimize=True)
        for name in FILTERS:
            save(shot(f"filter-{name}", (720, 360)), OUT / f"filter-{name}.png")
    print(f"wrote {OUT.relative_to(ROOT)}/")


if __name__ == "__main__":
    sys.exit(main())
