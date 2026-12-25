import SwiftUI

/// Preferences window. Backed by `@AppStorage` so settings persist across
/// launches without an extra service. Wires Dock badge / notifications /
/// attachment behaviour. PRD §4.10.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralPane().tabItem { Label("General", systemImage: "gear") }
            NotificationsPane().tabItem { Label("Notifications", systemImage: "bell") }
            AppearancePane().tabItem { Label("Appearance", systemImage: "paintpalette") }
            AttachmentsPane().tabItem { Label("Attachments", systemImage: "paperclip") }
        }
        .frame(minWidth: 480, minHeight: 360)
    }
}

private struct GeneralPane: View {
    @AppStorage(SettingsKeys.keepBackendOnQuit) private var keepBackendOnQuit: Bool = true
    @AppStorage(SettingsKeys.backendBinaryPath) private var backendBinaryPath: String = ""

    var body: some View {
        Form {
            Toggle("Keep backend running when app quits", isOn: $keepBackendOnQuit)
                .help("If off, quitting the app also stops the parley-server process. The TUI will need to restart it.")

            HStack {
                TextField("Backend binary path", text: $backendBinaryPath)
                    .textFieldStyle(.roundedBorder)
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = false
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK, let url = panel.url {
                        backendBinaryPath = url.path
                    }
                }
            }
            Text("Leave empty to use the bundled or sibling `parley-server` binary.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Diagnostic logs")
                    Text(Diagnostics.directoryURL.path)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button("Open Logs Folder") {
                    try? FileManager.default.createDirectory(
                        at: Diagnostics.directoryURL,
                        withIntermediateDirectories: true
                    )
                    NSWorkspace.shared.activateFileViewerSelecting([Diagnostics.appLogURL])
                }
            }
            Text("Includes chat-load timings, backend operations, media/model work, detected UI stalls, and automatic backend stack snapshots after severe stalls. Performance identifiers are hashed and message bodies are not logged; backend errors are preserved as received.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

private struct NotificationsPane: View {
    @AppStorage(SettingsKeys.notificationsEnabled) private var enabled: Bool = true
    @AppStorage(SettingsKeys.dockBadgeEnabled) private var dockBadge: Bool = true
    @AppStorage(SettingsKeys.notifyOnFocusedChat) private var notifyOnFocused: Bool = false

    var body: some View {
        Form {
            Toggle("Show banner notifications", isOn: $enabled)
            Toggle("Update Dock badge with unread count", isOn: $dockBadge)
            Toggle("Also notify for the focused chat", isOn: $notifyOnFocused)
                .disabled(!enabled)
        }
        .padding(20)
    }
}

private struct AppearancePane: View {
    @AppStorage(SettingsKeys.appearance) private var appearance: String = "system"

    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                Text("Match System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }
        }
        .padding(20)
    }
}

private struct AttachmentsPane: View {
    @AppStorage(SettingsKeys.downloadDirectory) private var downloadDirectory: String = ""

    var body: some View {
        Form {
            HStack {
                TextField("Save attachments to", text: $downloadDirectory)
                    .textFieldStyle(.roundedBorder)
                Button("Choose…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        downloadDirectory = url.path
                    }
                }
            }
            Text("Leave empty to use ~/Downloads (the backend default).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(20)
    }
}

/// Centralised storage keys so views and services agree on the same names.
enum SettingsKeys {
    static let keepBackendOnQuit    = "settings.keepBackendOnQuit"
    static let backendBinaryPath    = "settings.backendBinaryPath"
    static let notificationsEnabled = "settings.notificationsEnabled"
    static let dockBadgeEnabled     = "settings.dockBadgeEnabled"
    static let notifyOnFocusedChat  = "settings.notifyOnFocusedChat"
    static let appearance           = "settings.appearance"
    static let downloadDirectory    = "settings.downloadDirectory"
    static let interfaceZoomLevel   = "settings.interfaceZoomLevel"
}
