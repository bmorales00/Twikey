<p align="center">
  <img src="twikey.svg" width="128" alt="Twikey's icon: two keycaps, one pressed and glowing red">
</p>

<h1 align="center">Twikey</h1>

<p align="center">A live Wayland overlay of your ZSA keyboard.</p>

<p align="center">
  <a href="https://github.com/bmorales00/Twikey/actions/workflows/check.yml"><img src="https://github.com/bmorales00/Twikey/actions/workflows/check.yml/badge.svg" alt="CI status"></a>
  <a href="https://github.com/bmorales00/Twikey/releases"><img src="https://img.shields.io/github/v/release/bmorales00/Twikey?include_prereleases" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT licence"></a>
</p>

Twikey draws your Moonlander, Voyager or Ergodox EZ on screen with your own
layout and lights up keys and layers as you type: handy while learning a
layout, for streams and screencasts, or just to see which layer you're on. It
stays above other windows, never takes focus or clicks, and sleeps when
nothing moves.

- **Your real layout:** every layer, with tap and hold labels, from Keymapp's
  cache: exactly the revision your keyboard runs.
- **Physical keys:** the switch you pressed, not just the character it sent,
  and the active layer, straight from the keyboard's firmware.
- **21 styles**, 7 filters (CRT, in-game CRT, glow, halftone, manga, foil and glitch),
  themes, symbols for keys like ⌫ and ⏎, split mode, auto-hide and a key
  history row.
- **Fast:** on screen about 30 ms after you toggle it, gone in about 5 ms.

The Voyager and Ergodox EZ support is built from ZSA's firmware data and
hasn't been tried on the hardware yet; reports are welcome.

## Install

**Prebuilt** (x86-64, glibc 2.36 or newer), into `~/.local`, no root needed:

```sh
curl -fsSL https://raw.githubusercontent.com/bmorales00/Twikey/master/install.sh | sh
```

The [script](install.sh) downloads the latest release, checks its SHA-256 and
installs the binary, launcher entry and icon. Run it again to update, or end
the command with `sh -s -- --uninstall` to remove Twikey.

**From source**, with Zig 0.17 and the development files of `wayland`,
`wayland-protocols`, `cairo`, `freetype` and `sqlite` (plus `pkgconf`): `make install`
(into `~/.local`; packagers use `PREFIX=/usr DESTDIR=…`).

## Getting started

Twikey needs a Wayland compositor with layer-shell (Hyprland, Sway, river, KDE
Plasma, niri and most others; not GNOME or X11) and a ZSA keyboard with a
layout from Oryx.

1. Join the `input` group: `sudo usermod -aG input $USER`, then log out and
   back in.
2. Set up ZSA's udev rules, if [Keymapp](https://www.zsa.io/keymapp) doesn't
   already work, and open Keymapp once with the keyboard connected so it
   caches your layout.
3. Run `twikey --diagnose` to check the keyboard, layout, permissions and
   monitors.
4. Search for **Twikey** in your app launcher.

[`docs/setup.md`](docs/setup.md) explains each step, with troubleshooting.

## Usage

The launcher entry runs `twikey --toggle`: select it once to show the
overlay, again to close it. The same command works as a keyboard shortcut
(Hyprland: `bind = SUPER, M, exec, twikey --toggle`); `twikey --start` only
ever shows it.

To start it at login, run `twikey --autostart on` (`off` undoes it). That
adds an entry to `~/.config/autostart`, which most desktops and session
managers read; with plain Hyprland or Sway, add `twikey --start` to the
compositor's config instead (`exec-once`, `exec`).

## Settings

Twikey needs no config file: its defaults are built in, and neither the
install nor the first start creates one. To change something, create
`~/.config/twikey/config.toml` with `key = value` lines, only for the
settings you want different. [`config.example.toml`](config.example.toml),
installed as `~/.local/share/twikey/config.example.toml` (`/usr/share/twikey/`
from a package), shows the common ones at their defaults. Saving the file updates the
running overlay, and a mistake keeps the current settings, with a
notification naming the line. Every setting also works as a flag
(`--auto-hide-delay 2`), and `twikey --help` lists them all.

- **Size and place:** `width`, `height`, `position` (`top-left` …
  `bottom-right`, `center`), `margin`, and `monitor`: a connector name
  (`DP-1`) or part of the monitor's description (`twikey --diagnose` lists
  them). The overlay follows monitors as they come and go.
- **Split mode** (`split = true`): each half against its own screen edge.
- **Auto-hide** (`auto_hide = true`): hidden on the base layer, shown on other
  layers and for `auto_hide_delay` after typing, fading over
  `auto_hide_fade`.
- **Ghost mode** (`ghost = "original"`): in any style, keys show only while pressed,
  without the panel. `"ripple"` adds a ripple of light around each press.
- **Look:** `style`, `filter`, `theme`, `key_colors`, `opacity`,
  `background_opacity`, `show_header`, `show_layer_name`, `tap_linger`.
- **Symbols** (`key_symbols`, on by default): Space, Enter, Backspace, Shift,
  Meta, the arrows and media keys as icons instead of words, and layer keys
  as a stack of layers with the layer's number. Any of them can be replaced
  with a picture of your own
  ([`docs/symbols.md`](docs/symbols.md)).
- **Key history** (`key_history = true`): a row of the keys you type, with
  modifiers (`Ctrl+S`) and repeats (`Backspace ×3`). It shows passwords too,
  so keep it off while streaming.

## Styles

Shown with ZSA's stock layout in the default theme, W, A, Space and Tab held.

| | |
|---|---|
| ![classic](docs/images/style-classic.png)<br>**`classic`**: filled caps, outlined in each key's Oryx colour | ![outline](docs/images/style-outline.png)<br>**`outline`**: outlines only |
| ![flat](docs/images/style-flat.png)<br>**`flat`**: soft tiles | ![labels](docs/images/style-labels.png)<br>**`labels`**: floating labels, no key shapes |
| ![neon](docs/images/style-neon.png)<br>**`neon`**: glowing outlines and labels | ![neon2](docs/images/style-neon2.png)<br>**`neon2`**: fainter neon until pressed, with a ripple of light spreading from each press |
| ![terminal](docs/images/style-terminal.png)<br>**`terminal`**: monospace cells in phosphor green | ![blueprint](docs/images/style-blueprint.png)<br>**`blueprint`**: dashed technical drawing |
| ![keycap](docs/images/style-keycap.png)<br>**`keycap`**: 3D caps that sink when pressed | ![dots](docs/images/style-dots.png)<br>**`dots`**: every key a circle |
| ![arcade](docs/images/style-arcade.png)<br>**`arcade`**: arcade buttons and a lever for the arrows | ![retro](docs/images/style-retro.png)<br>**`retro`**: 8-bit pixel art |
| ![glass](docs/images/style-glass.png)<br>**`glass`**: translucent caps with a sheen | ![chiclet](docs/images/style-chiclet.png)<br>**`chiclet`**: thin flat laptop caps |
| ![aurora](docs/images/style-aurora.png)<br>**`aurora`**: one aurora across the board | ![soft](docs/images/style-soft.png)<br>**`soft`**: keys softly raised from the surface |
| ![grimoire](docs/images/style-grimoire.png)<br>**`grimoire`**: a dark-fantasy spellbook, pressed keys burning like embers (shown in its own `grimoire` theme) | ![overdrive](docs/images/style-overdrive.png)<br>**`overdrive`**: fighting-game steel; your left hand is player one, your right player two (shown in its own `overdrive` theme) |
| ![liquid](docs/images/style-liquid.png)<br>**`liquid`**: drops of clear glass that melt together when pressed side by side ([real refraction](docs/themes.md#liquid-glass-in-hyprland) with a Hyprland plugin) | ![darknessflame](docs/images/style-darknessflame.png)<br>**`darknessflame`**: rough black ink, drawn like an old anime cel; held keys burn with black flame (shown in its own `darknessflame` theme) |
| ![eclipse](docs/images/style-eclipse.png)<br>**`eclipse`**: black iron cut in pen strokes, under a black sun; pressed keys turn red and throw a burst of it (shown in its own `eclipse` theme) |  |

## Filters

`filter = "…"` adds an effect over the whole picture, with any style (shown
over `classic`):

| | |
|---|---|
| ![crt](docs/images/filter-crt.png)<br>**`crt`**: scanlines, bloom and colour fringing | ![crt-ingame](docs/images/filter-crt-ingame.png)<br>**`crt-ingame`**: a modern game's old screen: fine scanlines, a slight bulge, colours splitting towards the edges |
| ![glow](docs/images/filter-glow.png)<br>**`glow`**: a soft halo of light | ![halftone](docs/images/filter-halftone.png)<br>**`halftone`**: comic-print dots, with sharp labels |
| ![manga](docs/images/filter-manga.png)<br>**`manga`**: black ink and screentone on white paper | ![foil](docs/images/filter-foil.png)<br>**`foil`**: holographic rainbow metal |
| ![glitch](docs/images/filter-glitch.png)<br>**`glitch`**: a short burst of glitches on each key press |  |

## Themes

![the keyboard, nord, dracula, gruvbox, grimoire, overdrive, darknessflame and eclipse themes](docs/images/themes.png)

`theme` picks the colours: `keyboard` (the default: each key in the colour
you gave it in Oryx, on a neutral panel), `nord`, `dracula`, `gruvbox`,
`grimoire`, `overdrive`, `darknessflame`, `eclipse`, `ghostty` (whatever Ghostty
uses), or your own file in `~/.config/twikey/themes/`; terminal themes work as they are.
To add one, copy a built-in theme and use it by its name:
[`docs/themes.md`](docs/themes.md) shows how.

## Fighter (optional)

With `style = "arcade"` and `arcade_fighter = true`, a fighting-game character
stands between the halves and fights as you type: the faster you type, the
heavier the move. No character ships with Twikey; bring your own sprites
([`docs/characters.md`](docs/characters.md)).

## Limitations

- Labels come from Keymapp's cache, so a new layout shows up once Keymapp has
  cached it.
- Without the keyboard's raw-HID reports, two keys sending the same code both
  light up, and layer changes aren't shown.
- Only the highest active layer is known, so transparency through several
  held layers isn't resolved.

## Documentation

- [`docs/setup.md`](docs/setup.md): setup, permissions, troubleshooting.
- [`docs/themes.md`](docs/themes.md): adding a theme.
- [`docs/symbols.md`](docs/symbols.md): symbols, and pictures of your own.
- [`docs/characters.md`](docs/characters.md): fighter characters.
- [`docs/development.md`](docs/development.md): building, releasing, how it
  works.
- [`docs/architecture.md`](docs/architecture.md): a guide to the code.
- [`CHANGELOG.md`](CHANGELOG.md).

## License

MIT; see [LICENSE](LICENSE).
