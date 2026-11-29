# Twikey

A live overlay of your ZSA keyboard. Twikey draws your Moonlander, Voyager or
Ergodox EZ on screen with your own layout, and lights up keys and layers as
you type: handy while learning a layout, for streams and screencasts, or just
to see which layer you're on. It's a native Wayland overlay that stays above
other windows, never takes focus or clicks, and uses close to zero CPU when
idle.

![Twikey showing ZSA's stock Moonlander layout](docs/images/hero.png)

- **Your real layout**, every layer, with tap and hold labels, taken from
  Keymapp's cache: exactly the revision your keyboard runs.
- **Physical keys:** it shows the switch you pressed, not just the character
  it sent, and the active layer, straight from the keyboard's firmware.
- **16 styles**, an optional CRT filter, themes (Nord, Dracula, Gruvbox, your
  Oryx key colours, or your own), split mode, auto-hide, a key history row.
- **Fast and light:** on screen about 30 ms after you toggle it, gone in about
  5 ms, and asleep when nothing moves.

The Voyager and Ergodox EZ support is built from ZSA's published firmware data
and hasn't been tried on the hardware yet; reports are welcome.

## What you need

- Linux with a Wayland compositor that supports layer-shell: Hyprland, Sway,
  river, KDE Plasma, niri and most others (not GNOME, not X11).
- A ZSA keyboard with a layout from Oryx, and
  [Keymapp](https://www.zsa.io/keymapp) opened once so it caches the layout.
- Permission to read the keyboard: the `input` group, and ZSA's udev rules
  (the same ones Keymapp needs).

[`docs/setup.md`](docs/setup.md) explains each, with troubleshooting.

## Install

**Prebuilt** (x86-64, glibc 2.36 or newer: current Arch, Fedora, Ubuntu,
Debian and others), into `~/.local`, no root needed:

```sh
curl -fsSL https://raw.githubusercontent.com/bmorales00/Twikey/master/install.sh | sh
```

The [script](install.sh) downloads the latest release, checks its SHA-256,
and installs the binary, launcher entry and icon. Run it again to update; to
remove Twikey, end the same command with `sh -s -- --uninstall` instead of
`sh`. Twikey needs the `wayland`, `cairo` and `sqlite` libraries, which most
desktops have already.

**From source**, with Zig 0.17 and the development files of `wayland`,
`wayland-protocols`, `cairo` and `sqlite` (plus `pkgconf`):

```sh
make install       # into ~/.local; `make uninstall` removes it
```

Packagers can use `make install PREFIX=/usr DESTDIR=…`.

## Getting started

1. Join the `input` group (`sudo usermod -aG input $USER`, then log out and
   back in), and set up ZSA's udev rules if Keymapp doesn't already work.
2. Open Keymapp once with the keyboard connected.
3. Run `twikey --diagnose`: it checks the keyboard, layout, permissions and
   monitors without opening the overlay.
4. Search for **Twikey** in your app launcher.

## Launching

Selecting **Twikey** in the app launcher starts the overlay; selecting it
again closes it. The entry runs `twikey --toggle`, which works as a keyboard
shortcut too; in Hyprland, for example, `bind = SUPER, M, exec, twikey
--toggle`. `twikey --start` only ever starts it (for a show-only shortcut).
Only one overlay runs at a time. An overlay started this way logs to
`$XDG_RUNTIME_DIR/twikey/overlay.log`.

**Start at login** is off unless you turn it on:

```sh
twikey --autostart on    # start the overlay whenever you log in
twikey --autostart off   # stop doing that
```

This adds (or removes) `~/.config/autostart/twikey.desktop`, which runs
`twikey --start` at login. Most desktops and session managers start what's in
that folder (KDE, XFCE, uwsm sessions and others). Where yours doesn't, as
with Hyprland or Sway started without a session manager, add the command to
the compositor's config instead: `exec twikey --start` for Sway,
`exec-once = twikey --start` for Hyprland.

## Settings

Settings live in `~/.config/twikey/config.toml`, plain `key = value` lines (a
simple subset of TOML: `#` comments, values bare or in double or single
quotes, no sections). Start from [`config.example.toml`](config.example.toml),
a few common settings at their defaults:

```sh
mkdir -p ~/.config/twikey
cp config.example.toml ~/.config/twikey/config.toml
```

Save it and the running overlay picks the change up within a second. If the
edit has a mistake, the overlay keeps its current settings and a notification
says which line and why, for example
``config.toml:5: invalid `width`: expected a whole number, got `wide` ``.
`twikey --help` lists every setting. Every setting also works as a flag
(`hide_delay = 2` becomes `--hide-delay 2`), and flags win over the file;
`--config PATH` reads a different file.

- **Size and place:** `width`, `height`, `position` (`top-left` …
  `bottom-right`, or `center`) and `margin`.
- **Monitor** (`monitor`): the compositor picks one by default, usually the
  focused monitor. `monitor = "DP-1"` names one by its connector, and
  `monitor = "Y34wz"` by part of its description (make, model or serial),
  which stays the same when you move the cable to another port.
  `twikey --diagnose` lists your monitors. If the chosen one isn't connected,
  the overlay goes where the compositor puts it and moves over once you plug
  it in; if its monitor goes away, the overlay moves to another.
- **Split mode** (`split = true`): the left half against the left screen edge
  and the right half against the right edge, as two small windows that act as
  one overlay. `position` then sets only the height.
- **Auto-hide** (`auto_hide = true`): invisible on the base layer, shown while
  another layer is active. It lingers for `hide_delay` seconds after you
  return to the base layer, after you type (`show_on_keypress`) and at launch,
  and fades in and out over `fade` seconds. While hidden it draws nothing.
- **Look:** `style`, `crt`, `theme`, `key_colors`, `opacity`,
  `background_opacity`, `show_header`, and `tap_linger` (how long a released
  key keeps glowing, so quick taps show).

## Styles

`style` picks how keys are drawn, in the [theme](#themes)'s colours. Shown
here with ZSA's stock layout in the default theme; W, A, Space and Tab are
held and Shift is down.

| | |
|---|---|
| ![classic](docs/images/style-classic.png)<br>**`classic`**: filled keycaps with outlines in each key's Oryx colour | ![outline](docs/images/style-outline.png)<br>**`outline`**: outlines only |
| ![flat](docs/images/style-flat.png)<br>**`flat`**: soft tiles without outlines | ![labels](docs/images/style-labels.png)<br>**`labels`**: floating labels, no key shapes |
| ![neon](docs/images/style-neon.png)<br>**`neon`**: glowing outlines and coloured labels | ![terminal](docs/images/style-terminal.png)<br>**`terminal`**: monospace cells in phosphor green |
| ![blueprint](docs/images/style-blueprint.png)<br>**`blueprint`**: dashed technical-drawing outlines | ![keycap](docs/images/style-keycap.png)<br>**`keycap`**: 3D caps on a darker base; pressed caps sink |
| ![dots](docs/images/style-dots.png)<br>**`dots`**: every key a circle | ![arcade](docs/images/style-arcade.png)<br>**`arcade`**: arcade buttons, and a lever that tilts with the arrow keys |
| ![retro](docs/images/style-retro.png)<br>**`retro`**: 8-bit pixel art with scanlines | ![ghost](docs/images/style-ghost.png)<br>**`ghost`**: only what you press, then it fades: good for streaming |
| ![glass](docs/images/style-glass.png)<br>**`glass`**: translucent caps with a rim, sheen and shadow | ![chiclet](docs/images/style-chiclet.png)<br>**`chiclet`**: thin flat laptop caps |
| ![aurora](docs/images/style-aurora.png)<br>**`aurora`**: one aurora across the board, Oryx colours on the rims | ![soft](docs/images/style-soft.png)<br>**`soft`**: keys softly raised from the surface |

`terminal`, `blueprint` and `aurora` keep their own colours whatever the
theme. **CRT filter** (`crt = true`): an old-monitor look over any style, with
scanlines, a soft bloom, slight colour fringing and darkened corners.

![classic without and with the CRT filter](docs/images/crt.png)

## Themes

`theme` picks the colours:

![the keyboard, nord, dracula and gruvbox themes](docs/images/themes.png)

- `keyboard` (the default): each key in the colour you gave it in Oryx, as the
  keyboard's own lights show it, on a neutral dark panel. Pressed keys light
  up near-white. (ZSA's stock layout above sets no colours.)
- `nord`, `dracula`, `gruvbox`: the popular colour schemes. Key colours snap
  to the closest colour in the scheme.
- `ghostty`: whatever theme Ghostty is set to, so the overlay matches your
  terminal, following it when you change it.
- Your own: a file in `~/.config/twikey/themes/`, named by its file name
  (`theme = "mine"` reads `~/.config/twikey/themes/mine`), or a path. A file
  with a built-in theme's name replaces that theme.

`key_colors` overrides the theme's choice: `oryx` shows Oryx key colours as
they are, `theme` snaps them to the theme. A theme file is `key = value`
lines with whole-line `#` comments:

```text
# ~/.config/twikey/themes/mine
background = #2e3440
foreground = #d8dee9
black = #3b4252
dim = #4c566a
red = #bf616a
green = #a3be8c
yellow = #ebcb8b
blue = #81a1c1
magenta = #b48ead
cyan = #88c0d0
key_colors = theme
```

`background` is the panel, `foreground` the labels, `black` shadows, `dim`
unlit and unmapped keys, and `cyan` pressed keys and the modifier chips; Oryx
key colours snap to red, green, yellow, blue and magenta. Colours a theme
leaves out keep Twikey's defaults. Terminal themes work as they are: their
numbered colours (`palette = 1=#bf616a`, with 8 as `dim`) are read, and
settings Twikey doesn't use are ignored, so a theme copied from Ghostty,
iTerm2 or a theme collection needs no editing. Saving the file updates the
overlay; a mistake keeps the current colours, and a notification names the
line. The built-in Nord, Dracula and Gruvbox colours come from those
projects, under their MIT licences ([`src/themes/NOTICE`](src/themes/NOTICE)).

## What the overlay shows

- **Labels** follow Keymapp: the tap action large, and a hold or double-tap
  action small underneath (for example `(` over `{`).
- **Other layers** emphasise the keys that layer defines; keys that fall
  through to the base layer are drawn faded. Off the base layer, a dot
  between the halves shows the layer's Oryx colour (or, without one, its
  keys' colour or a theme colour).
- **Modifier chips** (CTRL, SHIFT, ALT, META) in the header light up while
  held. `show_header = false` hides the header.
- **Tap afterglow:** released keys fade out over `tap_linger` seconds.
- **Key history** (`key_history = true`, off by default): a row of the keys
  you type, newest on the right, above or below the keyboard
  (`key_history_position`). Each key is drawn like its key on the board, with
  held modifiers in front (`Ctrl+S`), Shift showing what it types (`!`) and
  repeats counting up (`Backspace ×3`); the row fades out
  `key_history_linger` seconds after the last key. It shows everything you
  type, passwords too, so keep it off while streaming or screen-sharing.
- **The layout on the keyboard:** Oryx firmware reports its layout and
  revision, so the overlay shows exactly that revision from Keymapp's cache,
  even with several cached. Without a match it shows the newest revision of
  that layout, or else the newest of all; `--diagnose` says which.
- **Live reload:** a new layout revision, a flash, an edited theme or config
  all show up within about a second, no restart needed.

## Fighter (optional)

With `style = "arcade"` and `arcade_fighter = true`, a fighting-game character
stands between the halves and you play them by typing: the faster you type,
the heavier the attack, up to their special; arrows and h/j/k/l move them, a
down-then-sideways motion and any key fires the special, and Backspace lands a
hit on them. No character ships with Twikey: you bring your own sprites, and
`twikey --import-character FOLDER` turns a folder of frames into one.
[`docs/characters.md`](docs/characters.md) has the details.

## Current limitations

- The keyboard reports only the highest active layer, so transparency through
  several held layers at once isn't resolved.
- Labels come from Keymapp's cache, so a layout change shows up once Keymapp
  has cached the new revision (usually when it connects to the flashed
  keyboard).
- Without raw-HID reports, the overlay works from key codes: two keys sending
  the same code both light up, and layer changes aren't shown.
- Macros show their Oryx custom label, or `Macro`.

## More

- [`docs/setup.md`](docs/setup.md): setup, permissions and troubleshooting.
- [`docs/characters.md`](docs/characters.md): making fighter characters.
- [`docs/development.md`](docs/development.md): building, checking, how it
  works and why it's built this way.
- [`docs/architecture.md`](docs/architecture.md): a guide to the code.
- [`CHANGELOG.md`](CHANGELOG.md): what changed.

## License

MIT; see [LICENSE](LICENSE).
