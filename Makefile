# Top-level Makefile for Parley
#
# Project layout:
#   backend/  - Go daemon (whatsmeow + translation + transcription, gRPC server)
#   tui/      - Rust ratatui terminal client
#   mac/      - SwiftUI macOS app
#   proto/    - Shared parley.proto contract
#
# Common workflows:
#   make deps         - Fetch and build the native dependencies (llama.cpp, whisper.cpp, opus)
#   make build        - Build the backend and the terminal client
#   make mac          - Build the backend and mac/build/Parley.app
#   make test         - Run the backend and terminal-client tests
#   make run          - Start the backend in the background, then launch the TUI
#   make run-server   - Start only the backend (foreground)
#   make run-tui      - Start only the TUI (assumes backend is already running)
#   make proto        - Regenerate the Go and Swift code from proto/parley.proto
#                       (the TUI regenerates its own on build)
#   make release VERSION=x.y.z - Build dist/Parley-x.y.z.dmg (see scripts/release.sh)
#   make clean        - Remove build artifacts

.PHONY: build build-server build-tui mac test run run-server run-tui deps proto release clean

build: build-server build-tui

build-server:
	$(MAKE) -C backend build-server

build-tui:
	cd tui && cargo build --release

deps:
	$(MAKE) -C backend deps

mac: build-server
	cd mac && ./scripts/build-app.sh --release

release:
	./scripts/release.sh $(VERSION)

test:
	$(MAKE) -C backend test
	cd tui && cargo test

# Needs protoc plus protoc-gen-go and protoc-gen-go-grpc on PATH:
#   go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.11
#   go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.6.1
proto:
	protoc --proto_path=proto \
		--go_out=backend --go_opt=module=github.com/MachucaCodes/parley/backend \
		--go-grpc_out=backend --go-grpc_opt=module=github.com/MachucaCodes/parley/backend \
		proto/parley.proto
	cd mac && ./scripts/gen-proto.sh

run: run-server
	@sleep 2
	cd tui && cargo run --release

run-server:
	$(MAKE) -C backend run-server &

run-tui:
	cd tui && cargo run --release

clean:
	$(MAKE) -C backend clean
	cd tui && cargo clean
	rm -rf mac/.build mac/build
