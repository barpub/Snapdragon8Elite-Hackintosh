BIN := piano-pen-daemon
PREFIX ?= $(HOME)/.local/bin
PLIST := org.piano.pen.daemon.plist
AGENTS := $(HOME)/Library/LaunchAgents

FRAMEWORKS := -framework Foundation -framework CoreBluetooth -framework IOBluetooth -framework IOKit -framework ApplicationServices -framework CoreGraphics
CFLAGS := -fobjc-arc -O2 -Wall -Wextra -Werror

.PHONY: all build install uninstall clean status

all: build

build: $(BIN)

$(BIN): PianoPenDaemon.m
	clang $(CFLAGS) PianoPenDaemon.m $(FRAMEWORKS) -o $(BIN)

install: build
	mkdir -p "$(PREFIX)" "$(AGENTS)"
	cp $(BIN) "$(PREFIX)/$(BIN)"
	sed "s|__BIN_PATH__|$(PREFIX)/$(BIN)|g" $(PLIST) > "$(AGENTS)/$(PLIST)"
	launchctl unload "$(AGENTS)/$(PLIST)" 2>/dev/null || true
	launchctl load "$(AGENTS)/$(PLIST)"
	@echo "Installed $(PREFIX)/$(BIN) and loaded $(AGENTS)/$(PLIST)"

uninstall:
	launchctl unload "$(AGENTS)/$(PLIST)" 2>/dev/null || true
	rm -f "$(AGENTS)/$(PLIST)" "$(PREFIX)/$(BIN)"

status: build
	./$(BIN) --status

clean:
	rm -f $(BIN)
