# Parley for Mac

The native macOS app. It is a SwiftUI front end for the Go server in [`../backend`](../backend),
which it starts by itself and talks to over gRPC on a Unix domain socket. The
[main README](../README.md) covers the unofficial status, privacy, the models and licences.

[`PRD.md`](PRD.md) is the original design brief the app was built from.

## Requirements

- macOS 15+ on Apple silicon.
- Xcode 16+ (Swift 6.1 toolchain). The Command Line Tools alone are enough to
  `swift build` and `swift run`, but the test target needs Xcode because it
  uses the bundled `Testing` framework.
- What the backend needs to build, listed in the [main README](../README.md#requirements).
- `protoc` on `PATH` if you need to regenerate the Swift bindings:
  `brew install protobuf`.

## Quick start

From the repository root:

```sh
# Builds the backend (the first build fetches and compiles llama.cpp,
# whisper.cpp and opus, which takes about ten minutes), then the app.
make mac
open mac/build/Parley.app
```

`make mac` runs `mac/scripts/build-app.sh --release`, which copies
`backend/parley-server` into the app bundle. Run the script without
`--release` for a debug build, or set `PARLEY_SERVER=/path/to/parley-server`
to bundle a different backend.

On first launch, scan the QR code from WhatsApp on your phone
(Settings → Linked devices). The app is ad-hoc signed by the build script, so
it only runs on the Mac that built it unless you sign it yourself.

For quicker iteration, `swift run Parley` (in `mac/`) runs the app without a
bundle; notifications and the dock badge are disabled that way. Regenerate the
Swift gRPC and protobuf bindings with `./scripts/gen-proto.sh` after changing
`../proto/parley.proto`, and run the tests with `swift test` (needs Xcode).

### Live transport smoke test

`Tests/ParleyTests/TransportSmokeTests.swift` connects to a running backend
and waits for at least one event. It's gated on an env var so it doesn't fail
in CI without a backend:

```sh
PARLEY_RUN_LIVE_TESTS=1 swift test --filter TransportSmokeTests
```

## Project layout

```
Sources/Parley/
  App/                 // @main, AppDelegate-style glue, root view, commands
  Backend/             // process supervision, socket discovery, PID checks
  Transport/           // grpc-swift-2 client over UDS via NIO
  Proto/               // generated swift-protobuf + grpc-swift sources
  Domain/              // Chat, Message, MessageKind, Toast, ConnectionState
  Store/               // AppStore (ObservableObject) + reducers per event
  Features/
    ChatList/          // sidebar, filters, sort, sections
    MessageView/       // bubbles, date separators, attachments, scroll
    Composer/          // text editor, attachments, drag/drop, paste
    Login/             // QR welcome + Login RPC
    Settings/          // SwiftUI Settings scene
    ChatInfo/          // right sidebar (Phase 2)
    GroupManagement/   // create/edit groups (Phase 2)
    Help/              // cheat-sheet window
    Toasts/            // overlay
  Media/               // GetMedia stream, image cache, AVPlayer helpers
  Notifications/       // UNUserNotification glue
  Utilities/           // colors, palette hashing, formatters

Tests/ParleyTests/   // unit tests
../proto/parley.proto  // wire contract, shared with the backend
scripts/gen-proto.sh   // regenerates Sources/Parley/Proto/*
```

## Behavior cheat-sheet

- The app auto-starts the backend if it isn't already running, mirroring the
  Rust TUI's resolution of socket and PID paths.
- A single bidi `EventStream` is held open for the app's lifetime; the first
  message is always a `ConnectHandshake`.
- `ChatList` and `ChatMessages` are **replaced wholesale**; `NewMessage` is
  appended.
- Selecting a chat sends `SelectChat` with `intent=PROBE`; PROBE is promoted to
  `COMMIT` on Enter, double-click, focus into the message view or composer, and
  on send.
- `OpenMedia` causes the **backend** to invoke the OS opener — the client must
  not also `open` the file when it sees `OpenFileRequest`.
- The disk cache at `~/Library/Application Support/Parley/launch-hint.json`
  pre-populates the chat list on cold launch; the first real `ChatList` from
  the backend wholesale-replaces it.
- The latest 120 messages from previously opened threads are kept as a UI hint
  under `~/Library/Caches/Parley/RecentMessages`; live backend data always
  replaces the hint.
- Durable performance diagnostics are written to
  `~/Library/Logs/Parley/Parley.log`. A backend launched by the app writes
  stdout/stderr to `backend.log` beside it. Severe stalls also capture the
  backend's goroutine stacks in `backend.log`. Open the directory
  from Settings → General → Open Logs Folder.
- Outgoing messages are appended to the local thread immediately and replaced
  by the server echo within ~10 s; matching is by `(fromMe, kind, text,
  timestamp)`.
- The `EventStream` reconnects with exponential backoff (500 ms → 5 s, infinite
  retries) and re-sends the handshake plus a `SelectChat(intent: PROBE)` for
  the previously-selected chat on every reconnect.

## Keyboard shortcuts

The full list is in `Help → Keyboard Shortcuts` (`⌘/` — macOS reserves `⌘?`
for its own Help search). The most-used:

| Action                          | Shortcut         |
|---------------------------------|------------------|
| Search chats (Esc clears)       | `⌘L`             |
| Find in conversation            | `⌘F`             |
| Toggle unread filter            | `⌘⇧U`            |
| Mark current chat unread        | `⌘U`             |
| Previous / next chat            | `⌘[` / `⌘]`      |
| Commit chat selection           | `Return` / double-click |
| Load older messages             | `⌘B`             |
| Copy text (transcript → translation → body) | `⌘C` |
| Translate message               | `⌘T`             |
| Save / open attachment          | `⌘S` / `⌘O`      |
| Delete (revoke) for everyone    | `⌘⌫`             |
| Toggle chat info pane           | `⌘⌥I`            |
| New group                       | `⌘N`             |
| Connect / Disconnect / Log out  | Account menu     |
| Settings                        | `⌘,`             |
| About                           | (App menu)       |

See [PRD.md](PRD.md) for the rest.
