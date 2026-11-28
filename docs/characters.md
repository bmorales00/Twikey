# Fighter characters

The arcade fighter (`style = "arcade"`, `arcade_fighter = true`) needs a
character, and none ships with Twikey: you bring your own sprites. This page
covers what a character is and the two ways to make one: from loose frames
with `twikey --import-character`, or from a sprite sheet with the Python tools
in `tools/`.

Sprites ripped from games are the games' copyrighted art. Use them for
yourself; don't share them. Original or freely licensed sprites (many
community-made MUGEN characters, say) are fine to share under their licences.

## What a character is

A folder in `~/.local/share/twikey/sprites/` (or `sprites/` beside the
executable, when running from a checkout), picked by its name with
`arcade_character`, or any folder given as a path. It holds one horizontal PNG
strip per move, named `<move>-<frames>.png`: frames of equal width side by
side, on a transparent background, each lined up on the back foot at the
bottom left of its slot (an effect's frames on their middle left). The
fighter faces right.

| Move | What it is | Needed |
|---|---|---|
| `idle` | standing, looped | yes |
| `walk`, `walk-back` | walking forward and back, looped | |
| `crouch` | crouching; plays once, then holds its last frame | |
| `jump` | the jump's poses (the overlay moves the fighter up and down) | |
| `lp` `mp` `hp` `lk` `mk` `hk` | up to six attacks | |
| `hit` | taking a hit (Backspace) | |
| `special-1` | the special, at top typing speed | |
| `special-1-effect` | the special's projectile or burst | |

The attacks are ranked by speed when the character loads (fewest frames, then
the smallest frame), so their names don't matter: faster typing steps up to
heavier moves whatever the source game called them. Moves are kept short so
the fighter stays quick: loops and the special at most 8 frames, everything
else 6.

Every fighter is drawn at the same idle height, so sprites of any size work.

### character.toml

An optional `character.toml` in the folder (the same `key = value` lines as
the config):

```toml
# Draw taller than the standard idle height, for slim sprites.
size = 1.15

# Where special-1-effect starts (x,y from the idle frame's top left, in sprite
# pixels) and how fast it flies (sprite pixels per second; 0 stays put).
special.1.effect_at = 72,45
special.1.effect_speed = 400

# Alternate colours, picked with arcade_palette = 1, 2 or 3: pairs of
# original:replacement colours.
palette.1 = 181018:181818, 302830:282828

# The costume colours that theme palettes dye (see below).
theme = 484838, 686850, a8a888
```

### Colours

`arcade_palette` picks the colours:

- `default`: the original colours.
- `1`-`3`: the character's `palette.1`-`palette.3`. A character without them
  gets its costume dyed in the theme's red, green and blue instead.
- `theme` / `theme-red`, `-green`, `-yellow`, `-blue`, `-magenta`: the costume
  dyed in a theme colour, following the theme when it changes.
- `#rrggbb`: the costume dyed in any colour.

Dyeing keeps the costume's shading; it needs the character's `theme` list
(the costume's colours, so skin and hair stay as they are). One palette for
every character, or one each: `arcade_palette = "ken:2, ryu:#3060ff, theme"`
gives Ken palette 2, Ryu a blue costume and everyone else `theme`. A palette
the character doesn't have falls back to its default colours with a warning;
`twikey --diagnose` shows the palette in use.

## From loose frames

When your sprites are one PNG per frame, name each after its move and
number, `idle-1.png`, `idle-2.png`, `walk-1.png`, …, put them in one folder,
and run:

```sh
twikey --import-character path/to/ken
```

It clears each frame's solid background (its top-left colour, when that's
opaque), trims it to the sprite, lines the frames up on the back foot, cuts
long moves down evenly (keeping the first and last frame), and writes the
strips and a `character.toml` template to
`~/.local/share/twikey/sprites/ken/`. Files not named after a move are
skipped and listed. `--name` picks another name, and `--flip` mirrors sprites
that face left. Importing again replaces the strips of the moves it finds.

## From a sprite sheet

Sheets (one image with every frame, as sprite-rip sites have them) need
frames picked by eye, which the Python tools in `tools/` help with. They need
Python 3 with numpy and Pillow (and ImageMagick for `--packed`). If you use
Claude Code, the `cut-fighter-sheet` skill in this repo walks it through these
steps for you.

1. Put the sheet in `sheets/<character>/`, named after its game.
2. Split it into numbered rows and frames:

   ```sh
   python3 tools/sheet_rows.py sheets/ken/street-fighter-2.png sheets/ken
   ```

   This writes `rows.json` and contact sheets `rows-NN.png` with every row
   and frame numbered.
3. Look at the contact sheets and pick each move's frames as `[row, frame]`
   pairs in `sheets/ken/cuts.json`:

   ```json
   {
     "sheet": "street-fighter-2.png",
     "rows": "rows.json",
     "out": "/home/you/.local/share/twikey/sprites/ken",
     "moves": {
       "idle": [[0, 0], [0, 1], [0, 2], [0, 3]],
       "walk": [[1, 0], [1, 1], [1, 2]],
       "lp": [[4, 0], [4, 1]]
     },
     "effects": {"special-1-effect": [[12, 3], [12, 4]]}
   }
   ```

   (`out` is the character's folder, written out in full; a relative path
   is relative to `cuts.json`.)
4. Cut the strips:

   ```sh
   python3 tools/cut_strips.py sheets/ken/cuts.json
   ```

Rips have their quirks, and `cut_strips.py` has an option for each (its
opening comment explains them all):

- Tightly packed sheets split better with `sheet_rows.py --packed`.
- A sheet facing left takes `"flip": true`; a high-resolution rip
  `"scale": 0.5` (nearest-neighbour, so palettes still match).
- Frames drawn in boxes list the box colours in `"background"`, when the
  sprite itself uses the sheet's top-left colour.
- A frame with a detached part (a wind streak) joins it as `"4+5"`.
- An aura drawn in a colour of its own goes with
  `"clear": {"f06000": "403030"}`.
- Rips that come as one file per frame use `"frames"` with a filename
  template, and picks as frame numbers (or use `--import-character`).
- Pre-rendered rips whose poses reach behind the fighter take
  `"anchor": "body"`, lining frames up on the body instead of the back edge;
  when long poses throw that off, `"torso"` names a colour only the torso
  uses.
- Sheets that centre each sprite in a fixed cell keep the game's own
  position: split with `--cells 64,96,128 --background …`, then cut with
  `"anchor": "cell"`.

Recipes can list a rip's full animation; long moves are cut down evenly.
`make sprites` re-cuts every character in `sheets/` from its `cuts.json`.
