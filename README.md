# Parley

WhatsApp on your Mac with on-device translation and voice-message transcription. Parley has a
native macOS app and a terminal client, both backed by the same local server.

> **Unofficial.** This project is not affiliated with, endorsed by, or connected to WhatsApp or Meta.
> It connects as a linked device using [whatsmeow](https://github.com/tulir/whatsmeow), an independent
> implementation of the WhatsApp Web protocol. Using unofficial clients is against WhatsApp's Terms of
> Service, and WhatsApp can restrict or ban accounts that use them. Use it at your own risk, and don't
> use it for bulk or automated messaging.

What it does beyond a plain client:

- Translates incoming messages in other languages, and can translate your replies before sending,
  using TranslateGemma 12B running locally through llama.cpp.
- Transcribes voice messages with Whisper, also locally.
- Keeps working when the Mac sleeps and wakes, and lets the Mac sleep.

The repository has four parts:

- **`backend/`**: a Go server. It talks to WhatsApp through [whatsmeow](https://github.com/tulir/whatsmeow),
  runs translation and transcription, and serves a gRPC API on a Unix domain socket.
- **`mac/`**: the SwiftUI macOS app. See [mac/README.md](mac/README.md).
- **`tui/`**: a Rust [ratatui](https://github.com/ratatui/ratatui) terminal client, with inline images
  through the Kitty graphics protocol via [`ratatui-image`](https://crates.io/crates/ratatui-image).
- **`proto/`**: the shared `parley.proto` contract between the server and the clients.

## Status

A personal project, shared as is. It is developed and used daily on macOS (Apple silicon) with the
Ghostty terminal. Linux may work but is untested. The Mac app is available prebuilt; the terminal
client is build-from-source only.

## Install the Mac app

Needs a Mac with Apple silicon (M1 or later) and macOS 15 or later.

1. Download `Parley-<version>.dmg` from the
   [latest release](https://github.com/MachucaCodes/parley/releases/latest).
2. Open it and drag **Parley** into **Applications**.
3. Open Parley from Applications. The app isn't notarized by Apple, so the first time macOS says it
   can't verify it. Click **Done**, then open **System Settings → Privacy & Security**, scroll down to
   the message about Parley, click **Open Anyway**, and confirm. After that it opens normally.
4. On your phone, open WhatsApp → **Settings → Linked devices → Link a device**, and scan the QR code
   Parley shows.

On first launch Parley downloads its translation and transcription models in the background,
about 7.6 GB (see [Models](#models) to skip the translation one).

## Requirements for building from source

- macOS on Apple silicon (translation and transcription use Metal)
- Go 1.26+
- Rust (stable)
- `cmake`, `pkg-config` and a C/C++ toolchain (Xcode Command Line Tools), for building `llama.cpp`,
  `whisper.cpp` and `libopus`
- [chafa](https://hpjansson.org/chafa/) for the TUI's image rendering: `brew install chafa`
- A terminal with Kitty graphics protocol support (Ghostty, Kitty, WezTerm) for inline images
- Disk space for the models: about 7 GB for translation and 0.6 GB for transcription

## Privacy and your data

Everything runs on your machine. Messages go only between the backend and WhatsApp's servers, and
translation and transcription run locally; nothing is sent to any other service. The only other
network requests download the models (see below) and WhatsApp media.

The backend stores, under `~/Library/Application Support/parley/` on macOS (`~/.config/parley/`
on Linux):

- `session.db`: your linked-device keys. Anyone with this file can read and send messages as you,
  so keep it private, and unlink the device from your phone if it leaks.
- `messages.json`, `chatcache.json`, `translations.json`, `transcriptions.json`: a local copy of your
  chats.

Photos, videos and voice notes fetched for viewing are cached in `$TMPDIR/parley/media`, which macOS
clears of files left unused for a few days. Attachments you save on purpose go to `~/Downloads`
(`download_path` in the config file; `preview_path` moves the viewing cache).

To remove everything, log out from the client (or unlink the device on your phone) and delete that
folder.

## Models

Downloaded in the background the first time the backend starts, into `~/Library/Application Support/` (Linux: `~/.local/share/`):

- Transcription: [Whisper large-v3-turbo](https://huggingface.co/ggerganov/whisper.cpp) (q5_0, MIT
  licence), run with whisper.cpp.
- Translation: [TranslateGemma 12B](https://huggingface.co/bullerwins/translategemma-12b-it-GGUF)
  (Q4_K_M), run with llama.cpp. Gemma models are subject to Google's
  [Gemma Terms of Use](https://ai.google.dev/gemma/terms).

Settings live in `~/Library/Application Support/parley/parley.config`. Under `[general]`,
`enable_translation = false` turns translation off (and skips the 7 GB download), and
`translation_dialect` sets the variety of Spanish used for outgoing translations (default `es-CR`,
Costa Rican Spanish).

## Build from source

```bash
git clone https://github.com/MachucaCodes/parley.git && cd parley
make deps      # one-time: fetches and builds pinned llama.cpp, whisper.cpp and opus (slow, ~10 min)
make build     # builds backend/parley-server and tui/target/release/parley-tui
make mac       # builds backend/parley-server and mac/build/Parley.app
make test      # runs the backend and terminal-client tests
```

Then `open mac/build/Parley.app`, or run the terminal client as below. The Mac app starts the
backend itself.

## Run

```bash
make run       # starts the backend daemon, then launches the TUI
```

Or run them separately in two terminals:

```bash
make run-server    # terminal 1
make run-tui       # terminal 2
```

The backend listens on a Unix socket at `$XDG_RUNTIME_DIR/parley/parley.sock` (falls back to `$TMPDIR/parley/parley.sock`). On first run, scan the QR code with WhatsApp on your phone.

## Re-fetching chat history from the phone

`parley-server` has a one-shot backfill mode that asks your phone for older
messages of specific chats (WhatsApp's on-demand history sync) and merges them
into `~/Library/Application Support/parley/messages.json`. Messages are
deduplicated by ID, so only missing ones (including contact cards) are added.

```bash
# 1. Quit Parley / any running parley-server (the command refuses to run
#    next to one; two connections on one session conflict).
# 2. Make sure the phone is online with WhatsApp able to run. 3. Run:
cd backend && make build-server
./parley-server --refetch-history '<jid>@g.us,<jid>@g.us' --since 2026-01-01
```

Each chat is paged backwards 50 messages at a time from its newest cached
message until a page reaches `--since`, the phone returns nothing older, or
`--refetch-max-pages` (200) is hit. Tunables: `--refetch-page-size`,
`--refetch-timeout` (60s per response), `--refetch-delay` (3s between
requests). Ctrl-C stops after saving. Restart the app afterwards.

## Layout

```
parley/
├── backend/            # Go daemon
│   ├── cmd/server/     # main entrypoint for parley-server
│   ├── messages/       # WhatsApp session, chat/message storage
│   ├── server/         # gRPC server, broadcaster
│   ├── translate/      # TranslateGemma + lingua-go language detection
│   ├── transcribe/     # Whisper wrapper + libopus audio decoding
│   ├── config/         # XDG-based config and cache paths
│   └── gen/pb/         # generated Go protobuf
├── mac/                # SwiftUI macOS app (Swift package)
│   ├── Sources/Parley/ # app, store, features, transport, generated proto
│   ├── Tests/          # unit tests (need Xcode)
│   └── scripts/        # build-app.sh, gen-proto.sh
├── tui/                # Rust ratatui frontend
│   ├── src/            # main, state (MVU), client (gRPC), media, ui/*
│   ├── tests/          # tmux E2E + ratatui TestBackend snapshot tests
│   └── build.rs        # compiles ../proto/parley.proto via tonic-build
└── proto/
    └── parley.proto    # shared gRPC contract
```

## Debugging

The backend writes plain-text logs to stdout. Set `PARLEY_PPROF=1` to serve Go's pprof on
`127.0.0.1:6161`, and `PARLEY_LOG=1` for whatsmeow's own debug log. Both are off by default.

## Credits

The Go core started as a fork of [normen/whatscli](https://github.com/normen/whatscli) and has been heavily modified: the original `tview` UI was replaced with a gRPC server, translation and transcription were added, and the macOS app and Rust terminal client were written on top.

## License

MIT, see [LICENSE](LICENSE). It covers the original whatscli code (© Normen Hansen) and the changes
since.

Third-party components keep their own licences. The notable ones are
[whatsmeow](https://github.com/tulir/whatsmeow) (MPL-2.0), [llama.cpp](https://github.com/ggml-org/llama.cpp)
via [llama-go](https://github.com/tcpipuk/llama-go) and [whisper.cpp](https://github.com/ggml-org/whisper.cpp)
(MIT), libopus, libogg and opusfile (BSD-3-Clause), [lingua-go](https://github.com/pemistahl/lingua-go)
(Apache-2.0), chafa (LGPL-3.0, linked dynamically, terminal client only), and in the Mac app
[grpc-swift](https://github.com/grpc/grpc-swift-2) and [swift-protobuf](https://github.com/apple/swift-protobuf)
(Apache-2.0). The models have their own terms, listed above.
