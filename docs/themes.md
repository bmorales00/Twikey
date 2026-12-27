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
- `nocturne`: hot magenta, maroon stone, silver and acid green, made for
  `style = "nocturne"`.
- `ghostty`: whatever theme Ghostty is set to, following it when you change
  it.
- Your own: a file in `~/.config/twikey/themes/`, named by its file name
  (`theme = "mine"` reads `~/.config/twikey/themes/mine`), or a path. A file
  with a built-in theme's name replaces that theme.

`key_colors` overrides a theme's choice: `oryx` shows Oryx key colours as
they are, `theme` snaps them to the theme's colours. If a theme can't be
loaded, the default stands in, always with the Oryx colours.

## Writing a theme

A theme file is `key = value` lines, with `#` comments on lines of their own:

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

| Key | Used for |
|---|---|
| `background` | the panel behind the keys |
| `foreground` | labels |
| `black` | shadows, terminal cells |
| `dim` | unlit and unmapped keys |
| `red`, `green`, `yellow`, `blue`, `magenta` | the colours Oryx key colours snap to |
| `cyan` | pressed keys and the modifier chips |
| `key_colors` | `oryx` or `theme`, as above |

Colours a theme leaves out keep Twikey's defaults. Terminal themes work as
they are: their numbered colours (`palette = 1=#bf616a`; 0–6 are black to
cyan, 8 is `dim`) are read, and settings Twikey doesn't use are ignored, so a
theme copied from Ghostty, iTerm2 or a theme collection needs no editing.

Saving the file updates the overlay. A mistake keeps the current colours,
and a notification names the line.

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
