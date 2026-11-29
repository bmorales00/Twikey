.PHONY: release check check-install parity clean sprites launcher install uninstall

DATA ?= $(or $(XDG_DATA_HOME),$(HOME)/.local/share)
# make install: into ~/.local by default, no root needed. Packagers pass
# PREFIX=/usr and DESTDIR.
PREFIX ?= $(HOME)/.local
BINDIR = $(DESTDIR)$(PREFIX)/bin
SHAREDIR = $(DESTDIR)$(PREFIX)/share

# Twikey is built for speed, so every build here is ReleaseFast.
ZIG_BUILD = zig build -Doptimize=ReleaseFast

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
	grep -qx 'Exec=/usr/bin/twikey --toggle' $(INSTALL_CHECK)/usr/share/applications/twikey.desktop
	$(INSTALL_CHECK)/usr/bin/twikey --version
	$(MAKE) --no-print-directory uninstall DESTDIR="$(CURDIR)/$(INSTALL_CHECK)" PREFIX=/usr
	test -z "$$(find $(INSTALL_CHECK) -type f)"
	rm -rf $(INSTALL_CHECK)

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

# The binary, launcher entry and icon, under PREFIX.
install:
	$(ZIG_BUILD)
	install -Dm755 zig-out/bin/twikey "$(BINDIR)/twikey"
	install -Dm644 twikey.svg "$(SHAREDIR)/icons/hicolor/scalable/apps/twikey.svg"
	install -d "$(SHAREDIR)/applications"
	sed 's|@BIN@|$(PREFIX)/bin/twikey|g' twikey.desktop.in > "$(SHAREDIR)/applications/twikey.desktop"
	-[ -n "$(DESTDIR)" ] || update-desktop-database "$(SHAREDIR)/applications"

uninstall:
	rm -f "$(BINDIR)/twikey" "$(SHAREDIR)/applications/twikey.desktop" \
		"$(SHAREDIR)/icons/hicolor/scalable/apps/twikey.svg"
	-[ -n "$(DESTDIR)" ] || update-desktop-database "$(SHAREDIR)/applications"

# Re-cut every character's strips from its sheet, using sheets/*/cuts.json.
sprites:
	for recipe in sheets/*/cuts.json; do python3 tools/cut_strips.py "$$recipe" || exit 1; done
