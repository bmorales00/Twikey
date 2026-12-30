# Changelog

All notable changes to Twikey. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- `style = "darknessflame"`, with a theme of the same name: keys brushed in
  rough black ink, drawn like an old anime cel. A held key burns with black
  flame, which dies down when you let go.
- `style = "eclipse"`, with a theme of the same name: black iron keys cut in
  pen strokes, like an old ink drawing. A pressed key turns red and throws a
  burst of it, and a black sun hangs between the halves over the layer's name.
- The built-in themes are installed as files, in `~/.local/share/twikey/themes/`,
  to copy and change. They all list the same colours in the same order, with
  notes on what each one colours.

### Changed

- A misspelled name in a theme file is an error that names its line, instead of
  being ignored. Terminal themes still work as they are.

## [1.1.0] - 2026-12-26

If your `config.toml` uses any of the settings renamed or removed below, change
them when you update: the old names are errors now.

### Added

- `filter`: an effect over the whole picture, with any style. Besides `crt`
  there are `crt-ingame` (a modern game's old screen: fine scanlines, a
  slight bulge, colours splitting towards the edges), `glow` (a soft halo),
  `halftone` (comic-print dots with sharp labels), `manga` (black ink and
  screentone on white paper), `foil` (holographic rainbow metal) and `glitch`
  (a short burst of glitches on each key press).
- `style = "grimoire"`: a dark-fantasy spellbook, with crooked gold frames and
  pressed keys that burn like embers; and a `grimoire` theme in its colours.
  Its font, Almendra (SIL Open Font License), is built in. Released keys die
  down like embers.
- `style = "overdrive"`: fighting-game steel. Presses are red on the left half
  and blue on the right, and the layer's number sits in a gear. With an
  `overdrive` theme, and the fonts Russo One and Metal Mania (SIL Open Font
  License) built in.
- `style = "liquid"`: drops of clear glass under one light. Pressed keys fill
  with colour from the middle, and neighbours melt together.
- `show_layer_name`: a layer's name for a moment on switching to it, in any
  style. `grimoire` and `overdrive` have their own way.
- `ghost`: keys show only while pressed, in any style (`original`), with a ripple
  of light around each press if you like (`ripple`).

### Changed

- The CRT filter is now `filter = "crt"`, instead of `crt = true`.
- Settings that only work with `auto_hide` say so: `hide_delay` is now
  `auto_hide_delay`, `fade` is `auto_hide_fade`, and `show_on_keypress` is
  `auto_hide_show_on_keypress`.
- `layer` is now `initial_layer`, and `layout_db` is `keymapp_db`.
- Twikey now needs the `freetype` library itself; Cairo already did, so it is
  installed wherever Twikey ran before.

### Removed

- The `ghost` and `ghost2` styles: use `ghost = "original"` or
  `ghost = "ripple"`, with any style.

## [1.0.1] - 2026-12-13

### Changed

- The keypad's + - * / keys show their characters, as Keymapp does, instead
  of icons.

### Fixed

- Layouts cached by current Keymapp (in `~/.cache/io.zsa.keymapp/layouts/`)
  are read. Before, only older Keymapp's database was, so a layout flashed
  with a newer Keymapp never showed up.

## [1.0.0] - 2026-12-13

The first public release; release candidates: 1.0.0-rc.1.

### Added

- A live Wayland overlay of ZSA keyboards (Moonlander; Voyager and Ergodox EZ
  built from ZSA's firmware data) with the layout from Keymapp's cache,
  picking the exact revision the keyboard runs.
- Physical key positions and the active layer from Oryx's raw-HID reports,
  with key codes from evdev as the fallback.
- 18 styles and a CRT filter, including `ghost2` and `neon2`, where a ripple
  of light spreads from each press; themes (`keyboard` with your Oryx key
  colours, Nord, Dracula, Gruvbox, Ghostty's, or your own files, which can be
  terminal themes as they are).
- Split mode, auto-hide with fades, tap afterglow, a key history row, modifier
  chips and a layer indicator.
- `monitor` to pick a monitor; the overlay follows monitors as they come and
  go.
- `--toggle` and `--start` for launchers and shortcuts, `--autostart on|off`
  to start at login, and a launcher entry with an icon.
- Live reload of the layout, theme and config, with notifications for
  mistakes.
- An optional arcade fighter played by typing, with `--import-character` to
  make characters from loose frames and Python tools for sprite sheets.
- Symbols for keys like Space, Enter, Backspace, Shift, Meta, the arrows,
  media keys and the keypad's + − × ÷ (`key_symbols`, on by default), on the
  keyboard and in the key history; any can be replaced by a PNG of your own
  in `~/.config/twikey/symbols/`, drawn in the label's colour. Layer keys
  show a layer icon with the layer's number.
- `--diagnose` and `--check-physical` for setup checks.
- Prebuilt x86-64 binaries on each release, and an install script
  (`install.sh`). No config file is needed; an example is installed in
  `share/twikey/config.example.toml`.
