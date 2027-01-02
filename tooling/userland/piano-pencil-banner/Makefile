.PHONY: build install uninstall demo clean

build:
	@./scripts/build.sh

install: build
	@./scripts/install.sh

uninstall:
	@./scripts/uninstall.sh

demo: build
	@./build/PianoPencilBanner.app/Contents/MacOS/PianoPencilBanner --demo --once

clean:
	@rm -rf build
