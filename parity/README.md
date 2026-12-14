# Pixel-parity check

`make parity` renders every scenario in `scenarios.json` (every board, all 18
styles, the filters, split halves, layers, themes, key history, lever and
fighter frames, symbols and ripples: 210 in all) into `output/`, and compares each pixel by pixel with
`reference/<name>.png`, so unintended visual changes show up.

The inputs aren't in git: `data/` holds the layouts (a personal one and ZSA's
stock layouts), `reference/` the expected images, and the fighter scenarios
need a character under `../sprites/`.

After an intended visual change, look at the new images in `output/`, and if
they're right, copy them over `reference/`.

`make_scenarios.py` regenerates `scenarios.json`. It writes no JSON floats:
float parsing can differ in the last bit between languages, which could move
an antialiased pixel, so decimals are strings and times whole milliseconds.
