# Themes

`theme` in `~/.config/twikey/config.toml` picks the overlay's colours:

- `keyboard` (the default): each key in the colour you gave it in Oryx, as the
  keyboard's own lights show it, on a neutral dark panel. Pressed keys light
  up near-white.
- `nord`, `dracula`, `gruvbox`: the popular colour schemes. Key colours snap
  to the closest colour in the scheme.
- `grimoire`: midnight blue, old gold and ember red, made for
  `style = "grimoire"`.
- `overdrive`: black steel, blood red and arcade amber, made for
  `style = "overdrive"`.
- `darknessflame`: black ink, paper white and violet fire, made for
  `style = "darknessflame"`.
- `eclipse`: bone ink on black iron and one hot red, made for
  `style = "eclipse"`. Its key colours are muted, so only pressed keys are red.
- `ghostty`: whatever theme Ghostty is set to, following it when you change
  it.
- Your own: a file in `~/.config/twikey/themes/`, named by its file name
  (`theme = "mine"` reads `~/.config/twikey/themes/mine`), or a path. A file
  with a built-in theme's name replaces that theme.

`key_colors` overrides a theme's choice: `oryx` shows Oryx key colours as
they are, `theme` snaps them to the theme's colours. If a theme can't be
loaded, the default stands in, always with the Oryx colours.

## Adding your own

The built-in themes are installed as files in `~/.local/share/twikey/themes/`
(`/usr/share/twikey/themes/` from a package). Copy one, under any name:

```sh
mkdir -p ~/.config/twikey/themes
cp ~/.local/share/twikey/themes/nord ~/.config/twikey/themes/mine
```

Change its colours, and use it by its name in `config.toml`:

```toml
theme = "mine"
```

The installed files are only for copying: Twikey has its own, so editing them
there changes nothing. They all have the same lines, in the same order:

```text
background = #2e3440
black = #3b4252
dim = #4c566a
foreground = #d8dee9
cyan = #88c0d0
red = #bf616a
green = #a3be8c
yellow = #ebcb8b
blue = #81a1c1
magenta = #b48ead
key_colors = theme
```

| Name | What it colours |
|---|---|
| `background` | the panel behind the keys, and the labels of pressed keys |
| `black` | key faces and shadows |
| `dim` | keys without a colour or a use |
| `foreground` | labels |
| `cyan` | pressed keys and the modifier chips |
| `red`, `green`, `yellow`, `blue`, `magenta` | the keys' own colours: each Oryx colour becomes the closest of these, or of `cyan` |
| `key_colors` | `theme` for that, or `oryx` to show Oryx colours exactly as set |

Some styles use the key colours for more: `grimoire`'s frames are `yellow`, and
`overdrive`'s pressed keys are `red` on the left and `blue` on the right.
`darknessflame`'s black flames are edged in `cyan`, with smoke between `dim`
and `foreground`. `eclipse`'s pressed keys, their bursts and its sun are all
`cyan`.

For labels that read well, keep `foreground` far from `black`, and `cyan` far
from `background`.

Colours are written `#rrggbb`, and comments (`#`) go on lines of their own.
Colours left out keep Twikey's defaults. Terminal themes work as they are:
their numbered colours (`palette = 1=#bf616a`; 0–6 are black to cyan, 8 is
`dim`) are read and their other settings ignored, so one from Ghostty or a
theme collection needs no editing.

Saving the file updates the overlay. A mistake, a misspelled name included,
keeps the current colours, and a notification names the line.

The `terminal`, `blueprint` and `aurora` styles keep their own colours
whatever the theme. The built-in Nord, Dracula and Gruvbox colours come from
those projects, under their MIT licences
([`../src/themes/NOTICE`](../src/themes/NOTICE)).

## Liquid glass in Hyprland

`style = "liquid"` draws its glass itself, on any desktop. An overlay can't see
what is behind it, though, so only the compositor can bend that. In Hyprland the
[hyprglass](https://github.com/hyprnux/hyprglass) plugin does; let it follow
Twikey's keys with a rule in its Lua config:

```lua
hyprglass.config({ layers = { enabled = true } })
hyprglass.layer("twikey", { mask_mode = "contour", mask_threshold = 0.1 })
```

Set `background_opacity = 0`, or the whole panel turns to glass. The rule is for
all of Twikey, so other styles get glass behind their keys too.
