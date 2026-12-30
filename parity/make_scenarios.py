"""Writes scenarios.json: the frames the pixel-parity check renders and
compares with the reference images (see README.md).

Every value is an integer or a string, never a JSON float: JSON float parsing
may differ in the last bit between languages, which could move an antialiased
pixel. Decimals (opacities) are strings parsed by each language's correctly
rounded parser; times are whole milliseconds relative to one starting instant.

Run from this folder: python3 make_scenarios.py
"""

import json

STYLES = ["classic", "outline", "flat", "labels", "neon", "neon2", "terminal", "blueprint", "keycap",
          "dots", "arcade", "retro", "ghost", "glass", "chiclet", "aurora", "soft", "grimoire", "overdrive", "liquid",
          "darknessflame", "eclipse"]

# Theme colours as Ghostty writes them; "builtin" is the overlay's own default.
THEMES = {
    "dark": {  # the user's Ghostty theme (harness-solitude)
        "background": "#101315", "foreground": "#cacccc", "black": "#101315",
        "red": "#565d60", "green": "#9fa5a9", "yellow": "#d9dbdc", "blue": "#798186",
        "magenta": "#aeaeae", "cyan": "#707070", "dim": "#4b4e55",
    },
    "light": {  # Solarized Light
        "background": "#fdf6e3", "foreground": "#657b83", "black": "#073642",
        "red": "#dc322f", "green": "#859900", "yellow": "#b58900", "blue": "#268bd2",
        "magenta": "#d33682", "cyan": "#2aa198", "dim": "#002b36",
    },
    "grimoire": {  # src/themes/grimoire, when these were made
        "background": "#0a1424", "foreground": "#ead9b5", "black": "#060d1a", "red": "#dc5560", "green": "#6fae5c",
        "yellow": "#c9973f", "blue": "#6f93e8", "magenta": "#b0527c", "cyan": "#dc5560", "dim": "#4a3b52",
    },
    "overdrive": {  # src/themes/overdrive, when these were made
        "background": "#140b0b", "foreground": "#ece6dc", "black": "#050404", "red": "#e3203c", "green": "#5fbf4a",
        "yellow": "#f0a02c", "blue": "#2f86f0", "magenta": "#d8237a", "cyan": "#e3203c", "dim": "#5b5250",
    },
    "darknessflame": {  # src/themes/darknessflame, when these were made
        "background": "#15131c", "foreground": "#e4e2dc", "black": "#0d0c11", "red": "#d2496b", "green": "#6fa58c",
        "yellow": "#cdb27a", "blue": "#8c9ae8", "magenta": "#b678d8", "cyan": "#b046ff", "dim": "#75689a",
    },
    "eclipse": {  # src/themes/eclipse, when these were made
        "background": "#171315", "foreground": "#ebe4d4", "black": "#0b090a", "red": "#a5705c", "green": "#83937a",
        "yellow": "#bfa36f", "blue": "#8193a8", "magenta": "#98809a", "cyan": "#f64134", "dim": "#6d655f",
    },
    "builtin": "builtin",
}

# Per board: keys held (a letter, the A key and a thumb key per half) and one
# key released 60 ms ago, still fading.
KEYS = {
    "moonlander": {"held": [9, 15, 33, 70], "released": 20},
    "voyager": {"held": [8, 13, 25, 50], "released": 17},
    "ergodox-ez": {"held": [9, 15, 35, 74], "released": 19},
}
# "ghost" stands for ghost mode over classic.
def look(style):
    return {"style": "classic", "ghost": "original"} if style == "ghost" else {"style": style}


LEFT_SHIFT = 42  # evdev KEY_LEFTSHIFT, lights the SHIFT chip in the header


def scenario(name, board, **overrides):
    keys = KEYS[board]
    base = {
        "name": name,
        "layout": board,  # data/<layout>.json, or placeholder-<board>
        "theme": "dark",
        "panel_opacity": "0.25",
        "oryx_colors": False,
        "style": "classic",
        "filter": "none",
        "view": "full",
        "size": [1200, 600],
        "layer": 0,
        "show_header": True,
        "status": "PHYSICAL · Main 0",
        "physical": keys["held"],  # None: highlight by output codes instead
        "output_codes": {str(LEFT_SHIFT): 1},
        "released_keys": {str(keys["released"]): 60},  # index: ms ago
        "released_codes": {},
        "linger_ms": 150,
        "lever": "1.0",
        "history": None,
        "fighter": None,
    }
    base.update(overrides)
    base["theme_colors"] = THEMES[base["theme"]]
    return base


scenarios = []
add = scenarios.append

# Every board, style and CRT setting, full view.
for board in KEYS:
    for style in STYLES:
        for crt in (False, True):
            add(scenario(f"{board}-{style}{'-crt' if crt else ''}", board, **look(style),
                         filter="crt" if crt else "none"))

# The other filters, over a filled style, ghost mode, and a
# split half; glitch at its press and settling.
for name in ("crt-ingame", "glow", "halftone", "manga", "foil"):
    for style in ("classic", "ghost", "neon"):
        add(scenario(f"moonlander-{style}-{name}", "moonlander", **look(style), filter=name))
    add(scenario(f"moonlander-classic-{name}-left", "moonlander", filter=name, view="left", size=[600, 600]))
for amount, seed in (("1.0", 1), ("0.4", 2)):
    add(scenario(f"moonlander-classic-glitch-{amount.replace('.', '')}", "moonlander", filter="glitch",
                 burst=[amount, seed]))
add(scenario("moonlander-classic-glitch-idle", "moonlander", filter="glitch"))

# Split halves, square windows.
for board in KEYS:
    for style in ("classic", "ghost", "arcade"):
        for view in ("left", "right"):
            add(scenario(f"{board}-{style}-{view}", board, **look(style), view=view, size=[600, 600]))

# Other layers: inherited keys drawn faded, the layer dot.
for layer in (1, 2, 3):
    add(scenario(f"moonlander-layer{layer}", "moonlander", layer=layer,
                 status=f"PHYSICAL · Layer {layer}"))
add(scenario("voyager-layer1", "voyager", layer=1, style="glass"))
add(scenario("ergodox-ez-layer2-crt", "ergodox-ez", layer=2, filter="crt"))

# No header.
for board in KEYS:
    add(scenario(f"{board}-no-header", board, show_header=False))

# Other themes, and Oryx colours as set.
for theme in ("light", "builtin"):
    for board in KEYS:
        for style in ("classic", "keycap", "neon", "glass"):
            add(scenario(f"{board}-{style}-{theme}", board, style=style, theme=theme))
for style in ("classic", "neon", "chiclet"):
    add(scenario(f"moonlander-{style}-oryx-colors", "moonlander", style=style, oryx_colors=True))

# Panel opacity extremes.
add(scenario("moonlander-panel0", "moonlander", panel_opacity="0"))
add(scenario("moonlander-panel1", "moonlander", panel_opacity="1"))

# Highlights from output codes (no physical reports): A held, B fading.
add(scenario("moonlander-by-codes", "moonlander", physical=None,
             output_codes={"30": 1, str(LEFT_SHIFT): 1}, released_keys={}, released_codes={"48": 80}))

# Window sizes: the default, the user's, double for HiDPI, and a wide one.
for w, h in ((780, 390), (600, 300), (1560, 780), (1400, 400)):
    add(scenario(f"moonlander-{w}x{h}", "moonlander", size=[w, h]))

# Blank keys before Keymapp has cached a layout.
for board in KEYS:
    add(scenario(f"placeholder-{board}", board, layout=f"placeholder-{board}",
                 physical=[], released_keys={}, status="PHYSICAL · No layout 0"))

# Key history: settled, sliding in, fading, at the top and bottom.
typed = [{"label": label, "glow": glow, "at": at} for label, glow, at in (
    ("H", None, -900), ("e", None, -800), ("l", None, -700), ("l", None, -650),
    ("o", "#ff3030", -500), ("Ctrl+B", "#30ff30", -300), ("-", None, -120), ("Space", None, -40),
)]
for when, ms in (("settled", 0), ("sliding", 30), ("fading", 2900)):
    add(scenario(f"moonlander-history-top-{when}", "moonlander",
                 history={"position": "top", "linger_ms": 3000, "typed": typed, "draw_at": ms}))
add(scenario("voyager-history-bottom", "voyager", **look("ghost"),
             history={"position": "bottom", "linger_ms": 3000, "typed": typed, "draw_at": 0}))
add(scenario("ergodox-ez-history-bottom-crt", "ergodox-ez", filter="crt",
             history={"position": "bottom", "linger_ms": 3000, "typed": typed, "draw_at": 0}))
add(scenario("moonlander-history-split", "moonlander", view="left", size=[600, 600],
             history={"position": "top", "linger_ms": 3000, "typed": typed, "draw_at": 0}))

# The arcade lever popping up.
add(scenario("moonlander-arcade-lever-half", "moonlander", style="arcade", lever="0.5"))
add(scenario("moonlander-arcade-lever-hidden", "moonlander", style="arcade", lever="0"))

# The fighter (local sprites; robert). Events replay Fighter calls at ms
# offsets from loading, and both harnesses also call update every 20 ms up to
# draw_at (events at the same millisecond first), as the app's animation tick
# does. Frames are drawn mid-frame (FRAME is 100 ms).
def fighter(events, draw_at, palette="theme"):
    return {"character": "robert", "palette": palette, "events": events, "draw_at": draw_at}

# Each keypress is an input then a press, as the app makes them.
taps = [{"at": 1000 + i * 90, "call": call} for i in range(8) for call in ("input", "press")]
add(scenario("moonlander-fighter-idle", "moonlander", style="arcade",
             fighter=fighter([], 350)))
add(scenario("moonlander-fighter-idle-default-palette", "moonlander", style="arcade",
             fighter=fighter([], 350, palette="default")))
add(scenario("moonlander-fighter-walk", "moonlander", style="arcade",
             fighter=fighter([{"at": 1000, "call": "direction", "dir": 6}], 1250)))
add(scenario("moonlander-fighter-attack", "moonlander", style="arcade",
             fighter=fighter(taps, 1750)))
add(scenario("moonlander-fighter-hit", "moonlander", style="arcade",
             fighter=fighter([{"at": 5000, "call": "hit"}], 5150)))
add(scenario("voyager-fighter-attack", "voyager", style="arcade",
             fighter=fighter(taps, 1750)))
add(scenario("ergodox-ez-fighter-idle-crt", "ergodox-ez", style="arcade", filter="crt",
             fighter=fighter([], 450)))
add(scenario("moonlander-fighter-split-right", "moonlander", style="arcade", view="right",
             size=[600, 600], fighter=fighter([], 350)))

# Symbols (key_symbols): keys like Backspace drawn as icons, on the board
# and in the key history.
for board in KEYS:
    add(scenario(f"{board}-symbols", board, symbols=True))
add(scenario("moonlander-symbols-retro", "moonlander", style="retro", symbols=True))
# The keypad's + - * / on the personal layout's Num layer, + and - held.
add(scenario("moonlander-symbols-keypad", "moonlander", layer=3, symbols=True,
             status="PHYSICAL · Num 3", physical=[44, 51]))
add(scenario("moonlander-symbols-history", "moonlander", symbols=True, history={
    "position": "top", "linger_ms": 3000, "draw_at": 0,
    "typed": [{"label": label, "glow": None, "at": at} for label, at in
              (("⌫", -700), ("⌫", -650), ("🐧+L", -400), ("Ctrl+⌫", -200), ("⏎", -40))]}))

# ghost = "ripple" and neon2: ripples spreading from pressed keys (key index, ms since
# the press).
for board in KEYS:
    held = KEYS[board]["held"]
    add(scenario(f"{board}-ghost-ripple", board, ghost="ripple", symbols=True,
                 ripples=[{"key": held[0], "ago": 120}, {"key": held[1], "ago": 300}]))
add(scenario("moonlander-neon2-ripple", "moonlander", style="neon2", symbols=True,
             ripples=[{"key": KEYS["moonlander"]["held"][0], "ago": 120},
                      {"key": KEYS["moonlander"]["held"][1], "ago": 300}]))

# grimoire, overdrive, liquid, darknessflame and eclipse: in their own themes with a solid panel, and
# in a small split half without one.
for style in ("grimoire", "overdrive", "liquid", "darknessflame", "eclipse"):
    own = style if style in THEMES else "dark"
    add(scenario(f"moonlander-{style}-panel", "moonlander", style=style, theme=own, panel_opacity="0.9", symbols=True))
    for view in ("left", "right"):
        add(scenario(f"moonlander-{style}-small-{view}", "moonlander", style=style, theme=own, panel_opacity="0",
                     show_header=False, view=view, size=[350, 350]))
    add(scenario(f"moonlander-{style}-history", "moonlander", style=style, theme=own, panel_opacity="0.9",
                 history={"position": "top", "linger_ms": 3000, "typed": typed, "draw_at": 0}))
# Released grimoire keys, dying down; in ghost mode their slots go with them.
embers = {"9": 15, "15": 50, "16": 90, "20": 130}
add(scenario("moonlander-grimoire-embers", "moonlander", style="grimoire", theme="grimoire", released_keys=embers, physical=[]))
add(scenario("moonlander-grimoire-embers-ghost", "moonlander", style="grimoire", theme="grimoire", ghost="original",
             released_keys=embers, physical=[]))
# Neighbours pressed together in liquid: melted, just pressed, let go, and
# with no idle glass under them.
for name, extra in (("melted", {}), ("pressing", {"ripples": [{"key": 9, "ago": 40}, {"key": 15, "ago": 90}]}),
                    ("releasing", {"physical": [9], "released_keys": {"15": 60, "16": 60}}), ("ghost", {"ghost": "original"})):
    add(scenario(f"moonlander-liquid-{name}", "moonlander", style="liquid",
                 **{"physical": [9, 15, 16, 70], **extra}))

# darknessflame's flames: another drawing, rising, dying down, with no idle
# keys under them, and filtered in boxes that must hold them whole.
for name, extra in (("later", {"flicker": "7.9"}), ("rising", {"flicker": "2.1", "ripples": [{"key": 9, "ago": 40}, {"key": 70, "ago": 110}]}),
                    ("dying", {"physical": [], "linger_ms": 600, "released_keys": {"9": 60, "15": 250, "33": 400, "70": 540}}),
                    ("ghost", {"ghost": "original"}), ("crt", {"filter": "crt"}), ("glow", {"filter": "glow"})):
    add(scenario(f"moonlander-darknessflame-flames-{name}", "moonlander", style="darknessflame", theme="darknessflame",
                 **{"flicker": "1.3", "symbols": True, **extra}))

# eclipse's bursts: landing, fading, with no idle keys under them, filtered
# in boxes that must hold them whole; the sun in a narrower gap.
for name, extra in (("landing", {"ripples": [{"key": 9, "ago": 20}, {"key": 33, "ago": 70}, {"key": 70, "ago": 120}]}),
                    ("fading", {"physical": [], "linger_ms": 300, "released_keys": {"9": 60, "15": 120, "33": 180, "70": 240}}),
                    ("ghost", {"ghost": "original"}), ("crt", {"filter": "crt"}), ("glow", {"filter": "glow"})):
    add(scenario(f"moonlander-eclipse-burst-{name}", "moonlander", style="eclipse", theme="eclipse",
                 **{"symbols": True, **extra}))
for board in ("voyager", "ergodox-ez"):
    add(scenario(f"{board}-eclipse-layer1", board, style="eclipse", theme="eclipse", layer=1, symbols=True))

# show_layer_name: arriving, up and leaving, in each style with its own way
# and one without; split; around the arcade's lever; and through a filter.
for style in ("classic", "grimoire", "overdrive", "darknessflame"):
    for when, ms in (("arriving", 200), ("up", 900), ("leaving", 1750)):
        add(scenario(f"moonlander-{style}-name-{when}", "moonlander", style=style, layer=1, area=ms,
                     theme=style if style in THEMES else "dark"))
    add(scenario(f"moonlander-{style}-name-split", "moonlander", style=style, layer=1, area=900, view="left", size=[600, 600]))
# eclipse has the name under its sun; split, there is no sun.
add(scenario("moonlander-eclipse-name-split", "moonlander", style="eclipse", theme="eclipse", layer=1, area=900, view="left", size=[600, 600]))
add(scenario("ergodox-ez-name", "ergodox-ez", layer=1, area=900))
add(scenario("moonlander-arcade-name", "moonlander", style="arcade", layer=1, area=900))
add(scenario("moonlander-overdrive-name-crt-ingame", "moonlander", style="overdrive", layer=1, area=900, filter="crt-ingame"))

names = [s["name"] for s in scenarios]
assert len(names) == len(set(names)), "scenario names must be unique"
with open("scenarios.json", "w") as out:
    json.dump(scenarios, out, indent=1, ensure_ascii=False)
    out.write("\n")
print(f"{len(scenarios)} scenarios")
