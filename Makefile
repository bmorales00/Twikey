.PHONY: release check check-install dist parity clean sprites launcher install uninstall

DATA ?= $(or $(XDG_DATA_HOME),$(HOME)/.local/share)
# make install: into ~/.local by default, no root needed. Packagers pass
# PREFIX=/usr and DESTDIR.
PREFIX ?= $(HOME)/.local
# DESTDIR is for the paths below only. Make would export it (as set on the
# command line) to every command, and zig build installs under $DESTDIR/usr
# when it sees one, so its binary would miss zig-out/bin.
unexport DESTDIR
BINDIR = $(DESTDIR)$(PREFIX)/bin
SHAREDIR = $(DESTDIR)$(PREFIX)/share

# Twikey is built for speed, so every build here is ReleaseFast. Packagers
# can add flags: make install ZIG_BUILD="zig build -Doptimize=ReleaseFast …".
ZIG_BUILD = zig build -Doptimize=ReleaseFast

# The default symbol pictures, installed beside the binary's share folder.
SYMBOLS = $(wildcard symbols/*.png) symbols/README.md
# The built-in themes as files to copy (the binary has its own), and their
# licences.
THEMES = $(wildcard src/themes/*)

release:
	$(ZIG_BUILD)
	install -m 755 zig-out/bin/twikey twikey

check:
	zig fmt --check build.zig src
	zig build test

# Installs into a scratch DESTDIR as a package would (PREFIX=/usr) and checks
# every file lands, the launcher entry runs the installed binary, the binary
# starts, and uninstall removes it all.
INSTALL_CHECK = zig-out/install-check
check-install:
	rm -rf $(INSTALL_CHECK)
	$(MAKE) --no-print-directory install DESTDIR="$(CURDIR)/$(INSTALL_CHECK)" PREFIX=/usr
	test -x $(INSTALL_CHECK)/usr/bin/twikey
	test -f $(INSTALL_CHECK)/usr/share/icons/hicolor/scalable/apps/twikey.svg
	test -f $(INSTALL_CHECK)/usr/share/twikey/symbols/README.md
	test -f $(INSTALL_CHECK)/usr/share/twikey/config.example.toml
	test -f $(INSTALL_CHECK)/usr/share/twikey/themes/nord
	grep -qx 'Exec=/usr/bin/twikey --toggle' $(INSTALL_CHECK)/usr/share/applications/twikey.desktop
	$(INSTALL_CHECK)/usr/bin/twikey --version
	$(MAKE) --no-print-directory uninstall DESTDIR="$(CURDIR)/$(INSTALL_CHECK)" PREFIX=/usr
	test -z "$$(find $(INSTALL_CHECK) -type f)"
	rm -rf $(INSTALL_CHECK)

# The release tarball, as the release workflow publishes it:
# zig-out/dist/twikey-<arch>-linux.tar.gz and its .sha256. The binary is
# built for any CPU of the architecture (-Dcpu=baseline, where a normal build
# targets this machine's), stripped, and packed with what installing needs.
ARCH := $(shell uname -m)
DIST = twikey-$(ARCH)-linux
dist:
	$(ZIG_BUILD) -Dcpu=baseline
	rm -rf zig-out/dist
	install -Dm755 zig-out/bin/twikey zig-out/dist/$(DIST)/twikey
	strip zig-out/dist/$(DIST)/twikey
	install -m644 twikey.svg twikey.desktop.in config.example.toml README.md CHANGELOG.md LICENSE zig-out/dist/$(DIST)/
	install -m644 src/fonts/*-OFL.txt zig-out/dist/$(DIST)/
	install -Dm644 -t zig-out/dist/$(DIST)/symbols $(SYMBOLS)
	install -Dm644 -t zig-out/dist/$(DIST)/themes $(THEMES)
	tar -C zig-out/dist -czf zig-out/dist/$(DIST).tar.gz $(DIST)
	cd zig-out/dist && sha256sum $(DIST).tar.gz > $(DIST).tar.gz.sha256

# Renders every scenario in parity/scenarios.json and compares it pixel by
# pixel with parity/reference/ (local, not in git; see parity/README.md).
parity:
	zig build parity

clean:
	rm -rf .zig-cache zig-out

# The app-launcher entry and its icon, for this user, running the binary in
# this checkout. The icon goes into the hicolor theme, which every icon theme
# falls back to, so launchers, menus and notifications all find it by name.
launcher:
	install -Dm644 twikey.svg "$(DATA)/icons/hicolor/scalable/apps/twikey.svg"
	install -d "$(DATA)/applications"
	sed 's|@BIN@|$(CURDIR)/twikey|g' twikey.desktop.in > "$(DATA)/applications/twikey.desktop"
	-update-desktop-database "$(DATA)/applications"

# The binary, launcher entry, icon, default symbol pictures, themes and the
# example config, under PREFIX. The binary finds the pictures at
# ../share/twikey/symbols beside it; the themes and the example are only for
# copying.
install:
	$(ZIG_BUILD)
	install -Dm755 zig-out/bin/twikey "$(BINDIR)/twikey"
	install -Dm644 twikey.svg "$(SHAREDIR)/icons/hicolor/scalable/apps/twikey.svg"
	install -d "$(SHAREDIR)/applications"
	sed 's|@BIN@|$(PREFIX)/bin/twikey|g' twikey.desktop.in > "$(SHAREDIR)/applications/twikey.desktop"
	install -Dm644 -t "$(SHAREDIR)/twikey/symbols" $(SYMBOLS)
	install -Dm644 -t "$(SHAREDIR)/twikey/themes" $(THEMES)
	install -Dm644 config.example.toml "$(SHAREDIR)/twikey/config.example.toml"
	-[ -n "$(DESTDIR)" ] || update-desktop-database "$(SHAREDIR)/applications"

uninstall:
	rm -f "$(BINDIR)/twikey" "$(SHAREDIR)/applications/twikey.desktop" \
		"$(SHAREDIR)/icons/hicolor/scalable/apps/twikey.svg" \
		"$(SHAREDIR)/twikey/config.example.toml"
	rm -f $(addprefix "$(SHAREDIR)/twikey/symbols/",$(notdir $(SYMBOLS)))
	rm -f $(addprefix "$(SHAREDIR)/twikey/themes/",$(notdir $(THEMES)))
	-[ -n "$(DESTDIR)" ] || update-desktop-database "$(SHAREDIR)/applications"

# Re-cut every character's strips from its sheet, using sheets/*/cuts.json.
sprites:
	for recipe in sheets/*/cuts.json; do python3 tools/cut_strips.py "$$recipe" || exit 1; done
