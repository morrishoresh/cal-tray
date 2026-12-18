import SwiftUI

/// Hour grid of the selected day: all-day events as chips on top, timed events as coloured blocks
/// side by side where they overlap, and a red line at the current time.
struct DayTimeline: View {
    @ObservedObject var store: CalendarStore
    let now: Date
    let onOpen: (AgendaEvent) -> Void
    let onJoin: (URL) -> Void

    private let hourHeight: CGFloat = 44
    private let labelWidth: CGFloat = 46
    /// Shortest duration an event is drawn with, so short events stay readable.
    private static let minimumDuration: TimeInterval = 25 * 60

    var body: some View {
        VStack(spacing: 0) {
            dayHeader
            allDay
            dayReminders
            Divider()
            timeline
        }
    }

    private var dayHeader: some View {
        let calendar = Calendar.current
        let day = store.selectedDay
        let name = calendar.isDateInToday(day) ? "Today"
            : calendar.isDateInTomorrow(day) ? "Tomorrow"
            : calendar.isDateInYesterday(day) ? "Yesterday"
            : day.formatted(.dateTime.weekday(.wide))
        let timed = store.selectedEvents.filter { !$0.isAllDay }
        return HStack(spacing: 6) {
            Text(name).font(.subheadline.weight(.semibold))
            Text(day.formatted(.dateTime.day().month(.wide)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
            if !timed.isEmpty {
                Text(timed.count == 1 ? "1 event" : "\(timed.count) events")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.primary.opacity(0.08)))
            }
            Button { store.moveDay(by: -1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(.borderless)
            Button { store.moveDay(by: 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private var allDay: some View {
        let events = store.selectedEvents.filter(\.isAllDay)
        if !events.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(events) { event in
                        Text(event.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(event.color.gradient))
                            .help("\(event.title) · \(event.calendarTitle)")
                            .onTapGesture(count: 2) { if !event.isOutlook { onOpen(event) } }
                    }
                }
                .padding(.horizontal, 14)
            }
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder
    private var dayReminders: some View {
        let items = store.reminders(on: store.selectedDay)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items.prefix(3)) { item in
                    ReminderRow(item: item, store: store, now: now, compact: true)
                }
                if items.count > 3 {
                    Button("\(items.count - 3) more reminders…") { store.mode = .reminders }
                        .buttonStyle(.link)
                        .font(.caption)
                        .padding(.leading, 40)
                        .padding(.vertical, 2)
                }
            }
            .padding(.bottom, 4)
        }
    }

    private var timeline: some View {
        ScrollViewReader { proxy in
            ScrollView {
                ZStack(alignment: .topLeading) {
                    hourLines
                    GeometryReader { geometry in
                        let width = geometry.size.width - labelWidth - 10
                        ForEach(placed) { item in
                            let columnWidth = width / CGFloat(item.columns)
                            let y = offset(of: item.start)
                            let height = max(offset(of: item.end) - y, 18)
                            EventBlock(event: item.event, now: now, height: height,
                                       onOpen: { onOpen(item.event) }, onJoin: onJoin)
                                .frame(width: columnWidth - 2, height: height - 2)
                                .offset(x: labelWidth + 4 + columnWidth * CGFloat(item.column), y: y + 1)
                        }
                        if Calendar.current.isDate(now, inSameDayAs: store.selectedDay) {
                            nowLine(width: geometry.size.width)
                                .offset(y: offset(of: now) - 4)
                        }
                    }
                }
                .frame(height: hourHeight * 24)
                .padding(.vertical, 8)
            }
            .frame(height: max(220, 330 - CGFloat(min(store.reminders(on: store.selectedDay).count, 4)) * 24))
            .overlay {
                if store.selectedEvents.isEmpty {
                    Text("No events")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                }
            }
            .onAppear { scroll(proxy) }
            .onChange(of: store.selectedDay) { _ in scroll(proxy) }
        }
    }

    private var hourLines: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                HStack(alignment: .top, spacing: 6) {
                    Text(hourLabel(hour))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: labelWidth - 6, alignment: .trailing)
                        .offset(y: -6)
                    // The hour line, and a fainter one at the half hour.
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 1)
                        Spacer().frame(height: hourHeight / 2 - 1)
                        Rectangle()
                            .fill(Color.primary.opacity(0.035))
                            .frame(height: 1)
                        Spacer(minLength: 0)
                    }
                }
                .frame(height: hourHeight, alignment: .top)
                .id(hour)
            }
        }
    }

    private func nowLine(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text(now.formatted(date: .omitted, time: .shortened))
                .font(.system(size: 9, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 3)
                .background(Capsule().fill(Color.red))
                .frame(width: labelWidth, alignment: .trailing)
            Circle().fill(Color.red).frame(width: 7, height: 7)
            Rectangle().fill(Color.red).frame(height: 1.5)
        }
        .frame(width: width, height: 8)
        .allowsHitTesting(false)
    }

    private func hourLabel(_ hour: Int) -> String {
        let date = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: store.selectedDay) ?? store.selectedDay
        return date.formatted(.dateTime.hour())
    }

    private func offset(of date: Date) -> CGFloat {
        CGFloat(date.timeIntervalSince(store.selectedDay) / 3600) * hourHeight
    }

    /// Scrolls to an hour before the current time on today, otherwise to the first event (or 8:00).
    private func scroll(_ proxy: ScrollViewProxy) {
        let calendar = Calendar.current
        let hour: Int
        if calendar.isDate(now, inSameDayAs: store.selectedDay) {
            hour = calendar.component(.hour, from: now) - 1
        } else if let first = placed.map(\.start).min() {
            hour = calendar.component(.hour, from: first)
        } else {
            hour = 8
        }
        DispatchQueue.main.async { proxy.scrollTo(min(max(hour, 0), 16), anchor: .top) }
    }

    private struct Placed: Identifiable {
        let event: AgendaEvent
        let start: Date
        let end: Date
        let column: Int
        let columns: Int
        var id: String { event.id }
    }

    /// Timed events clipped to the day and placed in columns: events that overlap, directly or through
    /// others, form a cluster, and each takes the first column free at its start.
    private var placed: [Placed] {
        let day = store.selectedDay
        let next = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let items = store.selectedEvents.filter { !$0.isAllDay }.map { event in
            let start = max(event.start, day)
            let end = min(max(event.end, start.addingTimeInterval(Self.minimumDuration)), next)
            return (event: event, start: start, end: end)
        }
        .sorted { ($0.start, $1.end) < ($1.start, $0.end) }

        var result: [Placed] = []
        var cluster: [(event: AgendaEvent, start: Date, end: Date, column: Int)] = []
        var columnEnds: [Date] = []
        var clusterEnd = Date.distantPast
        func flush() {
            result += cluster.map { Placed(event: $0.event, start: $0.start, end: $0.end, column: $0.column, columns: columnEnds.count) }
            cluster = []
            columnEnds = []
        }
        for item in items {
            if item.start >= clusterEnd { flush() }
            let column = columnEnds.firstIndex { $0 <= item.start } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(item.end) } else { columnEnds[column] = item.end }
            cluster.append((item.event, item.start, item.end, column))
            clusterEnd = max(clusterEnd, item.end)
        }
        flush()
        return result
    }
}

private final class BlockHover: ObservableObject {
    @Published var hovering = false
}

private struct EventBlock: View {
    let event: AgendaEvent
    let now: Date
    let height: CGFloat
    let onOpen: () -> Void
    let onJoin: (URL) -> Void
    @StateObject private var hover = BlockHover()

    var body: some View {
        let ended = event.hasEnded(at: now)
        let ongoing = event.isOngoing(at: now)
        let fill = ended ? 0.12 : hover.hovering ? 0.38 : 0.26
        ZStack(alignment: .topLeading) {
            // Lit from the top, with a hairline edge in the event's colour; ongoing events get a full-strength edge.
            RoundedRectangle(cornerRadius: 6)
                .fill(LinearGradient(colors: [event.color.opacity(fill + 0.06), event.color.opacity(fill - 0.04)],
                                     startPoint: .top, endPoint: .bottom))
            HStack(spacing: 0) {
                Rectangle().fill(event.color).frame(width: 3)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(event.color.opacity(ongoing ? 1 : 0.3), lineWidth: ongoing ? 1.5 : 0.5)
            HStack(alignment: .top, spacing: 2) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(event.title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(height > 40 ? 2 : 1)
                    if height > 32 {
                        Text(timeText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if let url = event.meetingURL, !ended {
                    Button { onJoin(url) } label: {
                        Image(systemName: "video.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 15)
                            .background(RoundedRectangle(cornerRadius: 4).fill(ongoing ? Color.green : event.color))
                    }
                    .buttonStyle(.plain)
                    .help("Join meeting")
                }
            }
            .padding(.leading, 7)
            .padding(.trailing, 3)
            .padding(.vertical, 2)
        }
        .opacity(ended ? 0.6 : 1)
        .contentShape(Rectangle())
        .onHover { hover.hovering = $0 && !event.isOutlook }
        .onTapGesture(count: 2) { if !event.isOutlook { onOpen() } }
        .help("\(event.title)\n\(timeText) · \(event.calendarTitle)" + (event.location.map { "\n\($0)" } ?? ""))
        .contextMenu {
            if !event.isOutlook { Button("Open in Calendar", action: onOpen) }
            if let url = event.meetingURL {
                Button("Join Meeting") { onJoin(url) }
                Button("Copy Meeting Link") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                }
            }
        }
    }

    private var timeText: String {
        "\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))"
    }
}
