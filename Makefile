.PHONY: all build test sanitize lint man-lint install uninstall clean

RUST_DIR := Core/scratchbuf-core
SYNC_DIR := Core/scratchbuf-sync
PREFIX ?= $(HOME)/.local
DESTDIR ?=

all: build

build:
	cd $(RUST_DIR) && cargo build --release
	cd $(SYNC_DIR) && cargo build --release

test:
	cd $(RUST_DIR) && cargo test
	cd $(SYNC_DIR) && cargo test

sanitize:
	cd $(RUST_DIR) && cargo test --all-targets
	cd $(SYNC_DIR) && cargo test --all-targets

lint:
	cd $(RUST_DIR) && cargo clippy --all-targets -- -D warnings
	cd $(SYNC_DIR) && cargo clippy --all-targets -- -D warnings

man-lint:
	groff -ww -z -man docs/scratchbuf-core.1

install: build
	install -d "$(DESTDIR)$(PREFIX)/lib" "$(DESTDIR)$(PREFIX)/include" "$(DESTDIR)$(PREFIX)/share/man/man1" "$(DESTDIR)$(PREFIX)/share/doc/scratchbuf-core"
	install -m 644 "$(RUST_DIR)/target/release/libscratchbuf_core.a" "$(DESTDIR)$(PREFIX)/lib/libscratchbuf_core.a"
	install -m 644 "$(RUST_DIR)/include/scratchbuf_core.h" "$(DESTDIR)$(PREFIX)/include/scratchbuf_core.h"
	install -m 644 "$(SYNC_DIR)/target/release/libscratchbuf_sync.a" "$(DESTDIR)$(PREFIX)/lib/libscratchbuf_sync.a"
	install -m 644 "$(SYNC_DIR)/include/scratchbuf_sync.h" "$(DESTDIR)$(PREFIX)/include/scratchbuf_sync.h"
	install -m 644 "docs/scratchbuf-core.1" "$(DESTDIR)$(PREFIX)/share/man/man1/scratchbuf-core.1"
	install -m 644 "README.md" "LICENSE" "NOTICE" "$(DESTDIR)$(PREFIX)/share/doc/scratchbuf-core/"

uninstall:
	rm -f "$(DESTDIR)$(PREFIX)/lib/libscratchbuf_core.a"
	rm -f "$(DESTDIR)$(PREFIX)/include/scratchbuf_core.h"
	rm -f "$(DESTDIR)$(PREFIX)/lib/libscratchbuf_sync.a"
	rm -f "$(DESTDIR)$(PREFIX)/include/scratchbuf_sync.h"
	rm -f "$(DESTDIR)$(PREFIX)/share/man/man1/scratchbuf-core.1"
	rm -rf "$(DESTDIR)$(PREFIX)/share/doc/scratchbuf-core"

clean:
	cd $(RUST_DIR) && cargo clean
	cd $(SYNC_DIR) && cargo clean
	rm -rf Core/ScratchbufCore.xcframework Core/ScratchbufSync.xcframework build scratchbuf.xcodeproj
