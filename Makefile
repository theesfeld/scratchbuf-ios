.PHONY: all build test sanitize lint clean

RUST_DIR := Core/scratchbuf-core

all: build

build:
	cd $(RUST_DIR) && cargo build --release

test:
	cd $(RUST_DIR) && cargo test

sanitize:
	cd $(RUST_DIR) && cargo test --all-targets

lint:
	cd $(RUST_DIR) && cargo clippy --all-targets -- -D warnings

clean:
	cd $(RUST_DIR) && cargo clean
	rm -rf Core/ScratchbufCore.xcframework build scratchbuf.xcodeproj
