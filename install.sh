#!/bin/sh
# Installs Twikey's latest release into ~/.local (no root needed):
#
#   curl -fsSL https://raw.githubusercontent.com/bmorales00/Twikey/master/install.sh | sh
#
# It downloads the release tarball from GitHub, checks it against its
# published SHA-256, and installs the binary, the app-launcher entry, the
# icon, default symbol pictures and an example config (for reading; Twikey
# needs no config file). Run it again to update; pass --uninstall to remove it all.
#
#   TWIKEY_VERSION=v1.0.0   install that release instead of the latest
#   PREFIX=/some/where      install there instead of ~/.local
set -eu

repo="bmorales00/Twikey"
prefix="${PREFIX:-$HOME/.local}"
data="${XDG_DATA_HOME:-$HOME/.local/share}"
[ "$prefix" = "$HOME/.local" ] || data="$prefix/share"
binary="$prefix/bin/twikey"
entry="$data/applications/twikey.desktop"
icon="$data/icons/hicolor/scalable/apps/twikey.svg"
# Default symbol pictures, where the binary looks: ../share/twikey/symbols.
pictures="$prefix/share/twikey/symbols"
example="$prefix/share/twikey/config.example.toml"
# The built-in themes as files to copy; the binary has its own.
themes="$prefix/share/twikey/themes"

say() { printf '%s\n' "$*"; }
fail() { say "twikey install: $*" >&2; exit 1; }

if [ "${1:-}" = "--uninstall" ]; then
    rm -f "$binary" "$entry" "$icon" "$pictures"/*.png "$pictures/README.md" "$example"
    for theme in keyboard nord dracula gruvbox grimoire overdrive darknessflame eclipse NOTICE; do rm -f "$themes/$theme"; done
    command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" 2>/dev/null || true
    say "Twikey removed. Your settings in ~/.config/twikey are left as they are."
    exit 0
fi

[ "$(uname -s)" = Linux ] || fail "Twikey runs on Linux only."
arch="$(uname -m)"
[ "$arch" = x86_64 ] || fail "there's no prebuilt binary for $arch yet; build from source: https://github.com/$repo#install"
command -v curl >/dev/null || fail "curl is needed."
command -v sha256sum >/dev/null || fail "sha256sum is needed."

asset="twikey-$arch-linux.tar.gz"
if [ -n "${TWIKEY_VERSION:-}" ]; then
    url="https://github.com/$repo/releases/download/$TWIKEY_VERSION/$asset"
else
    url="https://github.com/$repo/releases/latest/download/$asset"
fi

work="$(mktemp -d)"
[ -d "$work" ] || fail "can't make a temporary folder."
trap 'rm -rf -- "$work"' EXIT

say "Downloading $url"
curl -fsSL -o "$work/$asset" "$url" || fail "download failed."
curl -fsSL -o "$work/$asset.sha256" "$url.sha256" || fail "checksum download failed."
(cd "$work" && sha256sum -c --quiet "$asset.sha256") || fail "the download doesn't match its checksum."
tar -xzf "$work/$asset" -C "$work"
unpacked="$work/twikey-$arch-linux"

# The libraries Twikey links: wayland, cairo, freetype and sqlite, present on most
# desktops already.
missing="$(ldd "$unpacked/twikey" 2>/dev/null | awk '/not found/ { printf " %s", $1 }')"
[ -z "$missing" ] || fail "missing libraries:$missing. Install your distribution's wayland, cairo, freetype and sqlite packages, then run this again."

install -Dm755 "$unpacked/twikey" "$binary"
install -Dm644 "$unpacked/twikey.svg" "$icon"
for file in "$unpacked"/symbols/*; do
    [ -e "$file" ] && install -Dm644 "$file" "$pictures/${file##*/}"
done
for file in "$unpacked"/themes/*; do
    [ -e "$file" ] && install -Dm644 "$file" "$themes/${file##*/}"
done
install -Dm644 "$unpacked/config.example.toml" "$example"
mkdir -p "$(dirname "$entry")"
sed "s|@BIN@|$binary|g" "$unpacked/twikey.desktop.in" > "$entry"
command -v update-desktop-database >/dev/null && update-desktop-database "$data/applications" 2>/dev/null || true

say "Installed $("$binary" --version) to $binary."
case ":$PATH:" in
    *":$prefix/bin:"*) ;;
    *) say "Note: $prefix/bin isn't on your PATH; add it to run \`twikey\` from a terminal." ;;
esac
say "Next: check your setup with \`twikey --diagnose\` (https://github.com/$repo/blob/master/docs/setup.md),"
say "then search for Twikey in your app launcher."
