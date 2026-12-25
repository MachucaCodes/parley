import SwiftUI

/// Three-pane shell: sidebar (chat list), message thread, optional right
/// sidebar (Phase 2 chat-info). Real content lands in the
/// `sidebar` / `messageview` / `composer` todos.
struct MainSplitView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var connection: AppConnection

    var body: some View {
        NavigationSplitView {
            ChatListView()
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
        } detail: {
            HStack(spacing: 0) {
                FillSpaceLayout { MessageThreadView() }
                if store.chatInfoVisible,
                   let id = store.selectedChatID,
                   let chat = store.chats.first(where: { $0.id == id }) {
                    Divider()
                    ChatInfoView(chat: chat)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.18), value: store.chatInfoVisible)
        }
        .toolbar {
            ToolbarItemGroup(placement: .status) {
                ConnectionIndicator()
                PhoneStatusIndicator()
                ModelProgressIndicator()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.chatInfoVisible.toggle()
                } label: {
                    Image(systemName: store.chatInfoVisible ? "sidebar.right" : "info.circle")
                }
                .disabled(store.selectedChatID == nil)
                .help("Show/Hide chat info")
                .keyboardShortcut("i", modifiers: [.command, .option])
            }
        }
        .sheet(isPresented: $store.createGroupVisible) {
            CreateGroupSheet()
                .environmentObject(store)
        }
    }
}

/// Takes all the space it is offered and hands it to its content without
/// measuring the content first.
///
/// Stacks and split views size their children by asking how each would
/// look at zero and at unlimited width. For the message thread that means
/// laying out every bubble's text two extra times, once a character per
/// line, which made opening a chat slow. The thread always fills the pane
/// anyway, so it never needs to be asked.
struct FillSpaceLayout: Layout {
    /// What to report when asked for an ideal size.
    private static let idealLength: CGFloat = 480

    /// Like a colour fill: exactly what is offered, even unlimited space,
    /// so stacks treat it as fully flexible.
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(
            width: proposal.width ?? Self.idealLength,
            height: proposal.height ?? Self.idealLength
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    func spacing(subviews: Subviews, cache: inout ()) -> ViewSpacing {
        ViewSpacing()
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}
