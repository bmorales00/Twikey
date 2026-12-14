# Changelog

All notable changes to Twikey. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

### Added

- The `neon2` style: neon, fainter until a key is pressed, with ghost2's
  ripple of light spreading from each press.
- Layer keys show a layer icon (two stacked rhombuses, as in Keymapp) with
  the layer's number in it, instead of `MO L1`; keys that toggle or switch
  layers keep their kind (`TG`, `TO`, `OSL`, `DF`) in front. `key_symbols =
  false` keeps the words.
- Symbols for the keypad's arithmetic keys: + − × ÷ (`plus.png`,
  `minus.png`, `multiply.png`, `divide.png` replace them). With
  `key_symbols = false` they, and the keypad's dot, read `+ - * / .`
  instead of `Kp Plus` and the like.
- The install script and `make install` put an example config in
  `share/twikey/config.example.toml`, for reading; Twikey still needs no
  config file.

## [1.0.0] - not yet released

The first public release; release candidates: 1.0.0-rc.1.

### Added

- A live Wayland overlay of ZSA keyboards (Moonlander; Voyager and Ergodox EZ
  built from ZSA's firmware data) with the layout from Keymapp's cache,
  picking the exact revision the keyboard runs.
- Physical key positions and the active layer from Oryx's raw-HID reports,
  with key codes from evdev as the fallback.
- 17 styles and a CRT filter, including `ghost2`, where a ripple of light
  spreads from each press; themes (`keyboard` with your Oryx key colours,
  Nord, Dracula, Gruvbox, Ghostty's, or your own files, which can be terminal
  themes as they are).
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
- Symbols for keys like Space, Enter, Backspace, Shift, Meta, the arrows and
  media keys (`key_symbols`, on by default), on the keyboard and in the key
  history; any can be replaced by a PNG of your own in
  `~/.config/twikey/symbols/`, drawn in the label's colour.
- `--diagnose` and `--check-physical` for setup checks.
- Prebuilt x86-64 binaries on each release, and an install script
  (`install.sh`).
