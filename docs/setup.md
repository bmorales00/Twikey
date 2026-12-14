# Setting up Twikey

Twikey needs three things from your system: a Wayland compositor it can draw
an overlay on, your keyboard's layout (from Keymapp), and permission to read
the keyboard. `twikey --diagnose` checks all of them without opening the
overlay; run it whenever something doesn't show up as expected.

## A compositor with layer-shell

The overlay is a Wayland "layer surface", the kind panels and docks use, so it
needs a compositor that supports the `wlr-layer-shell` protocol: Hyprland,
Sway, river, KDE Plasma, niri, Wayfire and most other wlroots-based ones.
GNOME doesn't support it, and X11 sessions aren't supported. If the
compositor lacks it, Twikey says so when it starts.

## Your layout, from Keymapp

Twikey doesn't talk to Oryx: it reads the layout Keymapp keeps in its local
cache, read-only: `~/.cache/io.zsa.keymapp/layouts/` from current Keymapp,
or `~/.config/.keymapp/keymapp.sqlite3` from older versions. Install
[Keymapp](https://www.zsa.io/keymapp) and open it once with the keyboard
connected, so it caches your layout. After that Keymapp doesn't need to run;
you only need it again to flash a new layout, which is also when it caches
the new revision (Twikey picks it up by itself).

Until a layout is cached, the overlay shows blank keys and a notification
says what to do. Your firmware should come from Oryx: its layout and
revision are how Twikey finds the right layout, and its raw-HID reports are
how it knows which physical key you pressed and which layer is active.

## Permission to read the keyboard

Twikey reads the keyboard two ways, and each needs a permission.

**Key codes, through `/dev/input`:** your user needs to be in the `input`
group:

```sh
sudo usermod -aG input $USER
```

then log out and back in. Without it, a notification says Twikey can't read
your keyboard.

**Physical keys and layers, through raw HID (`/dev/hidraw*`):** this is the
same access Keymapp needs, granted by ZSA's udev rules. If Keymapp works for
you, it's already set up. Otherwise follow ZSA's
[Linux setup guide](https://github.com/zsa/wally/wiki/Linux-install): it adds
`/etc/udev/rules.d/50-zsa.rules`, whose rule for ZSA's keyboards is

```text
KERNEL=="hidraw*", ATTRS{idVendor}=="3297", MODE="0664", GROUP="plugdev"
```

and puts your user in the `plugdev` group (then log out, or reboot if that
isn't enough). Without raw HID, the overlay still works from key codes (the
header says `LIVE` instead of `PHYSICAL`), but it can't tell which of two
keys sending the same code you pressed, and it doesn't see layer changes.

## Checking it

```sh
twikey --diagnose
```

prints the keyboard and its firmware, the config file (or "none, using
defaults": no file is needed), the layout it picked
and why, the theme, how many keyboard interfaces it can read, raw-HID access,
your monitors and whether autostart is on. Then:

```sh
twikey --check-physical
```

listens to the raw-HID reports for 20 seconds; press some keys and change
layers, and it prints each one. It sends the keyboard one command, Oryx's
"connect", which starts the reports (Keymapp sends the same); it never sends
lighting, layer or firmware commands.

## Troubleshooting

- **Blank keys:** Keymapp hasn't cached a layout for this keyboard yet, or the
  firmware isn't from Oryx. `--diagnose` shows which layout it found.
- **Keys don't light up:** not in the `input` group (log out after adding
  yourself), or no ZSA keyboard connected.
- **The header says `LIVE · 4 HID`, not `PHYSICAL`:** no raw-HID access (see
  above), or firmware without Oryx's raw-HID module.
- **No overlay at all:** the compositor lacks layer-shell, or the overlay is
  auto-hidden (`auto_hide = true` hides it on the base layer). An overlay
  started from the launcher logs to `$XDG_RUNTIME_DIR/twikey/overlay.log`.
- **A setting doesn't take effect:** a mistake in `config.toml` keeps the old
  settings; the notification (and the log) says which line.
