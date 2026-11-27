# Pixel-parity check

`make parity` renders every scenario in `scenarios.json` (every board, all 16
styles, CRT, split halves, layers, themes, key history, lever and fighter
frames: 175 in all) into `output/`, and compares each pixel by pixel with
`reference/<name>.png`. It was how the Zig version was checked against the
Rust one; now it catches unintended visual changes.

The inputs aren't in git: `data/` holds the layouts (a personal one and ZSA's
stock layouts), `reference/` the expected images, and the fighter scenarios
need a character under `../sprites/`. The references were rendered by the
Rust version (its `src/parity.rs`, last in commit 2e2a8f1), except the
terminal, blueprint and aurora ones, re-rendered when those styles got fixed
colours of their own.

After an intended visual change, look at the new images in `output/`, and if
they're right, copy them over `reference/`.

`make_scenarios.py` regenerates `scenarios.json`. It writes no JSON floats:
float parsing can differ in the last bit between languages, which could move
an antialiased pixel, so decimals are strings and times whole milliseconds.
