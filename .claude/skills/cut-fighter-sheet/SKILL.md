---
name: cut-fighter-sheet
description: Make a Twikey fighter character from a sprite sheet (or a folder of loose frames) the user provides, using tools/sheet_rows.py and tools/cut_strips.py or `twikey --import-character`. Use when the user wants to add, cut or fix a fighter character for the arcade style.
---

# Cutting a fighter character

Read `docs/characters.md` first: it defines a character (one
`<move>-<frames>.png` strip per move, the move names, alignment, frame caps,
`character.toml`) and both workflows. This skill is the sheet workflow done
by an agent who can look at images.

## Before starting

- Ask for the sheet (or frames) and the character's name if not given. Ripped
  game sprites are copyrighted: they stay on the user's machine. Never commit
  them; `sheets/` and `sprites/` are gitignored for that reason.
- Loose frames (one PNG per frame)? Rename them `<move>-<n>.png` into one
  folder and run `twikey --import-character FOLDER` (`--flip` if they face
  left). That's all; skip the rest.
- Check the tools run: `python3 -c "import numpy, PIL"`. `--packed` also needs
  ImageMagick (`magick`).

## Steps

1. Put the sheet in `sheets/<character>/`, named after its game
   (`sheets/ken/street-fighter-2.png`).
2. Split it: `python3 tools/sheet_rows.py sheets/<character>/<game>.png
   sheets/<character>`. Look at every `rows-NN.png` contact sheet it writes.
   If sprites run together or rows split badly, retry with `--packed`; if
   frames sit in boxes, pass their colours with `--background`.
3. Pick the moves. For each move in the table in `docs/characters.md`, find
   its frames on the contact sheets and list them in order as `[row, frame]`
   pairs. Every character needs `idle`; take what the sheet has of the rest.
   Map the game's moves onto the six attacks by weight (light, medium, heavy
   punch and kick); the special is the character's signature move, and its
   projectile goes under `"effects"` as `special-1-effect`. Put the game's own
   move names in your notes, not in the strip names.
4. Write `sheets/<character>/cuts.json` (format in `docs/characters.md` and
   the opening comment of `tools/cut_strips.py`, which lists every option for
   a rip's quirks: `flip`, `scale`, `background`, `"4+5"` joins, `clear`,
   `anchor`, `torso`). `"out"` is the character's folder in
   `~/.local/share/twikey/sprites/`, written out in full (or
   `../../sprites/<character>` in a checkout).
5. Cut: `python3 tools/cut_strips.py sheets/<character>/cuts.json`.
6. Check the result: look at each strip PNG. Frames should face right, stand
   on the same ground, and not jitter sideways between frames (if a long pose
   shifts the body, try `"anchor": "body"`). Then run `twikey --style arcade
   --arcade-fighter true --arcade-character <character> --diagnose` and make
   sure the Fighter line lists the moves without errors.
7. Optional: in `character.toml`, set `special.1.effect_at` (where the
   projectile leaves the hand, from the idle frame's top left) and
   `special.1.effect_speed`, and a `theme` list of costume colours so theme
   palettes can dye it.

Tell the user how to turn it on: `style = "arcade"`, `arcade_fighter = true`,
`arcade_character = "<character>"` in `~/.config/twikey/config.toml`.
