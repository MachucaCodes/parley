# Parley SwiftUI Client — Product Requirements Document

> This is the original design brief the app was built from. The app has since
> grown past it (reactions, read receipts, media, translation settings), so
> treat the code as the source of truth where the two differ.

**Audience:** A coding agent that will build a native macOS (and optionally iOS/iPadOS) SwiftUI client that talks to the existing Parley gRPC backend. You do not need to modify the backend; the existing one is the contract.

**Status:** The reference implementation is the Rust/ratatui terminal client at `../tui`. Read it when in doubt about a behavior — it is the source of truth for everything not explicitly specified here.

**Backend repo:** `../backend` — module `github.com/MachucaCodes/parley/backend`. Built with `make build-server`. Always start the binary at `parley/backend/parley-server`.

**Proto contract:** `../proto/parley.proto`. **This file is the wire contract.** Generate Swift bindings from it; do not invent your own messages.

---

## 1. Goal & Scope

Build a polished, native SwiftUI app (`Parley for Mac`) that is a drop-in replacement for the terminal UI for day-to-day WhatsApp use. The app shall:

- Speak the existing `parley.Parley` gRPC service — no backend changes.
- Reach feature parity with the Rust TUI for the **chat list, message viewing, sending text, sending media, attachment download/open/delete, login flow, archive/unread filters, and connection state**. The `Slash-commands` system can be omitted (it is mostly a fallback for things the GUI exposes directly).
- Feel like a native Mac app: real lists, real text fields, real animations, system file pickers, system notifications, drag-and-drop, copy/paste, dark/light mode, mouse + keyboard.
- Run side-by-side with the Rust TUI against the same backend — both clients connect to the same Unix socket and the backend broadcasts events to all connected clients.

Out of scope for v1: voice/video calls, status updates ("Stories"), Communities, payments, Channels.

---

## 2. Backend Architecture (read this first)

### 2.1 Process model

There is exactly one backend process per host. It owns the WhatsApp session (via `whatsmeow`), persists chats and messages to disk, and exposes a gRPC service over a **Unix domain socket**. Multiple clients (the Rust TUI, your SwiftUI app, future clients) can connect simultaneously and all see the same broadcast event stream.

The TUI auto-starts the backend if it isn't running; your SwiftUI app should do the same:

1. Check for a PID file at `${XDG_RUNTIME_DIR}/parley/parley.pid` (fall back to `${TMPDIR}/parley/parley.pid` on macOS, which is what `std::env::temp_dir()` resolves to).
2. If the PID file exists and that PID is alive (`kill -0`), assume the backend is running.
3. Otherwise, spawn `parley/backend/parley-server` (path is configurable in app settings; default to looking next to the bundled binary, then `../backend/parley-server` for dev). Detach it.
4. Wait briefly for the socket to appear, then connect.

The backend writes its own PID file. Do not touch it.

### 2.2 Socket location

```
${XDG_RUNTIME_DIR}/parley/parley.sock
```

Falls back to `${TMPDIR}/parley/parley.sock` (i.e. typically `/var/folders/.../T/parley/parley.sock` on macOS). Match the Rust TUI's resolution exactly so both clients hit the same socket. See `parley/tui/src/main.rs::socket_path()` for the canonical implementation.

### 2.3 gRPC over UDS

`tonic` connects to a `http://[::]:50051` placeholder URL with a custom Unix socket connector — i.e. the URL is bogus and the real transport is the UDS. Use Apple's `grpc-swift-2` (or `swift-grpc`) and configure a custom `NIOClientBootstrap` over `NIOPosix`'s `ClientBootstrap.connect(unixDomainSocketPath:)`. There is no TLS. The backend trusts every local connection.

### 2.4 The three RPCs

```
service Parley {
  rpc EventStream(stream ClientMessage) returns (stream ServerEvent);
  rpc GetMedia(MediaRequest)            returns (stream MediaChunk);
  rpc Login(LoginRequest)               returns (stream LoginEvent);
}
```

#### `EventStream` — the main event channel

A single bidirectional stream owns the entire UI's lifetime. The first message on the stream **must** be a `ConnectHandshake` carrying:

- `viewport_rows`: visible message rows (used by the backend to size history pages). For a GUI client, send a sensible value (e.g. 40); re-send a `ConnectHandshake` whenever the chat-view height changes meaningfully.
- `viewport_cols`: visible columns. For GUI, send something like 80; doesn't matter much.
- `client_version`: e.g. `"swiftui-1.0.0"`.

If you don't send the handshake first, the server rejects the stream.

After that, you push `ClientMessage` envelopes for user actions and receive `ServerEvent` envelopes for state changes. Open this stream once at startup and keep it alive for the whole app lifetime. On disconnect, reconnect with exponential backoff (start 500 ms, cap at a few seconds). Re-send the handshake on every reconnect, and re-`SelectChat` for the chat the user is currently looking at.

#### `GetMedia` — separate stream per attachment

Pulled out of `EventStream` so a 50 MB video doesn't head-of-line-block status updates. Pass `message_id`; server streams `MediaChunk { bytes data, string mime_type, int64 total_size }`. Concatenate the `data` payloads in order; `total_size` is set on the first chunk. The Rust TUI uses this to fetch image previews to render inline.

You do **not** need this RPC for `s` (save) or `o` (open) shortcuts — those are server-side downloads. Use `GetMedia` only when you want bytes in-process (e.g. for previewing in a `NSImage` without writing the file first).

#### `Login` — QR pairing flow

A *separate* stream that the client opens specifically to get QR codes during pairing. Server emits a sequence of `LoginEvent`s:

- `qr_code { png_data, text }` — display either the PNG (preferred for GUI: just render the image) or, for terminals, the raw `text` you can pass through a QR encoder. Server emits a new `qr_code` every ~20 s as the QR rotates. **Only display the latest one.**
- `success` — pairing succeeded; close this stream.
- `timeout` — server gave up; show "Try again".
- `error { message }` — display.

Open this only when the user explicitly hits "Connect" / "Log in", not on every app start.

### 2.5 Persistence (don't reinvent)

The backend persists chats and messages to JSON files in its config directory. The client must treat the backend as the single source of truth for chat/message data; never cache to disk on the client side beyond what's needed for offline launch responsiveness. On reconnect, the backend re-emits a full `ChatList` and (when you re-`SelectChat`) a full `ChatMessages`, so just re-render whatever it sends.

---

## 3. Wire Protocol — Message Reference

**The proto file is the source of truth.** Below is a behavioral summary of what each message means and when to send/expect it.

### 3.1 Client → Server (`ClientMessage` oneof)

| Message | When to send | Notes |
|---|---|---|
| `ConnectHandshake { viewport_rows, viewport_cols, client_version }` | First message on every `EventStream`; also re-send when the visible message area is resized | Required as msg #1 |
| `SelectChat { chat_id, intent }` | User selects a chat in the list. `intent=PROBE` while arrow-keying through; `intent=COMMIT` on Enter or when the user really commits to it (e.g. clicking into the composer) | `PROBE` defers the read receipt until ~3 s of dwell; `COMMIT` fires it instantly. Default to `PROBE` if unsure |
| `RequestBacklog {}` | User scrolls to the top of the messages list and wants older history | Server fetches more from WhatsApp and emits a fresh `ChatMessages` for the current chat |
| `SendText { chat_id, text }` | User sent a text message | The backend echoes it back via `NewMessage`; the client may also optimistically render it |
| `SendMedia { chat_id, file_path, kind }` | User sent an attachment from a local file | `kind` ∈ `IMAGE | VIDEO | AUDIO | DOCUMENT`. `file_path` is a path on the **host running the backend** — for v1 (single-host) that's the same machine the SwiftUI app runs on. Use `NSOpenPanel` / drag-drop to get the path |
| `MarkRead { chat_id }` | Manual "mark as read" from a chat-list row context menu | Backend's auto-mark-read still applies independent of this |
| `MarkUnread { chat_id }` | Manual "mark as unread" | |
| `LoginRequest {}` | Equivalent of `/login` — kick the backend to start a login attempt without going through the QR `Login` RPC | The QR stream is the recommended path for GUI; this is here for parity |
| `DisconnectRequest {}` | Disconnect from WhatsApp without logging out | |
| `LogoutRequest {}` | Wipe the session and require fresh QR pairing | Confirm with the user; this is destructive |
| `DownloadMedia { message_id }` | User pressed "Save" on an attachment | Backend writes to its `DownloadPath` (default `~/Downloads`) and emits a `FileReady` event. **No OS opener invoked.** |
| `OpenMedia { message_id }` | User pressed "Open" on an attachment | Backend writes the file and **also invokes the host's default opener** (`open` on macOS). Emits `FileReady` plus `OpenFileRequest` so the client can show feedback |
| `ShowMedia { message_id }` | Convenience: download to preview path and open | The Rust TUI uses this for inline image rendering; SwiftUI may not need it, but keep it for potential thumbnail prefetch |
| `RevokeMessage { message_id }` | User confirmed a delete | Server tries to revoke for everyone; emits `InfoText`/`ErrorEvent` on result |
| `LeaveGroup {}` | Leave the currently selected group (must be a group chat) | |
| `CreateGroup { subject, participants[] }` | Create a new group | `participants` are JIDs (e.g. `15555551234@s.whatsapp.net`) |
| `GroupMember { action, participants[] }` | Add/remove/promote/demote on the current group | `action ∈ ADD | REMOVE | PROMOTE | DEMOTE` |
| `SetSubject { subject }` | Rename the current group | |
| `GetInfo { message_id }` | Show metadata for a message (delivery, read receipts, etc.) | Server replies via `InfoText` |
| `GetUrl { message_id }` | Open the first URL embedded in the message | Server invokes its OS opener and emits `OpenFileRequest` |
| `SendImageCommand { file_path }` / `SendVideoCommand` / `SendAudioCommand` | Legacy split forms of `SendMedia` | Prefer `SendMedia` with explicit `kind` |

### 3.2 Server → Client (`ServerEvent` oneof)

| Event | Meaning | Client action |
|---|---|---|
| `ChatList { chats: ChatProto[] }` | Authoritative full list of all chats | **Replace** the local list. Don't merge. The backend always sends the complete list, including archived ones (you tell archived from non-archived via `ChatProto.archived`) |
| `ChatMessages { chat_id, messages: MessageProto[] }` | Authoritative full message list for one chat | **Replace** the local message buffer for `chat_id`. Sent in response to `SelectChat`, `RequestBacklog`, and some other state changes |
| `NewMessage { message: MessageProto }` | A single new message arrived (live event from WhatsApp, or echo of our own send) | **Append** to the buffer for `message.chat_id`. If that chat isn't currently visible, just bump the chat in the list; don't fetch the whole `ChatMessages` |
| `NewTranslation { message_id, translated_text }` | Async translation result for a previously-received message | Display under or beside the original message in a dim style |
| `NewTranscription { message_id, transcribed_text }` | Async transcription of a voice note | Display under the audio attachment in a dim style |
| `StatusUpdate { battery_charge, battery_loading, battery_powersave, connected, last_seen }` | Phone & connection status | Drive the status bar / menu bar item |
| `ErrorEvent { text }` | Show a non-fatal error toast | Red |
| `InfoText { text }` | Show a non-fatal info toast | Neutral |
| `FileReady { message_id, file_path }` | A previously-requested `DownloadMedia` / `OpenMedia` finished | Show "Saved → /path" / "Opened → /path" feedback. Pin a small "→ saved to /path" annotation under that message in the chat view, persisted for the rest of the session |
| `OpenFileRequest { file_path }` | The backend just invoked the OS opener for this file | Use to confirm via toast. Do **not** open it again client-side; the backend already did |
| `ModelProgress { model_name, downloaded_bytes, total_bytes }` | Backend is downloading a translation/transcription model | Show a progress bar somewhere unobtrusive |
| `ColorList { colors[] }` | Suggested palette for participant name colors in groups | Use to tint sender names in the message view |

### 3.3 Core data types

#### `ChatProto`

```
id            string  // JID, e.g. 15551234567@s.whatsapp.net or 12036304....@g.us
is_group      bool
name          string  // display name (contact name or group subject)
unread        int32   // unread message count
last_message  int64   // unix timestamp of last activity (use for sorting)
archived      bool
pinned        bool
```

#### `MessageProto`

```
id             string           // WhatsApp message id, used as the handle for download/open/revoke
chat_id        string
sender_id      string           // who sent it (for groups, the participant; for 1:1, the other party or self)
contact_id     string           // canonical contact id for the sender
contact_name   string           // display name of the sender
contact_short  string           // short form for compact rendering
timestamp      uint64           // unix seconds
from_me        bool
forwarded      bool
text           string           // body for TEXT; caption for media; empty for raw media without caption
kind           MessageKind      // TEXT | IMAGE | VIDEO | AUDIO | DOCUMENT | UNKNOWN
mime_type      string           // for media
file_name      string           // for DOCUMENT, the original filename
unread         bool
```

#### `MessageKind`

```
TEXT | IMAGE | VIDEO | AUDIO | DOCUMENT | UNKNOWN
```

Use **exhaustive switching** — when you handle `MessageKind`, never use a wildcard; cover all five cases plus `UNKNOWN`.

---

## 4. Functional Requirements

### 4.1 Three-pane layout

A standard chat-app shape, comparable to Telegram for Mac or WhatsApp Desktop:

1. **Sidebar (left, ~280–340 pt):** chat list.
2. **Main area (center+right):** message thread for the selected chat, with a composer pinned at the bottom.
3. **Optional right sidebar (Phase 2):** message info / chat details (members, media gallery), togglable.

Use `NavigationSplitView` for the two-column structure on macOS/iPadOS. On iPhone, push the chat into a detail view.

### 4.2 Sidebar — Chat List

#### Sections

The chat list is split into two logical "folders":

- **Inbox** (default): all non-archived chats.
- **Archived**: chats with `archived = true`. Hidden behind a collapsible "Archived" header at the bottom of the list. Show the header even when collapsed.

#### Sort order

Within either folder, chats are sorted like the native WhatsApp client: **pinned first, then by recency** (`last_message` desc). Unread state changes the row styling and badge but does not move the conversation out of chronological order.

#### Per-row content

- Avatar circle with the contact's color (use a hash of `id` modulo the `ColorList` palette).
- Name (`name`).
- Last-message preview line: 1 line, ellipsized.
  - For text messages: the text body.
  - For media: a stylized line such as `🖼 Photo`, `🎥 Video`, `🎤 Audio (0:42)`, `📄 Document — invoice.pdf`. The Rust TUI builds these via `mediaDisplayText`-equivalent helpers.
  - Forwarded prefix if `forwarded`.
- Right-aligned: relative timestamp ("2m", "Yesterday", "Mon", "Aug 14").
- Unread badge with `unread` count.
- Group icon if `is_group`.

#### Filters

- **Live name filter** ("type to filter"): a search field at the top of the sidebar. As the user types, filter chats whose `name` contains the substring (case-insensitive). When a text filter is active **without** the unread-only filter, the Archived folder boundary is dissolved and matching archived chats appear inline among inbox results — so the user can find a name regardless of folder.
- **Unread-only toggle**: a button (and `⌘⇧U` shortcut) that scopes the visible list to chats with `unread > 0`. Scoped to the **currently visible folder** (inbox if Archived is collapsed; archived if expanded). The Archived header stays visible so the user can switch scope.
- **Esc** clears the text filter (only).

#### Selection semantics — important

Selecting a chat sends `SelectChat` with an **intent**:

- **PROBE** while the user is just arrow-keying / rapidly clicking through chats. The backend fetches the chat content immediately so the user sees messages, but **defers** the read-receipt for ~3 s of dwell. This prevents accidental marking-as-read while skimming.
- **COMMIT** as soon as the user "settles": presses Enter on a row, double-clicks it, focuses into the composer, or replies. Fires the read receipt immediately.

**Default to PROBE.** Promote to COMMIT on any of: keyboard Enter on the row, mouse click on the message area, focus moving into the composer, send action.

#### Manual read/unread

- Right-click context menu on a chat row: "Mark as read" / "Mark as unread", "Archive" / "Unarchive" (if you implement it), "Leave group" if applicable. These map to `MarkRead`, `MarkUnread`, etc.
- `⌘U` on the focused chat: toggle "marked unread" using `MarkUnread`.

### 4.3 Main Area — Message View

#### Layout

- A scroll view of message bubbles; outgoing (`from_me=true`) right-aligned with one accent color, incoming left-aligned with another.
- For groups, show the sender's `contact_name` (or `contact_short` if tight) above each incoming message, in a per-sender color drawn from `ColorList`.
- Date separators between messages on different days ("Today", "Yesterday", "August 14").
- Forwarded badge / icon if `forwarded`.
- Timestamps inline (subtle, on the bubble).
- Message status (sent / delivered / read) for outgoing messages — the Rust TUI does not render these explicitly today; this is a SwiftUI improvement (stretch).

#### Media rendering by `kind`

- `TEXT`: just the body. Detect URLs and make them clickable; on click, send `GetUrl { message_id }` so the backend opens with the host's default browser (for parity), or open it client-side. Either is acceptable; client-side is simpler.
- `IMAGE`: render an inline thumbnail. Fetch bytes via `GetMedia { message_id }`, build an `NSImage`, cache by message id. Click → quick-look-style overlay or send `OpenMedia` to launch Preview.
- `VIDEO`: thumbnail (first frame, if you can get it via `GetMedia` and AVFoundation), play button overlay, `mime_type` and duration if available. Click → `OpenMedia`.
- `AUDIO`: a small "voice message" affordance: play/pause button, waveform if you want to be fancy, duration. Tapping play can either (a) fetch via `GetMedia` and play in-process via `AVAudioPlayer`, or (b) `OpenMedia` to hand it to the OS. Show the `NewTranscription` text under it when it arrives.
- `DOCUMENT`: file-card UI showing `file_name`, `mime_type`, size if known. Click → `OpenMedia`. Right-click → "Save to…" via `DownloadMedia`.
- `UNKNOWN`: render a minimal "(unsupported message)" placeholder.

#### Translation overlay

When a `NewTranslation` event arrives, attach the translated text under the original in a dim italic style ("→ <translated text>"). Persistent for the session.

#### Saved-file annotation

When a `FileReady` arrives for a message you have on screen, pin a dim line under it: `→ saved to /Users/.../Downloads/filename.pdf`. Persist for the session. (The Rust TUI keeps this in an in-memory `saved_files: Map<message_id, path>`; do the same.)

#### Scrolling & history

- New messages on the currently-selected chat scroll into view automatically, but **only if the user is already at the bottom**. If they've scrolled up to read older history, do not yank them down — just show a "↓ N new messages" pill that scrolls to bottom on click.
- When the user scrolls within ~5 lines of the **top** of the current buffer, send `RequestBacklog`. The backend will respond with a fresh `ChatMessages` containing more history; preserve the user's scroll position by anchoring on the topmost previously-visible message id.
- Page Up / Page Down scroll by a chunk (e.g. one viewport).
- `⌘B` is the parity shortcut for "load older messages" (TUI's `Ctrl+B`).

#### Message cursor / selection

The TUI has the concept of a "message cursor" — a single highlighted message that's the implicit target for keyboard shortcuts. SwiftUI gets this for free via list selection: clicking a bubble selects it (visible focus ring), and the keyboard shortcuts below act on the selected message. Up/Down arrows when no text is in the composer move the selection by one.

### 4.4 Composer

Pinned to the bottom of the message view. Multi-line text editor that grows from 1 line up to ~5 lines, then scrolls internally. Behaviors:

- **Enter**: send.
- **Shift+Enter**: insert a newline.
- Standard macOS editing: `⌘A` select all, `⌘X/C/V`, `⌥`/`⌘`-arrows for word/line jumps, etc.
- An **attachment button** (paperclip) opens `NSOpenPanel`; the chosen file becomes a `SendMedia` with `kind` inferred from MIME type:
  - `image/*` → `IMAGE`
  - `video/*` → `VIDEO`
  - `audio/*` → `AUDIO`
  - everything else → `DOCUMENT`
- **Drag-and-drop** any file onto the message view sends it the same way.
- **Paste an image** from the clipboard sends it as `IMAGE` (write to a temp file first, then `SendMedia`).
- An emoji picker button (`⌘⌃Space` triggers the system one anyway, but having a button is nice).

When sending: clear the composer immediately, optimistically render the message in the thread (greyed until it round-trips back as `NewMessage`).

### 4.5 Attachment Actions (parity with TUI's `s`/`o`/`d`)

When a message is selected (regardless of focus), these shortcuts and menu items must work:

- **Save** (`⌘S`, or right-click → "Save to Downloads"): send `DownloadMedia { message_id }`. On `FileReady`, show a green toast "Saved → ~/Downloads/filename.pdf" and pin the inline annotation under the message.
- **Open** (`⌘O`, or right-click → "Open", or double-click the attachment): send `OpenMedia { message_id }`. The backend handles the OS opener; you just show "Opened → /path" feedback when the `OpenFileRequest` event arrives.
- **Delete** (`⌘⌫`, or right-click → "Delete for everyone"): destructive — show a confirmation alert ("Delete this message for everyone?"). On confirm, send `RevokeMessage { message_id }`. The backend doesn't echo the deletion; show a transient "Deleted" toast and visually grey out / remove the bubble locally on success (you'll receive an `InfoText` confirmation; on `ErrorEvent` show the failure and restore the bubble).
- **Copy text** (`⌘C` on a text message): standard copy.
- **Copy file** (`⌘C` on a media message): trigger a `DownloadMedia` then place the file path on the pasteboard. (Stretch.)

If the user invokes Save / Open on a non-media message, show an info toast: "No attachment on this message" — do not send anything.

### 4.6 Toasts

A short-lived banner at the bottom or top-right of the window. Three levels with colors:

- **Info** (neutral / blue) — e.g. `Saving…`, `Opening…`, `No attachment on this message`.
- **Success** (green) — `Saved → /path`, `Opened → /path`, `Deleted`.
- **Error** (red) — `ErrorEvent` payloads, network failures, etc.

Auto-dismiss after ~3 s; click to dismiss earlier. Stack multiple if they overlap. Toasts are **purely client-side state** — the backend does not know they exist.

### 4.7 Status / Connection State

The TUI shows a single status line. SwiftUI should expose:

- **Connection to backend**: connected / connecting / reconnecting / disconnected. Show in the title bar or a small dot in the toolbar. When disconnected, surface a "Retry" button.
- **WhatsApp connection**: driven by `StatusUpdate.connected`. When false, show "Phone offline" with the `last_seen` value. When true, hide.
- **Phone battery**: driven by `StatusUpdate.battery_charge` + `battery_loading` + `battery_powersave`. Show a small battery icon in the toolbar.
- **Model download progress** (`ModelProgress`): if active, show a thin progress bar in the toolbar with the model name on hover.

### 4.8 Login Flow

First launch (or after `LogoutRequest`):

1. App opens; backend is up but `wa_connected=false` and there's no session.
2. Show a full-window "Welcome to Parley" view with a "Connect with QR code" button.
3. On click, open the `Login` RPC stream.
4. Display the latest `qr_code.png_data` as an `Image`. Below it, show "Open WhatsApp on your phone → Settings → Linked Devices → Link a device".
5. On `success`: close the QR view, show "Connected ✓", and reveal the main UI. The `EventStream` will start emitting `ChatList`, `StatusUpdate`, etc.
6. On `timeout`: show "QR expired, try again" with a Retry button.
7. On `error`: show the message.

The QR PNG is updated by the backend periodically; display the latest received frame.

### 4.9 Settings

- **Backend binary path** (defaults to bundled or auto-discovered).
- **Auto-start backend on launch** (default on).
- **Quit backend on app quit** (default off — multiple clients may share it).
- **Notifications**: enable/disable system notifications for new messages. Subscribe to `NewMessage` events for chats that aren't currently focused; post a `UNUserNotification` with sender name and preview.
- **Default action on attachment double-click**: open / save / preview.
- **Show archived chats by default**: bool.
- **Theme**: follow system / light / dark.

### 4.10 System Integration

- **Dock icon badge** with total unread count (sum of `chat.unread`).
- **Menu bar icon** (optional, off by default): shows online state.
- **Native notifications** for new messages (de-duped, suppressed for the focused chat).
- **Spotlight-style search** (`⌘F`): full-text search across the currently loaded messages of the open chat. (Server-side global search is not currently a backend feature.)
- **Standard mac shortcuts**:
  - `⌘,` Settings
  - `⌘W` close window
  - `⌘Q` quit (prompt: "Keep backend running?")
  - `⌘N` new chat (Phase 2)
  - `⌘F` search in current chat
  - `⌘B` load backlog
  - `⌘U` mark current chat unread
  - `⌘⇧U` toggle unread-only filter
  - `⌘[` / `⌘]` previous/next chat
  - `⌘S` save selected attachment
  - `⌘O` open selected attachment
  - `⌘⌫` delete selected message (with confirm)
  - `?` or `⌘?` open help/cheat-sheet popup

---

## 5. Behavior Details Worth Calling Out

### 5.1 SelectChat intent — why it matters

Marking a chat as read sends a read receipt to the sender. Casually arrow-keying through 20 chats should not blast 20 read receipts. The `PROBE`/`COMMIT` distinction lets us load chat content eagerly for responsiveness while debouncing the irreversible side-effect. **Get this right** — it's a real UX/privacy lever, not boilerplate.

Concrete rules for SwiftUI:

- Single click on a chat row → `SelectChat(intent: PROBE)`.
- Up/Down arrow within the chat list → `SelectChat(intent: PROBE)` for the new selection.
- Enter on a chat row → `SelectChat(intent: COMMIT)`.
- Double-click on a chat row → `SelectChat(intent: COMMIT)`.
- Focus moving from chat list to message view (Tab, click in messages, click in composer) → `SelectChat(intent: COMMIT)` for the current chat.
- Sending a message → implicitly COMMIT.
- The backend also auto-promotes after ~3 s of dwell, so you do not need a client-side timer for this; just emit PROBE on navigation and let the server handle the dwell.

### 5.2 ChatList replace-don't-merge

Every `ChatList` event is the **complete** authoritative list. Replace your model. Do not try to diff against the previous one to be clever — the backend may reorder, archive/unarchive, or re-name chats and we want all of those reflected without bookkeeping.

The exception: `NewMessage` for a chat already in the list bumps its `last_message` and increments `unread` if the chat isn't focused. You can either re-sort locally on receipt of `NewMessage` for snappiness or wait for the next `ChatList`. Doing both (optimistic local re-sort, then reconcile when `ChatList` arrives) gives the best feel.

### 5.3 ChatMessages replace-don't-merge

Same rule for messages. `ChatMessages` is the authoritative buffer for the chat at that moment. `NewMessage` is incremental and appends.

### 5.4 The from-me-vanishing bug (already fixed in backend, just FYI)

There used to be a bug where messages sent from a TUI client were lost across backend restarts because `sendText`/`sendMedia` did not persist their newly-created outgoing message to disk. **It is fixed** in the current `parley/backend`. You don't need to do anything special, but be aware that if you see the same symptom on your client, it's almost certainly a persistence bug on the backend side, not your client's fault.

### 5.5 OpenFile is host-side

`OpenMedia` causes the **backend** to call the host's OS opener (`open` on macOS via `github.com/skratchdot/open-golang/open`). For v1, since the backend and SwiftUI app run on the same Mac, this Just Works. The `OpenFileRequest` event you receive is *informational* — do not also open the file client-side, you'll get a duplicate launch.

If a future remote backend is introduced, this design changes: the backend would skip the OS opener, and the client would be the one to download bytes (via `GetMedia`) and open locally. Don't bake "backend always opens" into hard assumptions.

### 5.6 Attachment shortcuts only when the composer is empty (TUI parity)

In the TUI, `s`/`o`/`d` are typed letters, so they only fire when the composer is empty (otherwise they'd insert into your draft). SwiftUI doesn't have this conflict because we use `⌘`-modified shortcuts. Use `⌘S`/`⌘O`/`⌘⌫`. They should fire regardless of composer focus, as long as a message is selected.

### 5.7 Help

The TUI exposes a help modal listing every shortcut. Provide the equivalent in SwiftUI: a "Keyboard Shortcuts" cheat-sheet window opened with `?` or `⌘?` (or under the Help menu). Mirror the structure: Navigation, Search & Filtering, Composing, Reading, Attachments, App.

---

## 6. Build, Run, Reference

### 6.1 Building & running the backend (for dev)

```bash
cd ..
make build-server          # produces backend/parley-server
./backend/parley-server  # foreground; shows logs on stderr
```

Stop with Ctrl-C or `kill $(cat $TMPDIR/parley/parley.pid)`.

### 6.2 Where to read for ground truth

- Wire contract: `parley/proto/parley.proto` — never deviate.
- Backend gRPC handler & event broadcaster: `parley/backend/server/handler.go`, `parley/backend/server/grpc_server.go`, `parley/backend/server/broadcast.go`.
- Backend session logic (download paths, persistence, send): `parley/backend/messages/session_manager.go`.
- Reference TUI:
  - State model: `parley/tui/src/state.rs`
  - Main loop & keyboard handling: `parley/tui/src/main.rs`
  - Connection/transport: `parley/tui/src/client.rs`, `parley/tui/src/media.rs`
  - Help text (canonical shortcut list): `parley/tui/src/ui/help.rs`
  - Status bar / toasts: `parley/tui/src/ui/status_bar.rs`
  - Message rendering: `parley/tui/src/ui/message_view.rs`

### 6.3 Suggested Swift dependencies

- `grpc-swift-2` (or `grpc-swift`) for the gRPC client.
- `swift-protobuf` for the generated types from `parley.proto`.
- `swift-nio` / `swift-nio-posix` for the Unix-socket transport (`ClientBootstrap.connect(unixDomainSocketPath:)`).
- Native AppKit / SwiftUI for everything else; AVFoundation for audio/video; QuickLook for previews (`QLPreviewPanel`).

---

## 7. Acceptance Criteria

The SwiftUI client is "done" for v1 when, against an already-paired backend, all of the following work end-to-end:

1. App launches, finds (or starts) the backend, connects over UDS, and within ~1 s of socket-up shows the chat list and most-recent chat's messages.
2. Clicking a chat shows its messages with media rendered (images inline, documents as cards, audio as players); typing in the composer and pressing Enter sends a text message that appears in the thread immediately and survives a backend restart.
3. Typing in the sidebar's filter narrows the chat list live; `Esc` clears it; the unread-only toggle works and is folder-scoped.
4. Selecting a chat with PROBE intent loads its messages instantly but does not mark it read until the user dwells / commits; pressing Enter on the chat row marks it read immediately.
5. Selecting an attachment and pressing `⌘S` saves it to `~/Downloads`, surfaces a green toast with the path, and pins an inline annotation under the message; `⌘O` opens it in the host app; `⌘⌫` (with confirm) revokes it.
6. Dragging a file into a chat sends it; pasting an image sends it as IMAGE; the file picker behind the paperclip works.
7. Disconnecting the backend (kill it) shows a "Reconnecting…" indicator; restarting the backend reconnects automatically without losing the user's selected chat.
8. Logging in via QR works from a fresh keychain (test by `LogoutRequest` then re-pair).
9. Receiving a new message in a non-focused chat raises a system notification (if enabled) and increments the unread badge in the sidebar and the Dock.
10. The keyboard cheat-sheet matches what the app actually does.

---

## 8. Phase 2 / Stretch

These can wait but are worth designing around:

- **Right sidebar with chat info**: members list (groups), shared media gallery, toggle mute, leave/archive actions.
- **In-app group management UI** built on `CreateGroup`, `GroupMember`, `SetSubject`, `LeaveGroup`.
- **In-bubble message info** popover (delivery / read receipts) via `GetInfo`.
- **iPhone / iPad targets**: same SwiftUI codebase; the wire protocol is identical, but for remote use you'd need a TLS-fronted backend (out of scope today).
- **Replies and mentions** — these are not exposed by the current proto. Received message reactions are supported and displayed, but adding reactions from Parley remains out of scope for v1.

---

## 9. What NOT to do

- Do not modify `parley.proto` or the backend.
- Do not cache chat/message data to the user's disk beyond a small launch-time hint cache; the backend already persists everything.
- Do not implement client-side OS opening for `OpenMedia` results — the backend already opens the file. Use `OpenFileRequest` only as a hint for UI feedback.
- Do not log read receipts on hover or on arrow-keying through the chat list. Use `SelectChat.intent=PROBE`.
- Do not run two backend processes at once. If you find one already running (PID file), connect to it; never start a competitor. Killing the user's backend on app quit must be **opt-in** in settings.
- Do not invent slash-commands. The TUI's `/foo` system is for keyboard ergonomics; the SwiftUI app should expose these as menu items, buttons, and shortcuts.
