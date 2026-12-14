import SwiftUI

/// Mini month calendar: today in red, the selected day filled, weekends dimmed, coloured dots for each calendar with
/// events.
struct MonthGrid: View {
    @ObservedObject var store: CalendarStore
    let onOpenCalendar: () -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 0), count: 7)

    var body: some View {
        VStack(spacing: 4) {
            header
            LazyVGrid(columns: columns, spacing: 0) {
                ForEach(Self.weekdaySymbols.indices, id: \.self) { index in
                    Text(Self.weekdaySymbols[index])
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(height: 16)
                }
                ForEach(store.monthGrid, id: \.self) { day in
                    DayCell(day: day,
                            inMonth: Calendar.current.isDate(day, equalTo: store.displayedMonth, toGranularity: .month),
                            isSelected: day == store.selectedDay,
                            dots: store.monthDots[day] ?? [],
                            reminderColor: store.reminders(on: day).first?.color)
                        .onTapGesture {
                            store.selectedDay = day
                            store.mode = .day
                        }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(store.displayedMonth.formatted(.dateTime.month(.wide)))
                .font(.headline)
            + Text(" " + store.displayedMonth.formatted(.dateTime.year()))
                .font(.headline)
                .foregroundColor(.secondary)
            Spacer()
            let onToday = Calendar.current.isDateInToday(store.selectedDay)
                && Calendar.current.isDate(Date(), equalTo: store.displayedMonth, toGranularity: .month)
            if !onToday {
                Button("Today") { store.goToToday() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Button { store.moveMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
            Button { store.moveMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
            Button(action: onOpenCalendar) { Image(systemName: "arrow.up.forward.app") }
                .buttonStyle(.borderless)
                .help("Open Calendar")
        }
        .padding(.horizontal, 2)
    }

    /// Very short weekday names starting at the locale's first weekday.
    private static var weekdaySymbols: [String] {
        let calendar = Calendar.current
        let symbols = calendar.veryShortWeekdaySymbols
        let first = calendar.firstWeekday - 1
        return Array(symbols[first...] + symbols[..<first])
    }
}

private final class DayHover: ObservableObject {
    @Published var hovering = false
}

private struct DayCell: View {
    let day: Date
    let inMonth: Bool
    let isSelected: Bool
    let dots: [Color]
    /// List colour of the first reminder due that day; nil when there is none.
    let reminderColor: Color?
    @StateObject private var hover = DayHover()

    var body: some View {
        let calendar = Calendar.current
        let isToday = calendar.isDateInToday(day)
        // Selected: filled, red on today and the accent colour on other days. Today, when another day is
        // selected: red on a faint red circle.
        let fill: Color = isSelected ? (isToday ? .red : .accentColor)
            : isToday ? Color.red.opacity(0.18)
            : hover.hovering ? Color.primary.opacity(0.08) : .clear
        let text: Color = isSelected ? .white
            : isToday ? .red
            : !inMonth ? Color.secondary.opacity(0.5)
            : calendar.isDateInWeekend(day) ? .secondary : .primary
        VStack(spacing: 2) {
            Text("\(calendar.component(.day, from: day))")
                .font(.system(size: 12, weight: isToday || isSelected ? .bold : .regular).monospacedDigit())
                .foregroundStyle(text)
                .frame(width: 24, height: 24)
                .background(Circle().fill(fill))
            HStack(spacing: 2) {
                ForEach(dots.prefix(reminderColor == nil ? 4 : 3).indices, id: \.self) { index in
                    Circle().fill(dots[index]).frame(width: 4, height: 4)
                }
                if let reminderColor {
                    Circle().strokeBorder(reminderColor, lineWidth: 1.2).frame(width: 5, height: 5)
                }
            }
            .frame(height: 4)
            .opacity(inMonth ? 1 : 0.5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .contentShape(Rectangle())
        .onHover { hover.hovering = $0 }
    }
}
