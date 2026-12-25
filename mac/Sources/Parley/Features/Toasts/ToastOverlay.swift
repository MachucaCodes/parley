import SwiftUI

/// Anchors a stack of toast bubbles. Each bubble auto-dismisses after 3
/// seconds, or earlier on click. PRD §4.6 — three severities, stacked,
/// transient.
struct ToastOverlay: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(store.toasts) { toast in
                ToastBubble(toast: toast) {
                    store.toasts.removeAll { $0.id == toast.id }
                }
            }
        }
        .padding()
    }
}

private struct ToastBubble: View {
    let toast: Toast
    let onDismiss: () -> Void

    /// Standard auto-dismiss for transient feedback.
    private static let dismissAfter: TimeInterval = 3

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(toast.text).lineLimit(3)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .foregroundStyle(tint)
        .onTapGesture { onDismiss() }
        .task {
            try? await Task.sleep(nanoseconds: UInt64(Self.dismissAfter * 1_000_000_000))
            onDismiss()
        }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var icon: String {
        switch toast.severity {
        case .info:    return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .error:   return "xmark.octagon.fill"
        }
    }

    private var tint: Color {
        switch toast.severity {
        case .info:    return .blue
        case .success: return .green
        case .error:   return .red
        }
    }
}
