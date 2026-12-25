import SwiftUI

/// "Today" / "Yesterday" / `EEEE, MMM d` — drawn between message groups when
/// the calendar day flips. Mirrors the logic in `tui/src/ui/message_view.rs`.
struct DaySeparator: View {
    let date: Date
    @Environment(\.interfaceZoomScale) private var zoomScale

    var body: some View {
        HStack {
            line
            Text(label)
                .font(AppTypography.font(size: 12, scale: zoomScale, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
            line
        }
        .padding(.vertical, 4)
    }

    private var line: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.2))
            .frame(height: 1)
    }

    private var label: String {
        let cal = Calendar.current
        if cal.isDateInToday(date) { return "Today" }
        if cal.isDateInYesterday(date) { return "Yesterday" }
        let f = DateFormatter()
        f.locale = .current
        if cal.isDate(date, equalTo: .now, toGranularity: .weekOfYear) {
            f.dateFormat = "EEEE"
        } else {
            f.dateFormat = "EEE, MMM d"
        }
        return f.string(from: date)
    }
}
