import AppKit
import SwiftUI

/// Native `NSSearchField` wrapper. SwiftUI's `TextField` maps Escape to the
/// completion popup (`complete:`) rather than cancel, so "Esc clears the
/// filter" — a TUI-parity behavior — can't be built on it. `NSSearchField`
/// gives us Esc-to-clear, the magnifier icon, and the clear button natively.
struct SearchField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    @Environment(\.interfaceZoomScale) private var zoomScale

    /// Bump to move keyboard focus into the field (e.g. ⌘L).
    var focusToken: Int = 0

    /// Called when the user hits Esc while the field is already empty —
    /// e.g. to close a find bar or drop focus.
    var onCancelWhenEmpty: (() -> Void)? = nil

    /// Focus the field as soon as it lands in a window (find-in-chat bar).
    var focusOnAppear: Bool = false

    /// ↑/↓ pressed while the field has focus — lets the chat sidebar walk
    /// its (filtered) list without the user leaving the search box.
    var onMoveUp: (() -> Void)? = nil
    var onMoveDown: (() -> Void)? = nil

    /// Return pressed. When set, replaces the default drop-focus behavior —
    /// e.g. "open the highlighted chat and focus the composer".
    var onSubmit: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.font = NSFont.systemFont(ofSize: 13.5 * zoomScale)
        field.delegate = context.coordinator
        field.sendsSearchStringImmediately = true
        field.sendsWholeSearchString = false
        if focusOnAppear {
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.parent = self
        let pointSize = 13.5 * zoomScale
        if abs((field.font?.pointSize ?? 0) - pointSize) > 0.1 {
            field.font = NSFont.systemFont(ofSize: pointSize)
            field.invalidateIntrinsicContentSize()
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: SearchField
        var lastFocusToken: Int

        init(parent: SearchField) {
            self.parent = parent
            self.lastFocusToken = parent.focusToken
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            // Escape arrives as complete: (the NSTextField autocompletion
            // binding) unless something upstream rewrites it — treat both
            // spellings as cancel.
            case #selector(NSResponder.cancelOperation(_:)),
                 #selector(NSStandardKeyBindingResponding.complete(_:)):
                if parent.text.isEmpty {
                    parent.onCancelWhenEmpty?()
                    control.window?.makeFirstResponder(nil)
                } else {
                    parent.text = ""
                    (control as? NSSearchField)?.stringValue = ""
                }
                return true
            case #selector(NSResponder.insertNewline(_:)):
                if let onSubmit = parent.onSubmit {
                    onSubmit()
                } else {
                    // Return drops focus so arrow keys go to list navigation.
                    control.window?.makeFirstResponder(nil)
                }
                return true
            case #selector(NSResponder.moveUp(_:)):
                if let onMoveUp = parent.onMoveUp {
                    onMoveUp()
                    return true
                }
                return false
            case #selector(NSResponder.moveDown(_:)):
                if let onMoveDown = parent.onMoveDown {
                    onMoveDown()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
