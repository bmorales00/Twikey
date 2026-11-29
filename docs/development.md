# Developing Twikey

[`architecture.md`](architecture.md) walks through the code; this page covers
building it, checking it, and why it's built the way it is.

## Building

Twikey needs Zig 0.17 (0.17.0 or newer; CI builds with 0.17.0) and the
development files of a few libraries (Arch package names; elsewhere the
`-dev`/`-devel` packages of the same):

```text
zig (0.17)
pkgconf
wayland
wayland-protocols
cairo
sqlite
```

At runtime it needs only the `wayland`, `cairo` and `sqlite` libraries.

- `make release` builds an optimised binary into the checkout as `./twikey`.
  Run it directly, or `make launcher` to point the app-launcher entry at it
  instead of an installed copy.
- `make install` / `make uninstall`: into `~/.local` by default; packagers
  pass `PREFIX=/usr` and `DESTDIR`.
- `make check`: formatting (`zig fmt --check`) and the tests.
- `make check-install`: installs into a scratch folder as a package would and
  checks every file lands, then uninstalls.
- `make parity`: renders 175 scenarios (every board, style, theme, CRT, split
  halves, key history, lever and fighter frames) and compares them pixel by
  pixel with stored references; see [`../parity/README.md`](../parity/README.md).
  The references aren't in git (they include game sprites and a personal
  layout), so this check runs only where they exist.
- `make sprites` re-cuts every fighter character from its sprite sheet
  ([`characters.md`](characters.md)).

CI ([`.github/workflows/check.yml`](../.github/workflows/check.yml)) runs
`make check` and `make check-install` on a clean Ubuntu for every push and
pull request. `make dist` builds the release tarball
(`zig-out/dist/twikey-<arch>-linux.tar.gz` and its `.sha256`): a stripped
binary built for any CPU of the architecture (`-Dcpu=baseline`), with the
icon, launcher entry, example config and licences.

A config file beside the executable (`./config.toml`) is used when
`~/.config/twikey/config.toml` doesn't exist, which keeps a checkout's
settings to itself. Diagnostic flags: `--diagnose`, `--check-physical`
([`setup.md`](setup.md)), and `--trace-events`, which prints the keyboard's
evdev events with their source path.

The screenshots in [`images/`](images/) come from
`python3 tools/screenshots.py`: the parity renderer draws ZSA's stock
Moonlander layout (fetched from Oryx) in the default `keyboard` theme, over a
gradient backdrop. Re-run it after changing how a style or theme looks.

## Releasing

1. Set the version in `build.zig.zon` (`1.0.0`, or `1.0.0-rc.1` for a release
   candidate), and in `CHANGELOG.md` turn `[Unreleased]` into
   `[1.0.0] - <date>` with a new empty `[Unreleased]` above it.
2. Commit, then tag and push: `git tag v1.0.0 && git push origin master v1.0.0`.
3. The release workflow ([`.github/workflows/release.yml`](../.github/workflows/release.yml))
   checks the tag matches `build.zig.zon`, runs the checks, builds
   `make dist`, and publishes a GitHub release with the tarball, its
   checksum and the version's CHANGELOG entry. A tag with a `-`
   (`v1.0.0-rc.1`) is published as a pre-release, which the install
   script's "latest" skips (`TWIKEY_VERSION=v1.0.0-rc.1` installs it).
4. AUR (not published yet; `packaging/aur/` holds ready PKGBUILDs:
   `twikey` builds from source, `twikey-bin` installs the release tarball).
   To publish or update them: set
   `pkgver` (and `pkgrel=1`), run `updpkgsums` for the real checksums, then
   `makepkg --printsrcinfo > .SRCINFO`, and push each folder to its AUR
   repository (`ssh://aur@aur.archlinux.org/twikey.git`,
   `…/twikey-bin.git`). AUR versions can't contain `-`, so release
   candidates aren't published there.

## How it works

```text
ZSA keyboard ─┬─ evdev ×4 (/dev/input/event*) ── key codes ─────────────┐
              └─ raw HID (/dev/hidraw*) ──────── key positions + layer ─┤
Keymapp SQLite cache ── layout (read-only) ── inotify ──────────────────┤
theme file ──────────── colours ──────────── inotify ──────────────────┤
config.toml ─────────── settings ──────────── inotify ──────────────────┤
                                                                         ▼
          one thread: poll() → apply the event → draw if something changed
                                          │
                                          ▼
                 Cairo into shared memory → Wayland layer surface
```

The whole app is one thread around one `poll()` call. It sleeps until a file
descriptor has something to read (the Wayland connection, the keyboard's
devices, inotify) or the next timer is due (a fade, a slide, the fighter's
next frame), handles it, and goes back to sleep. Nothing is shared between
threads, so there are no locks.

The header's status shows where input comes from. `PHYSICAL` means the
keyboard is reporting physical key positions and layer changes itself. It
only reports to a host that connects to it, so the overlay connects itself,
the way Keymapp does, whenever it finds the keyboard (at start, after a flash
or a replug). `LIVE · 4 HID` means only key codes are coming in.

### Design decisions

- **Physical positions vs key codes.** evdev only says *what was sent*
  (KEY_B), not *which switch* was pressed, so a macro like V Split (Ctrl+B,
  then minus) would light Ctrl and B as well. The raw-HID channel reports the
  actual switch positions, so it's used whenever available.
- **Depends on ZSA's Oryx firmware.** Those position and layer reports come
  from the Oryx module in ZSA's QMK fork, included in any layout built in Oryx
  and flashed with Keymapp. They start once a host connects: the overlay
  sends Oryx's connect command (needing no confirmation since QMK 25) and
  Keymapp does the same, which is harmless, as a second connect only
  re-announces the layer. Until reports arrive, and with stock or custom QMK
  without that module, the overlay uses key codes, and labels then need
  another source than Keymapp's cache.
- **The layout the keyboard runs.** Oryx firmware sets its USB serial number
  to `<layout>/<revision>`, so the overlay picks exactly that revision from
  Keymapp's cache.
- **Event-driven, not polling.** The loop sleeps in `poll()` and wakes only
  when an event arrives. Animations follow the compositor's frame callbacks
  and stop when nothing moves; file changes come from inotify. Measured idle,
  the process doesn't wake at all.
- **Fast to start and stop.** On screen about 30 ms after a start, gone about
  5 ms after a stop. Opening the raw-HID device costs the kernel ~50 ms, so it
  happens after the first frame; stopping removes the windows before the
  kernel's slow closing of the input devices.
- **Drawn once, copied per frame.** The keyboard is drawn once per layer,
  unlit and fully lit; each frame paints the unlit board and copies lit keys
  over from the lit one. With `crt` on, only the areas that change are
  filtered afresh. A frame costs about 0.12 ms (0.25–0.45 ms with `crt`).
- **Transparency rules mirror Oryx's.** A blank key on a higher layer falls
  through to the base layer, `KC_NO` disables a key, and a macro stored with
  a `KC_TRANSPARENT` code is still a macro.
- **Click-through.** An empty Wayland input region sends every click to the
  window underneath; the surface takes no keyboard focus and reserves no
  screen space.

## Why this stack

1. **Not a Noctalia plugin.** Noctalia's plugin API (Luau scripts) can't make
   a surface click-through and can only reach keyboard input by parsing
   `evtest` output from a subprocess. A standalone program talks to Wayland
   and the input devices directly.
2. **A Python prototype first.** GTK4 bindings plus `python-evdev` proved the
   idea quickly, but cost an interpreter at runtime, an `LD_PRELOAD`
   workaround to load the layer-shell library in time, and layer polling by
   launching a `kontroll` process every 200 ms.
3. **Then Rust with GTK4**, a native binary with no runtime. It worked, but
   most of its ~90 ms start went to loading and setting up GTK.
4. **Now Zig, with no toolkit.** The overlay needs very little of a toolkit:
   one surface per half, no input, no widgets. Talking to Wayland directly
   with `libwayland-client` and drawing with Cairo starts three times faster
   and stops seven times faster than the GTK version did, with the same
   pixels. Zig calls C libraries without bindings, and its code is plain
   enough to read without knowing the language well.
5. **Cairo, not a game engine or web view.** The job is 2D vector drawing of
   about 80 rounded rectangles. A web-based UI would cost 100 MB or more to
   draw rectangles.

### Dependencies

| Library | What it does here | Why this one |
|---|---|---|
| `libwayland-client` | The connection to the compositor: surfaces, shared-memory buffers, frame callbacks, monitors | The standard Wayland client library; every toolkit uses it underneath |
| `wlr-layer-shell` protocol | Makes the surface an overlay: above other windows, anchored to screen edges, no keyboard focus | The standard protocol for panels and overlays; its XML is vendored in `protocols/` |
| `viewporter` and `fractional-scale` protocols | Sharp drawing at fractional scales (1.25, 1.5…) | From the system's `wayland-protocols` |
| `cairo` | All drawing, and reading and writing PNGs | Mature 2D vector drawing in software |
| `sqlite3` | Read-only access to Keymapp's `keymapp.sqlite3` | The library SQLite itself ships |
| Zig's standard library | JSON (the Oryx layout), files, the event loop's system calls | Nothing else needed |

`wayland-scanner` turns each protocol's XML into C code at build time. evdev
and hidraw are read as plain files, with no library. There's no TOML library
on purpose: the config is flat `key = value` lines, which a few dozen lines in
`src/config.zig` cover. Theme files work the same way.

Protocol references: [ZSA Oryx reports](https://github.com/zsa/qmk_modules/blob/main/oryx/oryx.c)
and [ZSA keyboard data](https://github.com/zsa/qmk_firmware/tree/firmware25/keyboards/zsa)
(matrices, positions, USB ids).
