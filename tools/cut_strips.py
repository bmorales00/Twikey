"""Cut a character's strips out of a sprite sheet.

    python3 tools/cut_strips.py sheets/<character>/cuts.json

cuts.json names the sheet, the rows.json from tools/sheet_rows.py, the output
folder and each move as a list of [row, frame] picks. A frame can be "4+5" to
join a detached part (a wind streak, say) to its frame. A row can also be a
named band from "bands": {"walk": [y0, y1]}, split into frames on the spot; a
recipe using only bands needs no "rows".

    {
      "sheet": "king-of-fighters-2002.png",
      "rows": "rows.json",
      "out": "../../sprites/robert",
      "bands": {"walk": [150, 268]},
      "moves": {"idle": [[0, 0], [0, 1]], "walk": [["walk", 0]]},
      "effects": {"special-1-effect": [[21, 4], [21, 5]]}
    }

Rips that come as one file per frame instead of a sheet use "frames": a
filename template like "frames/eddie_{:04d}.bmp", and picks are frame numbers
(or a path, for an effect frame stored elsewhere). Each file's top-left colour
is its background.

Fighter frames line up on the back foot (bottom left); effect frames on their
left middle. Paths are relative to cuts.json. The sheet's top-left colour is the
background. Sheets that draw frames in boxes list every colour to clear in
"background": ["00557f", "77aacc"] instead (needed when the sprite itself uses
the top-left colour, like Iori's black outline); frames shrink to their sprite.

A sheet facing left takes "flip": true to mirror every frame (effects too) so
the fighter faces right. High-resolution rips take "scale": 0.5 to shrink every
frame (nearest-neighbour, so palettes still match); effect_at and effect_speed
in character.toml are in the scaled pixels.

Pre-rendered rips whose poses reach behind the fighter (a wind-up, a sash, a
sword) take "anchor": "body": each frame then lines up with the one before it
where their sprites overlap the most, starting from the first idle frame, so the
body stays put instead of the back edge. Long poses can throw that off; a rip
with a colour only its torso uses (a dark shirt, say) adds "torso": "080808" to
line frames up on that colour instead, wherever at least TORSO_MIN pixels show.

Rips whose sheet centres each sprite in a cell (sheet_rows.py --cells) take
"anchor": "cell", which keeps the game's own position: no guessing at all.

Moves are kept short so the fighter stays quick: a move with more frames than
its cap is sampled evenly down to it, keeping the first and last pose. Loops
(idle, walk, walk-back, jump) and the special get 8 frames, everything else 6.

Some rips draw an aura around the fighter in a colour of its own. An optional
"clear": {"f06000": "403030"} removes that colour from the fighter's frames
(not effects); its pixels enclosed by the sprite take the second colour, so the
sprite gets no holes.
"""
import json
import sys
from pathlib import Path

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).parent))
from sheet_rows import runs

# Most frames a strip keeps; anything longer is sampled down evenly.
LOOP_CAP = 8
MOVE_CAP = 6
LOOPS = ("idle", "walk", "walk-back", "jump", "special-1", "special-1-effect")
# Fewest pixels of the "torso" colour that are enough to line a frame up on.
TORSO_MIN = 20


def thin(picks, cap):
    """At most `cap` evenly spaced picks, always keeping the first and last."""
    if len(picks) <= cap:
        return picks
    step = (len(picks) - 1) / (cap - 1)
    return [picks[round(i * step)] for i in range(cap)]


def overlap_shift(reference, frame, reach=40):
    """How far right of `reference` to draw `frame` (both standing on the same
    ground) so their sprites overlap the most: the body stays put while limbs
    and weapons move around it."""
    a, b = reference[:, :, 3] > 0, frame[:, :, 3] > 0
    height = max(a.shape[0], b.shape[0])
    width = a.shape[1] + 2 * (reach + b.shape[1])
    base = np.zeros((height, width), bool)
    base[height - a.shape[0]:, reach + b.shape[1]:reach + b.shape[1] + a.shape[1]] = a
    best, best_shift = -1.0, 0
    for shift in range(-reach, reach + 1):
        moved = np.zeros_like(base)
        x = reach + b.shape[1] + shift
        moved[height - b.shape[0]:, x:x + b.shape[1]] = b
        score = (base & moved).sum() / max(1, (base | moved).sum())
        if score > best:
            best, best_shift = score, shift
    return best_shift


def torso_x(frame, colour):
    """The mean x of the torso colour in `frame`, or None if too little shows."""
    hit = (frame[:, :, :3] == colour).all(axis=2) & (frame[:, :, 3] > 0)
    return float(np.where(hit)[1].mean()) if hit.sum() >= TORSO_MIN else None


def stack_frames(base, spec):
    """Loads every picked frame file into one tall image, one per row, and
    rewrites the picks to [row, 0]."""
    files = {}
    for group in ("moves", "effects"):
        for name, picks in spec.get(group, {}).items():
            paths = [spec["frames"].format(p) if isinstance(p, int) else p for p in picks]
            spec[group][name] = [[files.setdefault(path, len(files)), 0] for path in paths]
    images = []
    for path in files:
        image = np.array(Image.open(base / path).convert("RGBA"))
        image[(image[:, :, :3] == image[0, 0, :3]).all(axis=2)] = 0
        images.append(image)
    width = max(image.shape[1] for image in images)
    pixels = np.zeros((sum(image.shape[0] for image in images), width, 4), np.uint8)
    rows, y = [], 0
    for image in images:
        h, w = image.shape[:2]
        pixels[y:y + h, :w] = image
        rows.append([[0, y, w, h]])
        y += h
    return pixels, rows


def main(spec_path):
    spec_path = Path(spec_path)
    base = spec_path.parent
    spec = json.loads(spec_path.read_text())
    if "frames" in spec:
        pixels, rows = stack_frames(base, spec)
    else:
        pixels = np.array(Image.open(base / spec["sheet"]).convert("RGBA"))
        backgrounds = [[int(c[i:i + 2], 16) for i in (0, 2, 4)] for c in spec.get("background", [])]
        backgrounds = backgrounds or [pixels[0, 0, :3].copy()]
        for colour in backgrounds:
            pixels[(pixels[:, :, :3] == colour).all(axis=2)] = 0
        rows_path = spec.get("rows")
        rows = [row["frames"] for row in json.loads((base / rows_path).read_text())] if rows_path else []
    out = base / spec["out"]
    out.mkdir(parents=True, exist_ok=True)

    def band(y0, y1):
        mask = pixels[y0:y1, :, 3] > 0
        frames = []
        for x0, x1 in runs(mask.any(axis=0), 5, 6):
            ys = np.where(mask[:, x0:x1].any(axis=1))[0]
            frames.append([x0, y0 + int(ys[0]), x1 - x0, int(ys[-1] - ys[0]) + 1])
        return frames

    bands = {name: band(*span) for name, span in spec.get("bands", {}).items()}

    def box(row, pick):
        frames = bands[row] if isinstance(row, str) else rows[row]
        parts = [frames[int(i)] for i in str(pick).split("+")]
        x0, y0 = min(p[0] for p in parts), min(p[1] for p in parts)
        x1 = max(p[0] + p[2] for p in parts)
        y1 = max(p[1] + p[3] for p in parts)
        # Shrink to the sprite inside, past any cleared box.
        alpha = pixels[y0:y1, x0:x1, 3] > 0
        ys, xs = np.where(alpha.any(axis=1))[0], np.where(alpha.any(axis=0))[0]
        if len(ys):
            x0, x1, y0, y1 = x0 + xs[0], x0 + xs[-1] + 1, y0 + ys[0], y0 + ys[-1] + 1
        return int(x0), int(y0), int(x1 - x0), int(y1 - y0)

    def hexrgb(text):
        return tuple(int(text[i:i + 2], 16) for i in (0, 2, 4))

    clear = [(hexrgb(old), hexrgb(fill)) for old, fill in spec.get("clear", {}).items()]

    flip = spec.get("flip", False)

    scale = spec.get("scale", 1)

    def crop(row, pick):
        x, y, w, h = box(row, pick)
        frame = pixels[y:y + h, x:x + w]
        frame = frame[:, ::-1] if flip else frame
        if scale != 1:
            # Nearest-neighbour keeps the exact colours palettes swap.
            size = (max(1, round(w * scale)), max(1, round(h * scale)))
            frame = np.array(Image.fromarray(frame).resize(size, Image.NEAREST))
        return frame

    def strip(name, frames, shifts, foot):
        keep = thin(list(range(len(frames))), LOOP_CAP if name in LOOPS else MOVE_CAP)
        frames, shifts = [frames[i] for i in keep], [shifts[i] - origin for i in keep]
        width = max(f.shape[1] + shift for f, shift in zip(frames, shifts))
        height = max(f.shape[0] for f in frames)
        image = np.zeros((height, width * len(frames), 4), np.uint8)
        for slot, (frame, shift) in enumerate(zip(frames, shifts)):
            h, w = frame.shape[:2]
            top = height - h if foot else (height - h) // 2
            left = slot * width + shift
            image[top:top + h, left:left + w] = frame
        for old, fill in clear if foot else []:
            hit = (image[:, :, :3] == old).all(axis=2) & (image[:, :, 3] > 0)
            body = (image[:, :, 3] > 0) & ~hit
            pad = np.pad(body, 1)
            enclosed = hit & ((pad[1:-1, :-2] & pad[1:-1, 2:]) | (pad[:-2, 1:-1] & pad[2:, 1:-1]))
            image[hit & ~enclosed] = 0
            image[enclosed, :3] = fill
        # Clearing can empty the top rows; the overlay sizes fighters by height.
        filled = np.where((image[:, :, 3] > 0).any(axis=1))[0]
        if foot and len(filled):
            image = image[filled[0]:]
        Image.fromarray(image).save(out / f"{name}-{len(frames)}.png")
        print(f"{name:14} {len(frames):2} frames of {width}x{image.shape[0]}")

    moves = {name: [crop(row, pick) for row, pick in picks] for name, picks in spec["moves"].items()}
    shifts = {name: [0] * len(frames) for name, frames in moves.items()}
    if spec.get("anchor") == "body":
        torso = hexrgb(spec["torso"]) if "torso" in spec else None
        centre = torso_x(moves["idle"][0], torso) if torso else None
        if torso and centre is None:
            sys.exit(f'torso {spec["torso"]}: fewer than {TORSO_MIN} pixels of it in the '
                     "first idle frame, which every frame lines up with; pick a colour it shows")
        for name, frames in moves.items():
            reference, shift = moves["idle"][0], 0
            for i, frame in enumerate(frames):
                x = torso_x(frame, torso) if torso else None
                if x is None:
                    shift += overlap_shift(reference, frame)
                else:
                    shift = round(centre - x)
                shifts[name][i] = shift
                reference = frame
    elif spec.get("anchor") == "cell":

        def cell_offset(row, pick):
            """How far right of its cell's centre the frame's crop starts, in
            output pixels. A joined pick ("4+5") sits in its first part's cell."""
            frame = rows[row][int(str(pick).split("+")[0])] if isinstance(row, int) else []
            if len(frame) < 5:
                sys.exit(f'"anchor": "cell": row {row!r} has no cell centres; split the sheet '
                         "with sheet_rows.py --cells (bands have none)")
            x, _, w, _ = box(row, pick)
            # Mirrored, the crop's right edge becomes its left.
            offset = frame[4] - (x + w) if flip else x - frame[4]
            return round(offset * scale)

        for name, picks in spec["moves"].items():
            shifts[name] = [cell_offset(row, pick) for row, pick in picks]
    origin = min(min(s) for s in shifts.values())
    for name, frames in moves.items():
        strip(name, frames, shifts[name], foot=True)
    origin = 0
    for name, picks in spec.get("effects", {}).items():
        frames = [crop(row, pick) for row, pick in picks]
        strip(name, frames, [0] * len(frames), foot=False)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: python3 tools/cut_strips.py sheets/<character>/cuts.json")
    main(sys.argv[1])
