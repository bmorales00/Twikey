"""Split a ripped sprite sheet into rows and frames, for cutting fighter strips.

    python3 tools/sheet_rows.py sheets/<character>/<game>.png OUT_DIR [--packed]
        [--background 00ff00,008080] [--cells 64,96,128]

Rows and frames are found by gaps of background colour (the sheet's top-left
pixel). For tightly packed sheets where frames overlap between rows, --packed
finds each sprite as a connected blob instead (with ImageMagick) and groups
blobs into rows by vertical overlap. Writes OUT_DIR/rows.json and numbered
contact sheets OUT_DIR/rows-NN.png, so moves can be picked as (row, frame)
pairs for tools/cut_strips.py.

--background lists every colour to treat as background, instead of the top-left
pixel. --cells is for rips that centre each sprite in a cell of one of these
widths, laid out left to right, which keeps the game's own position: each frame
gets a fifth value, its cell's centre x, for "anchor": "cell" in cuts.json.
"""
import json
import subprocess
import sys
import tempfile
from functools import lru_cache
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw


# How far off-centre a frame must sit before a row changes cell width for it.
WIDTH_CHANGE_COST = 12


def runs(filled, gap, minimum):
    """Spans of mostly filled entries, split at `gap` empty ones in a row."""
    out, start, empty = [], None, 0
    for i, f in enumerate(list(filled) + [False] * gap):
        if f:
            start = i if start is None else start
            empty = 0
        elif start is not None:
            empty += 1
            if empty >= gap:
                end = i - empty + 1
                if end - start >= minimum:
                    out.append((start, end))
                start, empty = None, 0
    return out


def blobs(mask):
    """Bounding boxes [x, y, w, h] of connected sprite pixels."""
    with tempfile.TemporaryDirectory() as tmp:
        path = Path(tmp) / "mask.png"
        Image.fromarray((mask * 255).astype(np.uint8)).save(path)
        report = subprocess.run(
            ["magick", str(path), "-define", "connected-components:verbose=true",
             "-define", "connected-components:area-threshold=30",
             "-connected-components", "8", "null:"],
            capture_output=True, text=True, check=True,
        ).stdout
    boxes = []
    for line in report.splitlines()[1:]:
        fields = line.split()
        if fields[-1] != "gray(255)":
            continue
        w, rest = fields[1].split("x")
        h, x, y = rest.split("+")
        boxes.append([int(x), int(y), int(w), int(h)])
    return boxes


def packed_rows(mask):
    """Blobs grouped into rows: a blob joins a row it overlaps vertically by
    half its height or more."""
    rows = []
    for box in sorted(blobs(mask), key=lambda b: b[1] + b[3]):
        _, y, _, h = box
        for row in rows:
            y0, y1 = row["y"]
            if min(y1, y + h) - max(y0, y) >= h / 2:
                row["frames"].append(box)
                row["y"] = [min(y0, y), max(y1, y + h)]
                break
        else:
            rows.append({"y": [y, y + h], "frames": [box]})
    for row in rows:
        row["frames"].sort()
    return sorted(rows, key=lambda row: row["y"][0])


def cell_centres(frames, widths):
    """The centre x of each frame's cell: the run of cell widths from the left
    edge that holds every frame closest to the centre of its cell, preferring
    runs of one width, as a pose reaching out sits off-centre in its cell."""

    @lru_cache(maxsize=None)
    def best(index, cursor, previous):
        if index == len(frames):
            return 0, ()
        x, _, w, _ = frames[index]
        options = []
        for width in widths:
            change = WIDTH_CHANGE_COST if previous not in (None, width) else 0
            if x >= cursor and x + w <= cursor + width:
                cost, rest = best(index + 1, cursor + width, width)
                centre = cursor + width // 2
                options.append((cost + change + abs(x + w / 2 - centre), (centre, *rest)))
            if x >= cursor + width:
                # An empty cell.
                cost, rest = best(index, cursor + width, width)
                options.append((cost + change + width, rest))
        return min(options, default=(float("inf"), ()))

    cost, centres = best(0, 0, None)
    if len(centres) != len(frames):
        sys.exit(f"no cell layout fits the row with frames {frames}")
    return centres


def main(sheet_path, out_dir, packed=False, background=None, cells=None):
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    image = Image.open(sheet_path).convert("RGB")
    pixels = np.array(image)
    colours = [[int(c[i:i + 2], 16) for i in (0, 2, 4)] for c in background or []]
    mask = ~np.any([(pixels == c).all(axis=2) for c in colours or [pixels[0, 0]]], axis=0)
    rows = packed_rows(mask) if packed else []
    for y0, y1 in [] if packed else runs(mask.any(axis=1), 6, 12):
        band = mask[y0:y1]
        frames = []
        for x0, x1 in runs(band.any(axis=0), 5, 6):
            ys = np.where(band[:, x0:x1].any(axis=1))[0]
            frames.append([x0, y0 + int(ys[0]), x1 - x0, int(ys[-1] - ys[0]) + 1])
        if cells:
            centres = cell_centres(tuple(map(tuple, frames)), tuple(cells))
            frames = [[*frame, centre] for frame, centre in zip(frames, centres)]
        rows.append({"y": [y0, y1], "frames": frames})
    (out / "rows.json").write_text(json.dumps(rows))

    batch, page = [], 0

    def flush():
        nonlocal batch, page
        if batch:
            width, height = max(b.width for b in batch), sum(b.height for b in batch)
            sheet = Image.new("RGB", (width, height), (20, 20, 20))
            y = 0
            for b in batch:
                sheet.paste(b, (0, y))
                y += b.height
            if sheet.width > 1400:
                sheet = sheet.resize((1400, sheet.height * 1400 // sheet.width))
            sheet.save(out / f"rows-{page:02d}.png")
            page, batch = page + 1, []

    for number, row in enumerate(rows):
        # Each frame's own crop, side by side and numbered.
        crops = [image.crop((x, y, x + w, y + h)) for x, y, w, h, *_ in row["frames"]]
        height = max(crop.height for crop in crops)
        width = sum(crop.width + 8 for crop in crops)
        canvas = Image.new("RGB", (70 + width, height + 14), tuple(int(c) for c in pixels[0, 0]))
        draw = ImageDraw.Draw(canvas)
        draw.rectangle((0, 0, 68, height + 14), fill=(20, 20, 20))
        draw.rectangle((0, 0, canvas.width, 13), fill=(20, 20, 20))
        draw.text((2, 16), f"R{number}\ny{row['y'][0]}", fill="yellow")
        x = 70
        for index, crop in enumerate(crops):
            canvas.paste(crop, (x, 14 + height - crop.height))
            draw.text((x + crop.width // 2 - 3, 1), str(index), fill="white")
            x += crop.width + 8
        batch.append(canvas)
        if sum(b.height for b in batch) > 1100:
            flush()
    flush()
    print(f"{len(rows)} rows, {page} contact sheets in {out}")


if __name__ == "__main__":
    if len(sys.argv) < 3:
        sys.exit("usage: python3 tools/sheet_rows.py SHEET OUT_DIR [--packed] "
                 "[--background RRGGBB,...] [--cells WIDTH,...]")
    options = sys.argv[3:]

    def option(name):
        return options[options.index(name) + 1].split(",") if name in options else None

    main(sys.argv[1], sys.argv[2], "--packed" in options, option("--background"),
         [int(width) for width in option("--cells") or []])
