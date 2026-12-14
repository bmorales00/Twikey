# Symbols

With `key_symbols = true` (the default), keys like Space, Enter and
Backspace show symbols instead of words, on the keyboard and in the key
history (`Ctrl+⌫`). The symbols are small vector icons drawn by Twikey, so
they look the same whatever fonts are installed, and they take each label's
colour, so they suit every theme and style. `key_symbols = false` brings the
words back.

Layer keys show a stack of two rhombuses with the layer's number in the top
one. A key you hold for the layer (`MO`) shows just the icon; keys that
toggle or switch layers keep their kind in front (`TG`, `TO`, `OSL`, `DF`).

The keypad's arithmetic keys show + − × ÷; the plain `-` and `/` keys keep
their characters, as they type hyphens and paths too.

Ctrl, Alt and Esc stay as words: their symbols (⌃ ⌥ ⎋) are Mac conventions
few Linux users would recognise.

## Pictures of your own

Any symbol can be replaced by a PNG in `~/.config/twikey/symbols/`, named
after it:

| File | Key |
|---|---|
| `space.png` | Space |
| `enter.png` | Enter |
| `backspace.png` | Backspace |
| `delete.png` | Delete |
| `tab.png` | Tab |
| `shift.png` | Shift |
| `caps_lock.png` | Caps Lock |
| `meta.png` | Meta (Super) |
| `left.png`, `right.png`, `up.png`, `down.png` | the arrows |
| `volume_up.png`, `volume_down.png`, `mute.png` | volume |
| `play_pause.png`, `stop.png`, `next.png`, `previous.png` | media |
| `plus.png`, `minus.png`, `multiply.png`, `divide.png` | the keypad's + − × ÷ |

The layer icon has no picture of its own: its number is part of it.

A picture is drawn like the built-in symbols, as a one-colour shape in the
label's colour, so it blends in with the theme: a mostly dark picture keeps
its dark parts and loses its light ones (a dark figure with a light belly
keeps the belly as a see-through detail), a mostly light picture the other
way round. Transparent edges stay soft.

Saving, replacing or deleting a picture updates the overlay. A file that
isn't a PNG Twikey can read (an SVG renamed `.png`, say) is skipped with a
notification, and `twikey --diagnose` lists the pictures in use.

Pictures are looked for in your folder first, then among the defaults
installed with Twikey (`<prefix>/share/twikey/symbols`, from the repository's
[`symbols/`](../symbols/) folder); a symbol without a picture keeps its
built-in icon. To carry your pictures to other machines, keep
`~/.config/twikey/` with your other dotfiles.
