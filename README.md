# Twikey

An overlay for ZSA keyboards. Twikey is a native Wayland overlay that draws
your keyboard, takes its layout from Keymapp's local cache, and highlights
keys and layers live as you type. It supports the Moonlander, Voyager and
Ergodox EZ, and recognises which one is plugged in; the Voyager and Ergodox
EZ support is built from ZSA's published firmware data and not yet tried on
the hardware. It stays above other windows, never takes
focus or clicks, and uses close to zero CPU when idle. Written in Zig as a
direct Wayland client, drawing with Cairo.

## Install

From a checkout (needs Zig 0.17.1 and a few system libraries; see
[Requirements](#requirements)):

```sh
make install                 # into ~/.local; `make uninstall` removes it
```

That installs the `twikey` binary to `~/.local/bin`, its launcher entry to
`~/.local/share/applications` and its icon into the `hicolor` icon theme, so
launchers, menus and notifications show it whatever icon theme is active.
Packagers can use `make install PREFIX=/usr DESTDIR=…`.

## Toggle from the app launcher

Search for **Twikey** in your app launcher. Selecting it starts the overlay;
selecting it again closes it. The entry runs `twikey --toggle`, which stops a
running overlay in a few hundredths of a second, or starts one. Only one
overlay runs at a time. The same command works as a keyboard shortcut; in
Hyprland's Lua config, for example:

```lua
hl.bind(mainMod .. " + M", hl.dsp.exec_cmd("twikey --toggle"))
```

`twikey --start` starts the overlay unless it's already running, for a
shortcut that only shows it. An overlay started with `--toggle` or `--start`
writes its log to `$XDG_RUNTIME_DIR/twikey/overlay.log`, replaced on each
start.

## Start at login

Off unless you turn it on:

```sh
twikey --autostart on    # start the overlay whenever you log in
twikey --autostart off   # stop doing that
```

This adds (or removes) `~/.config/autostart/twikey.desktop`, which runs
`twikey --start` at login. Most desktops and session managers start what's
in that folder (KDE, XFCE, uwsm sessions, and others). Where yours doesn't,
as with Hyprland or Sway started without a session manager, add the command
to the compositor's config instead: `exec twikey --start` for Sway,
`exec-once = twikey --start` for Hyprland (in a Lua config,
`hl.exec_cmd("twikey --start")` in its `hyprland.start` handler).
`twikey --diagnose` says whether autostart is on.

## Settings

Settings live in `~/.config/twikey/config.toml`, plain `key = value` lines
(a simple subset of TOML: `#` comments, values bare or in double or single
quotes, no sections). Start from
[`config.example.toml`](config.example.toml), a few common settings at their
defaults:

```sh
mkdir -p ~/.config/twikey
cp config.example.toml ~/.config/twikey/config.toml
```

Edit it and save: the running overlay picks the change up within a second, restarting itself with the new settings
(same process, so the launcher toggle keeps working). If the edit has a mistake,
the overlay keeps its current settings and shows a desktop notification with the
line and the problem, for example
``config.toml:5: invalid `width`: expected a whole number, got `wide` ``. No rebuild is
needed. It covers size, position, opacity, auto-hide and its
fade, the style and CRT filter, the tap afterglow, the header, and the arcade
fighter. `./twikey --help` lists every setting, and `./twikey --diagnose` says
which config file it read. When running from a checkout, a `config.toml` beside
the executable is used if `~/.config/twikey/config.toml` doesn't exist.

Command-line flags override the file, and every setting works as a flag
(`hide_delay = 2` becomes `--hide-delay 2`). `--config PATH` reads a different
file. Flags in the launcher's `Exec=` line therefore win over `config.toml`.

**Monitor** (`monitor`): the compositor picks one by default, usually the
focused monitor. `monitor = "DP-1"` names one by its connector, and
`monitor = "Y34wz"` by part of its description (make, model or serial), which
stays the same when you move the cable to another port. `twikey --diagnose`
lists your monitors. If the chosen monitor isn't connected, the overlay goes
where the compositor puts it and moves over once you plug it in; if its
monitor goes away, the overlay moves to another.

**Split mode** (`split = true`) shows the left half against the left screen
edge and the right half against the right edge, as two small windows that act
as one overlay. `position` then sets only the height (`top-…`, `center`,
`bottom-…`); `position = "center"` puts both halves at mid-height. The header
splits too: title and modifier chips on the left, status on the right.

**Auto-hide** (`auto_hide = true`) keeps the overlay invisible on the base layer
and shows it while another layer is active. It lingers for `hide_delay` seconds
after you return to the base layer, after you type (`show_on_keypress`), and at
launch. While hidden it draws nothing, so it costs nothing and reappears
instantly. With `fade` set, it fades in and out instead of popping.

**Performance.** Animations run only while something moves, so an idle overlay
never wakes. The keyboard is drawn once per layer, unlit and fully lit, and
cached; each frame paints the unlit board and copies lit keys over from the lit
one, so no key is redrawn per frame. With `crt` on, the filtered board is
cached too, and only the areas that change (lit keys, the fighter, the lever)
are filtered afresh. A frame costs about 0.12 ms (0.25–0.45 ms with `crt`),
well inside the 6 ms a 165 Hz display allows. Frames are drawn in software
straight into shared-memory buffers the compositor reads, with no GPU upload.
Measured live: 0% of a core while hidden or with the fighter resting. From the
launcher, the overlay is on screen about 30 ms after a start and gone about
5 ms after a stop.

## What the overlay shows

- **Style** (`style`), drawn in the [theme](#themes)'s colours:
  - `classic`: filled keycaps with outlines coloured by Oryx key group
  - `outline`: outlines only
  - `flat`: soft tiles without outlines
  - `labels`: floating labels, no key shapes
  - `neon`: glowing outlines and coloured labels
  - `terminal`: square monospace cells in phosphor green; pressed keys invert
  - `blueprint`: dashed technical-drawing outlines in blueprint blue
  - `keycap`: fake-3D caps on a darker base; pressed caps sink
  - `dots`: every key a circle
  - `arcade`: Vewlix-cabinet Sanwa buttons, a raised rim around a dished
    plunger with the legend printed on it; pressed buttons sink. Pressing an
    arrow key or vim's h/j/k/l pops up a lever between the halves that tilts
    with the held directions, diagonals included, then fades away (in split
    mode it sits at the inner edge of the left half)
  - `retro`: 8-bit pixel art: stepped corners, unsmoothed uppercase labels and
    CRT scanlines; pressed keys invert
  - `ghost`: nothing until you press: pressed keys glow in place with their
    label, then fade with the tap afterglow. Good for streaming, as viewers
    only see what you press
  - `glass`: translucent caps tinted by the key's Oryx colour, lighter at the
    top, with a bright rim, a sheen and a soft shadow
  - `chiclet`: thin flat laptop caps with tight corners on a soft shadow;
    pressing presses the cap flat
  - `aurora`: each cap a slice of one aurora across the board, a gradient
    drifting from green through teal to violet; Oryx key colours go on the
    rims
  - `soft`: neumorphism: keys softly raised from the surface, lit from the top
    left; pressed keys sink into an inset, faintly lit. Oryx key colours tint
    the labels. Shows best with `background_opacity` above 0

  A pressed key fills in for every style; `ghost` shows nothing else.
  `terminal`, `blueprint` and `aurora` keep their own colours whatever the
  theme.
- **CRT filter** (`crt = true`): an old-monitor look on top of any style, with
  scanlines across the keys, a soft bloom, slight red/blue colour fringing and
  darkened corners. The background stays clean.
- **Key colours** (`key_colors`): keys you colour in Oryx show exactly that
  colour (`oryx`), or the closest theme colour (`theme`), so they match the
  theme. The theme decides by default: `keyboard` shows Oryx colours, the
  others match. The `terminal`, `blueprint` and `labels` styles keep one
  colour for every key.
- **Labels** follow Keymapp: the tap action large, and a hold or double-tap
  action small underneath (for example `(` over `{`).
- **Other layers** emphasise the keys that layer defines; keys that fall through
  to the base layer are drawn faded.
- **Modifier chips** (CTRL, SHIFT, ALT, META) in the header light up while held.
  `show_header = false` hides the header and lets the keyboard fill the space.
- **Layer indicator:** off the base layer, a small dot appears between the two
  halves in the layer's Oryx colour. When Oryx has none set, it takes the
  colour most of the layer's keys have (with Oryx key colours), or else a
  theme colour.
- **Tap afterglow:** released keys fade out over `tap_linger` seconds, so even
  very quick taps are visible.
- **Key history** (`key_history = true`, off by default): a row of the keys you
  type, newest on the right, above or below the keyboard
  (`key_history_position = "top"` or `"bottom"`). New keys slide in and push
  the older ones along; the row fades out `key_history_linger` seconds (3 by
  default) after the last key. Each key is drawn like its key on the board,
  in the current style and its Oryx colour, with the label from your layout:
  held modifiers go in front (`Ctrl+S`), Shift shows what it types (`!`), and
  repeats count up (`Backspace ×3`). Modifiers and layer keys on their own
  don't appear. In split mode the row runs across both halves, the newest keys
  in the right one. It shows everything you type, passwords too, so keep it off
  while streaming or screen-sharing.
- **The layout on the keyboard:** Oryx firmware reports its layout and revision
  as its USB serial number, so the overlay shows that revision from Keymapp's
  cache, even with several layouts or older revisions cached. Without a match
  (a revision Keymapp never downloaded, or firmware not from Oryx) it shows the
  newest cached revision of that layout, or else the newest of all.
  `--diagnose` and the log say which it picked.
- **Live reload:** after Keymapp caches a new layout revision, you flash
  another one, or you edit your theme (or change Ghostty's, with
  `theme = "ghostty"`), the overlay updates within about a second, no restart
  needed. If a reload fails, it keeps what it has and says why.

## Themes

`theme` picks the colours:

- `keyboard` (the default): each key in the colour you gave it in Oryx, as the
  keyboard's own lights show it, on a neutral dark panel. Pressed keys light up
  near-white.
- `nord`, `dracula`, `gruvbox`: the popular colour schemes. Key colours snap to
  the closest colour in the scheme.
- `ghostty`: whatever theme Ghostty is set to, so the overlay matches your
  terminal. It follows Ghostty when you change it.
- Your own: a file in `~/.config/twikey/themes/`, named by its file name
  (`theme = "mine"` reads `~/.config/twikey/themes/mine`), or a path. A file
  with a built-in theme's name replaces that theme.

A theme file is `key = value` lines with whole-line `#` comments:

```text
# ~/.config/twikey/themes/mine
background = #2e3440   # the panel
foreground = #d8dee9   # labels
black = #3b4252        # shadows and terminal cells
dim = #4c566a          # unlit and unmapped keys
red = #bf616a          # red, green, yellow, blue and magenta are the colours
green = #a3be8c        #   Oryx key colours snap to
yellow = #ebcb8b
blue = #81a1c1
magenta = #b48ead
cyan = #88c0d0         # pressed keys and the modifier chips
key_colors = theme     # or oryx: show Oryx key colours as they are
```

(The comments after the values are only for this example: in a theme file a
`#` starts a comment only at the start of a line.) Colours a theme leaves out
keep Twikey's defaults. Terminal themes work as they are: their numbered
colours (`palette = 1=#bf616a`, with 8 as `dim`) are read too, and settings
Twikey doesn't use are ignored, so a theme copied from Ghostty, iTerm2 or a
theme collection needs no editing. Saving the file updates the overlay. A
theme with a mistake keeps the current colours (at start, the default ones)
and a notification says which line is wrong.

The built-in Nord, Dracula and Gruvbox colours come from those projects,
under their MIT licences (`src/themes/NOTICE`).

## Fighter

With `arcade_fighter = true` and `style = "arcade"`, a fighting-game character
stands between the layer dot and the lever, and you control them by typing. In
split mode they stand at the inner edge of the right half, mirroring the lever
at the inner edge of the left. It belongs to the arcade style: with any other
style, the overlay leaves it out and logs why.

- **Arrows and h/j/k/l** move them, like the lever: → walks forward, ← walks
  back, ↓ crouches, ↑ jumps.
- **Typing speed picks the move.** Any other key attacks, and the faster you
  type (key presses over the last 2 seconds), the heavier the move:

  | Typing speed | Move |
  |---|---|
  | under 2 keys/s | none |
  | 2+ | the quickest attack |
  | 4+ | the next quickest |
  | 6+ | the third quickest (semi-heavy) |
  | 8+ | the heaviest attack |
  | 10+ | the character's special (`special-1`), with its projectile if it has one |

  Each character's attacks are ranked when it loads, quickest first (fewest
  frames, then the smallest frame), so this works the same for every
  character whatever the source game calls the moves. A move plays out before
  the next one starts.
- **A motion then any key plays the special.** Press down, then sideways (← or
  →, diagonals count) with the arrows or h/j/k/l, then any key within 0.7 s.
  That one rule covers every classic special motion (↓↘→, ↓↙←, →↓↘, half
  circles), so it works the same for every character, whatever their game's
  input was.
- **Backspace** lands a hit on them.

No character ships with Twikey: you bring your own sprites, and
`arcade_character` picks one by its folder's name in
`~/.local/share/twikey/sprites/`. `twikey --import-character FOLDER` makes a
character from a folder of frames named by move (`idle-1.png`,
`walk-1.png`, …), and the Python tools in `tools/` cut one from a sprite
sheet. [`docs/characters.md`](docs/characters.md) describes the format, the
colours (`arcade_palette`) and both ways to make one.

The fighter animates at 10 fps only while the overlay is shown, and after
4 seconds without a key press an idle fighter freezes in their stance and the
animation stops until the next key, so a resting fighter costs nothing. A
frame costs about 0.1 ms (0.3 ms with `crt`).

## Run from a checkout

`make release` builds the binary into the checkout as `./twikey`; run it
directly, or `make launcher` to point the launcher entry at it instead of an
installed copy. `./twikey --diagnose` runs the non-graphical checks. For
development, `make check` checks formatting and runs the tests,
`make check-install` installs into a scratch folder and checks every file
lands (CI runs both on every push), `make parity`
compares renders pixel by pixel with stored references (see
[`parity/README.md`](parity/README.md)), and `make sprites` re-cuts every
character from its sheet. [`docs/architecture.md`](docs/architecture.md) is a
guide to the code.

The header's status shows where input comes from. `PHYSICAL` means the
keyboard is reporting physical key positions and layer changes itself. The
keyboard only reports to a host that connects to it, so the overlay connects
itself, the way Keymapp does, whenever it finds the keyboard (at start, after a
flash or a replug): Keymapp doesn't need to run. `LIVE · 4 HID` means only key
codes are coming in (see [Design decisions](#design-decisions)). Keymapp is
only needed to flash, which is also when it caches new layout revisions.

Diagnostic flags:

```text
--diagnose        Validate layout and device access without opening the overlay
--trace-events    Print the keyboard's evdev events with their source path
--check-physical  Print physical key reports for 20 seconds
--version         Print the version
```

`--toggle` stops the running overlay or starts one; `--help` lists everything.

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
threads, so there are no locks. The code is walked through in
[`docs/architecture.md`](docs/architecture.md).

### Design decisions

- **Physical positions vs key codes.** evdev only says *what was sent*
  (KEY_B), not *which switch* was pressed, so a macro like V Split (Ctrl+B,
  then minus) would light Ctrl and B as well. The raw-HID channel reports the
  actual switch positions, so it's used whenever available.
- **Depends on ZSA's Oryx firmware.** Those position and layer reports come
  from the Oryx module in ZSA's QMK fork, included in any layout built in Oryx
  and flashed with Keymapp. They start once a host connects: the overlay
  sends Oryx's connect command (needing no confirmation since QMK 25) and Keymapp
  does the same, which is harmless as a second connect only re-announces the
  layer. Until reports arrive, and with stock or custom QMK without that module,
  the overlay uses key codes (`LIVE · 4 HID`), and labels then need another
  source than Keymapp's cache.
- **Event-driven, not polling.** The loop sleeps in `poll()` and wakes only
  when an event arrives. Animations follow the compositor's frame callbacks
  and stop when nothing moves; file changes come from inotify. Measured idle,
  the process doesn't wake at all.
- **Transparency rules mirror Oryx's.** A blank key on a higher layer falls
  through to the base layer, `KC_NO` disables a key, and a macro stored with a
  `KC_TRANSPARENT` code is still a macro.
- **Click-through.** An empty Wayland input region sends every click to the
  window underneath; the surface takes no keyboard focus and reserves no
  screen space.

## Why this stack

1. **Not a Noctalia plugin.** Noctalia's plugin API (Luau scripts) can't make a
   surface click-through and can only reach keyboard input by parsing `evtest`
   output from a subprocess. A standalone program talks to Wayland and the
   input devices directly.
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
| `libwayland-client` | The connection to the compositor: surfaces, shared-memory buffers, frame callbacks | The standard Wayland client library; every toolkit uses it underneath |
| `wlr-layer-shell` protocol | Makes the surface an overlay: above other windows, anchored to screen edges, no keyboard focus | The standard protocol for panels and overlays; its XML is vendored in `protocols/` |
| `viewporter` and `fractional-scale` protocols | Sharp drawing at fractional scales (1.25, 1.5…) | From the system's `wayland-protocols` |
| `cairo` | All drawing, and loading the fighter's PNG strips | Mature 2D vector drawing in software |
| `sqlite3` | Read-only access to Keymapp's `keymapp.sqlite3` | The library SQLite itself ships |
| Zig's standard library | JSON (the Oryx layout), files, the event loop's system calls | Nothing else needed |

`wayland-scanner` turns each protocol's XML into C code at build time. evdev
and hidraw are read as plain files, with no library. There's no TOML library
on purpose: the config is flat `key = value` lines, which a few dozen lines in
`src/config.zig` cover. Theme files work the same way.

## Requirements

Build dependencies:

```text
zig (0.17.1)
pkgconf
wayland
wayland-protocols
cairo
sqlite
```

(Arch package names; elsewhere the development packages of the same
libraries.) At runtime it needs only the `wayland`, `cairo` and `sqlite`
libraries.

It also requires a Wayland compositor implementing `wlr-layer-shell`, such as
Hyprland.

The overlay reads the connected keyboard's layout from
`~/.config/.keymapp/keymapp.sqlite3` in read-only mode, including every layer
and the tap/hold/double-tap functions stored by Oryx. It never writes to
Keymapp's database. Before Keymapp has cached a layout (open it once with the
keyboard connected), the overlay shows blank keys and picks the layout up as
soon as it appears.

Reading the keyboard's key events needs the `input` group
(`sudo usermod -aG input $USER`, then log out and back in); the overlay says so
in a notification when it can't. Exact key positions come over raw HID, which
ZSA's udev rules (the ones Keymapp needs) open up. `./twikey --diagnose` shows
what it can read.

## Current limitations

- Blank and explicitly transparent keys inherit base-layer labels and outputs;
  `KC_NO` disables a key. Macros carrying `KC_TRANSPARENT` are handled as macros.
  The keyboard reports only the highest active layer, so resolving
  transparency through multiple simultaneously held layers is not supported
  yet.
- Labels and layers come from Keymapp's local Oryx cache, so a layout change
  shows up once Keymapp has cached the new revision (usually when it connects
  to the flashed keyboard).
- Without physical reports, the fallback Linux evdev path reports the
  resulting keycode, not the keyboard's physical switch position. If two physical keys produce the same output, both are
  candidates and may highlight. Layer changes are only shown while the
  keyboard's raw HID reports come in.
- The Voyager and Ergodox EZ have not been tried on the hardware yet. Their
  USB ids, matrices and key positions come from ZSA's firmware sources and
  were checked against ZSA's stock Oryx layouts, but a report from someone
  with one of these boards is welcome.
- Macro labels use Oryx custom labels when present and otherwise display
  `Macro`. In evdev fallback mode, highlighting uses the macro's final output
  key as a heuristic, so it can overlap with other keys producing that output.

Outside this folder, only the app-launcher entry and its icon are installed
(`make launcher`); there is no autostart entry, udev rule, package or system
service.

`./twikey --check-physical` runs a 20-second, non-graphical check.
Press keys during it; it prints physical position and layer events.
The listener sends the keyboard's raw HID interface one command, Oryx's
connect, which starts the reports; it sends no lighting, firmware, or layer
commands. Without write access to the interface it only listens, and reports
start once Keymapp connects.

Protocol references: [ZSA Oryx reports](https://github.com/zsa/qmk_modules/blob/main/oryx/oryx.c)
and [ZSA keyboard data](https://github.com/zsa/qmk_firmware/tree/firmware25/keyboards/zsa)
(matrices, positions, USB ids).

## License

MIT; see [LICENSE](LICENSE).
