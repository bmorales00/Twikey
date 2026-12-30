# How Twikey's code fits together

A guide for reading and changing the code. It assumes you know some Zig; the
parts of Zig that matter here are explained where they come up.

## The shape of it

Twikey is one Zig program (`src/`, about 12,600 lines, tests
included) with four C libraries: `libwayland-client` to talk to the
compositor, Cairo to draw, FreeType to load the fonts some styles bring, and
SQLite to read older Keymapp's cache. It runs on **one thread**: everything happens in
`App.loop` in `src/app.zig`, which sleeps in `poll()` until something
happens, handles it, and sleeps again.

What happens when you press a key:

1. The keyboard sends two things at once. A **key code** reaches
   `/dev/input/eventN` (evdev, read in `input.zig`), and an Oryx **raw HID
   report** reaches `/dev/hidraw*` ("matrix row 2, column 4 pressed", read in
   `physical.zig`).
2. `poll()` wakes up. `App.loop` reads whichever file descriptors are ready:
   `readHidraw` and `readSource`.
3. The `apply…` functions (`applyPhysicalKey`, `applyKey`, `setLayer`) update
   the state in `App`: which keys are down, the active layer, the key history
   and the fighter. They note what changed in a `Batch`.
4. `afterEvents` acts on the batch: it asks the windows to redraw, starts or
   stops animations, and sets timers (auto-hide, history fade).
5. Each window draws when the compositor says it's ready for a frame
   (`wayland.zig`, frame callbacks). `App.drawWindow` builds a `render.Frame`
   from the state and calls `render.render`, which draws with Cairo into a
   shared-memory buffer, and the compositor shows it.

Timers aren't separate threads or timer fds: each is a deadline
(`?Instant`) on `App`. `timeout()` turns the nearest one into `poll()`'s
timeout, and `runDue()` runs whatever is due.

## Files, in reading order

Start with the small, self-contained ones.

| File | What it is |
|---|---|
| `main.zig` | Entry point. `--toggle` first (stopping must be instant), then `--help`/`--version`/`--diagnose`, then it loads everything and hands over to `App.run`. |
| `problem.zig` | How errors carry a message for the user (below). Read this early. |
| `time.zig` | `Instant` and `Duration` on the monotonic clock. |
| `options.zig` | Every setting: defaults, then `config.toml`, then flags. The `--help` text lives here. |
| `config.zig` | The `key = value` reader and the XDG folders. |
| `theme.zig` | Themes: the built-in ones (`src/themes/`, compiled in with `@embedFile`), your own files, or Ghostty's; finding one by name and reading it. |
| `board.zig` | What differs between Moonlander, Voyager and Ergodox EZ: USB ids, key matrix, key positions. |
| `layout.zig` | The keyboard layout from Keymapp's cache (JSON files from current Keymapp, SQLite from older versions): per layer, each key's labels, codes and colour. Data only, no drawing. |
| `history.zig` | The key history row's model: entries, slide-in, fade. |
| `physical.zig` | Raw HID: finding the keyboard, Oryx's connect command, reading and decoding reports (`Link`, shared by the overlay and `--check-physical`). |
| `input.zig` | evdev: finding the keyboard's input devices and reading `input_event` structs. |
| `instance.zig` | One overlay at a time (a lock file with the PID), the log file, warnings (`warn`: logged and shown as a notification). |
| `autostart.zig` | `--autostart on/off`: the login entry in `~/.config/autostart`. |
| `wayland.zig` | Windows: layer surfaces, shared-memory buffers, frame callbacks, HiDPI; the monitors (`wl_output`). |
| `app.zig` | The running overlay: all its state and the event loop. The centre of the program. |
| `render.zig` | One frame: the cached board, lit keys, header, history, lever, and the filter over it all (CRT drawn here). |
| `filter.zig` | The filters that work on pixels: crt-ingame, glow, halftone, manga, foil, glitch. |
| `keyface.zig` | One key drawn in each of the 21 styles. |
| `grimoire.zig`, `overdrive.zig` | Those two styles whole: keys, panel, layer dot and layer names. |
| `liquid.zig` | The liquid style's glass, worked out pixel by pixel; pressed neighbours are drawn as one drop. |
| `darknessflame.zig` | The darknessflame style's inked keys, and the flames over held ones: 12 drawings a second, drawn over the cached board. |
| `eclipse.zig` | The eclipse style's pen-cut iron keys, the bursts under pressed ones (four drawings, then still) and the black sun, which shows only with both halves in one window. |
| `symbols.zig` | Symbols for keys like ⌫ and ⏎: vector icons, or pictures of your own turned into one-colour shapes. |
| `fighter.zig` | The arcade fighter: loading a character, picking moves, drawing. |
| `importer.zig` | `--import-character`: a folder of loose frames into a character's strips. |
| `keynames.zig` | Generated table of Linux key names ("F13"). |
| `parity.zig` | A separate program for `make parity` (see `parity/README.md`). |
| `c.h` | The C headers Zig imports (below). |

## Zig things this code relies on

**C libraries without bindings.** `build.zig` runs Zig's translate-c on
`src/c.h` and makes the result a module named `c`; any file that writes
`const c = @import("c");` can call `c.cairo_move_to(…)`, `c.poll(…)` and so
on directly. (Zig 0.17 removed `@cImport`; this is its replacement.) To use
another C function, add its header to `c.h`.

**Wayland protocols are generated.** Wayland describes each protocol in XML.
`build.zig` runs `wayland-scanner` on four of them (layer shell, xdg-shell,
viewporter, fractional scale) to make C headers and glue code at build time.
The layer shell's XML lives in `protocols/`; the others come from the system.

**Allocators are passed in.** Nothing allocates behind your back. `main`
gets two from `std.process.Init`: `gpa` (general purpose, free what you
allocate, leaks reported in debug builds) and `arena` (freed all at once when
the program ends, for things that live forever, like parsed options).
Functions that allocate take an `Allocator` argument.

**`Io` is passed in too.** Since Zig 0.16, file and clock access goes through
an `std.Io` value (`init.io`), so you'll see `io` threaded through calls like
`Io.Dir.cwd().readFileAlloc(io, …)` and `Instant.now(io)`.

**Errors and messages.** A Zig error is just a name (`error.FileNotFound`),
with no text. When the user should read why something failed, the function
takes a `problem: *Problem`, writes a message into it with
`problem.set(…)`, and returns an error. The caller prints
`problem.message()` or shows it as a notification. See `problem.zig`.

**`defer` for cleanup.** `App.run` creates the windows and
`defer`s destroying them, so they go however the loop ends. Order matters:
defers run in reverse.

**Tests sit next to the code.** `test "…" { … }` blocks at the bottom of a
file; `zig build test` runs them all (`main.zig` imports every module in its
test block so none is skipped).

## Rendering

`render.render` draws one frame. Drawing all ~80 keys every frame would be
wasteful, so the board is drawn twice per layer, once unlit and once fully
lit, into a `BoardCache`. A frame paints the unlit board and copies each lit
key's rectangle over from the lit one. Keys fading out after release are
blended between the two. Filters work the same way: the filtered board is
cached, and only areas that change are filtered again, each with room for
how far the filter reaches (`Filter.reach`). That is why every filter in
`filter.zig` depends only on the picture and absolute pixel positions: a box
filtered on its own must match the same pixels filtered with the whole
board (a test checks it). A glitch burst moves rows across the board, so
while one plays the whole board is filtered each frame.

`keyface.drawKeyFace` is where a style's look lives. To change how a style
looks, start there. Styles that draw more than keys have a file of their own,
which it calls.

## Things that look odd, and why

- **Raw HID opens after the first frame.** Opening `/dev/hidraw*` takes the
  kernel about 50 ms. The overlay draws first, then connects
  (`hidraw_after_first_frame` in `app.zig`), so it appears sooner.
- **SIGTERM ends the loop instead of the process.** Closing the keyboard's
  evdev devices takes the kernel ~7 ms each. Ending the loop removes the
  windows first, so the overlay is off screen before that slow part.
- **`libm`'s `sin`/`cos`, `a*(a*a)` instead of a power function, and
  `time.secs()`'s exact formula.** `make parity` compares renders pixel by
  pixel with stored reference images; these keep the float results exactly
  as the references were made, so that check stays exact. Changing them is
  fine if you also accept new reference images.
- **Restarting on config change.** When `config.toml` changes, the overlay
  re-runs itself (`restartProcess`, same PID via `exec`) rather than
  re-applying settings piecemeal. Simple, and a bad config is caught before
  anything is replaced.

## Making a change

- `make check` before calling something done: `zig fmt --check` and the
  tests. `zig fmt src build.zig` fixes formatting.
- `make release` builds `./twikey`; `./twikey --toggle` twice restarts the
  running overlay with it.
- A new style also needs scenarios in `parity/make_scenarios.py`.
- For visual changes, `make parity` shows which reference renders changed
  (if you have the references; see `parity/README.md`).
- A new setting: add it to `Options` and its parser in `options.zig`, the
  `--help` text in the same file, and the README.
- The version lives in `build.zig.zon` only; `build.zig` hands it to the code
  as the `build_options` module (`options.zig` reads it).
