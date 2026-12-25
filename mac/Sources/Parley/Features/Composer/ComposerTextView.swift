import AppKit
import SwiftUI

struct ComposerTextInsertion: Equatable {
    let id = UUID()
    let text: String
}

/// Multi-line text input that distinguishes Enter (send) from Shift+Enter
/// (newline). SwiftUI's `TextEditor` does not give us a way to override that
/// keystroke, so we wrap `NSTextView` ourselves.
///
/// The wrapper reports its content height through `measuredHeight` so the
/// parent can size it: one line tall when empty, growing with the text up to
/// the parent's cap, after which the inner scroller takes over.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Environment(\.interfaceZoomScale) private var zoomScale
    var onSubmit: () -> Void
    var onPasteImage: (NSImage) -> Void

    /// Bump to grab keyboard focus (the Enter-to-start-typing flow).
    var focusToken: Int = 0

    /// A one-shot insertion requested by a sibling control such as the emoji
    /// picker. Keeping it in this AppKit wrapper preserves the text view's
    /// selection instead of always appending at the end of the binding.
    var pendingInsertion: ComposerTextInsertion?

    /// Esc pressed with the composer focused — used to hop back to search.
    var onEscape: (() -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text, measuredHeight: $measuredHeight, onSubmit: onSubmit)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        let tv = ComposerPasteTextView(frame: .zero)
        scroll.documentView = tv

        tv.minSize = .zero
        tv.maxSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.containerSize = NSSize(
            width: scroll.contentSize.width,
            height: CGFloat.greatestFiniteMagnitude
        )
        tv.textContainer?.widthTracksTextView = true
        tv.delegate = context.coordinator
        tv.onPasteImage = onPasteImage
        tv.isRichText = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticDataDetectionEnabled = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.allowsUndo = true
        tv.font = NSFont.systemFont(ofSize: 15 * zoomScale)
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.string = text

        // Wire our key handler. Replace the doCommand selector chain.
        context.coordinator.textView = tv
        scroll.hasVerticalScroller = true
        scroll.verticalScroller?.controlSize = .small
        scroll.drawsBackground = false
        tv.drawsBackground = false

        context.coordinator.reportHeight(of: tv)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        let pointSize = 15 * zoomScale
        if abs((tv.font?.pointSize ?? 0) - pointSize) > 0.1 {
            tv.font = NSFont.systemFont(ofSize: pointSize)
            context.coordinator.reportHeight(of: tv)
        }
        if tv.string != text {
            tv.string = text
            context.coordinator.reportHeight(of: tv)
        }
        context.coordinator.onSubmit = onSubmit
        context.coordinator.onEscape = onEscape
        (tv as? ComposerPasteTextView)?.onPasteImage = onPasteImage
        if focusToken != context.coordinator.lastFocusToken {
            context.coordinator.lastFocusToken = focusToken
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
            }
        }
        if let pendingInsertion,
           pendingInsertion.id != context.coordinator.lastInsertionID {
            context.coordinator.lastInsertionID = pendingInsertion.id
            DispatchQueue.main.async {
                tv.window?.makeFirstResponder(tv)
                tv.insertText(pendingInsertion.text, replacementRange: tv.selectedRange())
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        @Binding var text: String
        @Binding var measuredHeight: CGFloat
        var onSubmit: () -> Void
        var onEscape: (() -> Void)?
        var lastFocusToken: Int = 0
        var lastInsertionID: UUID?
        weak var textView: NSTextView?

        init(text: Binding<String>, measuredHeight: Binding<CGFloat>, onSubmit: @escaping () -> Void) {
            _text = text
            _measuredHeight = measuredHeight
            self.onSubmit = onSubmit
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            text = tv.string
            reportHeight(of: tv)
        }

        /// Content height = laid-out text height + the vertical insets.
        /// Deferred a tick so we never mutate view state mid-update.
        func reportHeight(of tv: NSTextView) {
            guard let lm = tv.layoutManager, let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let height = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            Task { @MainActor [weak self] in
                guard let self, abs(self.measuredHeight - height) > 0.5 else { return }
                self.measuredHeight = height
            }
        }

        /// Intercept the Return key. Plain Return = submit; Shift+Return is
        /// allowed through the responder chain so AppKit inserts a newline.
        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.insertNewline(_:)) {
                let event = NSApp.currentEvent
                if event?.modifierFlags.contains(.shift) == true {
                    return false
                }
                onSubmit()
                return true
            }
            if selector == #selector(NSResponder.cancelOperation(_:)), let onEscape {
                onEscape()
                return true
            }
            return false
        }
    }
}

/// An otherwise-standard composer text view that gives image data priority
/// when the user invokes Paste. Clipboard text still follows NSTextView's
/// native implementation, including selection replacement and undo support.
@MainActor
final class ComposerPasteTextView: NSTextView {
    var onPasteImage: ((NSImage) -> Void)?

    override func paste(_ sender: Any?) {
        guard !pasteImageIfAvailable(route: "paste") else { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard !pasteImageIfAvailable(route: "paste-as-plain-text") else { return }
        super.pasteAsPlainText(sender)
    }

    override func pasteAsRichText(_ sender: Any?) {
        guard !pasteImageIfAvailable(route: "paste-as-rich-text") else { return }
        super.pasteAsRichText(sender)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if modifiers == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           pasteImageIfAvailable(route: "command-v") {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    static func image(from pasteboard: NSPasteboard) -> NSImage? {
        (pasteboard.readObjects(forClasses: [NSImage.self]) as? [NSImage])?.first
    }

    private func pasteImageIfAvailable(route: String) -> Bool {
        guard let image = Self.image(from: .general) else { return false }
        Diagnostics.shared.debug("composer-paste", "image paste intercepted route=\(route)")
        onPasteImage?(image)
        return true
    }
}
