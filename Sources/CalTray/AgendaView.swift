import Combine
import ServiceManagement
import SwiftUI

/// View state held in ObservableObjects: @State is a macro whose plugin ships only with Xcode,
/// not the Command Line Tools that build.sh uses.
final class AgendaState: ObservableObject {
    @Published var now = Date()
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
}

final class HoverState: ObservableObject {
    @Published var hovering = false
}

/// Popover content: the merged agenda of all visible calendars, grouped by day.
struct AgendaView: View {
    @ObservedObject var store: CalendarStore
    @StateObject private var state = AgendaState()
    let onClose: () -> Void

    private let clock = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            if store.showingOutlookSettings {
                OutlookSettingsView(outlook: store.outlook, web: store.outlookWeb, onDone: { store.showingOutlookSettings = false })
            } else if store.hasCalendars {
                if store.outlookWeb.state == .needsSignIn {
                    OutlookExpiredBanner(web: store.outlookWeb)
                }
                MonthGrid(store: store, onOpenCalendar: { store.openCalendarApp(); onClose() })
                Divider()
                switch store.mode {
                case .day:
                    DayTimeline(store: store, now: state.now,
                                onOpen: { store.openInCalendar($0); onClose() },
                                onJoin: { NSWorkspace.shared.open($0); onClose() })
                case .list:
                    agenda
                case .reminders:
                    RemindersList(store: store, now: state.now)
                }
            } else if store.access == .denied {
                denied
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
            Divider()
            footer
        }
        .frame(width: 360)
        .onReceive(clock) { state.now = $0 }
    }

    private var agenda: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                ForEach(store.days) { day in
                    Section {
                        if day.events.isEmpty && store.reminders(on: day.id).isEmpty {
                            Text(store.accounts.isEmpty ? "No calendars found" : "No events")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                        }
                        ForEach(day.events) { event in
                            EventRow(event: event, day: day.id, now: state.now,
                                     onOpen: { store.openInCalendar(event); onClose() },
                                     onJoin: { url in NSWorkspace.shared.open(url); onClose() })
                        }
                        ForEach(store.reminders(on: day.id)) { item in
                            ReminderRow(item: item, store: store, now: state.now, indent: EventRow.timeWidth + 10)
                        }
                    } header: {
                        dayHeader(day.id)
                    }
                }
            }
            .padding(.bottom, 6)
        }
        .frame(maxHeight: 400)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func dayHeader(_ day: Date) -> some View {
        let calendar = Calendar.current
        let name = calendar.isDateInToday(day) ? "Today"
            : calendar.isDateInTomorrow(day) ? "Tomorrow"
            : day.formatted(.dateTime.weekday(.wide))
        return HStack {
            Text(name).font(.subheadline.weight(.semibold))
            Text(day.formatted(.dateTime.day().month(.abbreviated)))
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.regularMaterial)
    }

    private var denied: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("CalTray needs access to your calendars.")
                .font(.callout)
            Button("Open Privacy Settings") {
                NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                onClose()
            }
            Button("Connect Outlook…") { store.showingOutlookSettings = true }
                .buttonStyle(.link)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }

    private var footer: some View {
        HStack {
            calendarsMenu
            Spacer()
            Picker("View", selection: $store.mode) {
                Image(systemName: "calendar.day.timeline.left").help("Day").tag(CalendarStore.Mode.day)
                Image(systemName: "list.bullet").help("List").tag(CalendarStore.Mode.list)
                Image(systemName: "checklist").help("Reminders").tag(CalendarStore.Mode.reminders)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(!store.hasCalendars || store.showingOutlookSettings)
            Spacer()
            SyncButton(outlook: store.outlook, web: store.outlookWeb, calendarsSyncing: store.isSyncingCalendars,
                       calendarsLastSync: store.calendarsLastSync, action: store.syncNow)
            settingsMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var calendarsMenu: some View {
        Menu {
            ForEach(store.accounts) { account in
                Section(account.title) {
                    ForEach(account.calendars) { calendar in
                        Toggle(isOn: Binding(
                            get: { !store.hiddenCalendarIDs.contains(calendar.id) },
                            set: { _ in store.toggle(calendar) }
                        )) {
                            Label(calendar.title, systemImage: calendar.isReminders ? "checklist" : "calendar")
                        }
                    }
                    let allVisible = account.calendars.allSatisfy { !store.hiddenCalendarIDs.contains($0.id) }
                    Button(allVisible ? "Hide All in \(account.title)" : "Show All in \(account.title)") {
                        store.setAccount(account, visible: !allVisible)
                    }
                }
            }
        } label: {
            Label(calendarsLabel, systemImage: "line.3.horizontal.decrease.circle")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(!store.hasCalendars)
    }

    private var calendarsLabel: String {
        let all = store.accounts.flatMap(\.calendars)
        let hidden = all.filter { store.hiddenCalendarIDs.contains($0.id) }.count
        return hidden == 0 ? "All Calendars" : "\(all.count - hidden) of \(all.count) Calendars"
    }

    private var settingsMenu: some View {
        Menu {
            Picker("List Shows", selection: $store.daysAhead) {
                Text("Today").tag(1)
                Text("3 Days").tag(3)
                Text("7 Days").tag(7)
                Text("14 Days").tag(14)
                Text("30 Days").tag(30)
            }
            Toggle("Next Event in Menu Bar", isOn: $store.showNextInMenuBar)
            Toggle("Launch at Login", isOn: Binding(
                get: { state.launchAtLogin },
                set: { on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    state.launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
            Button(store.outlook.isSignedIn || store.outlookWeb.isConnected ? "Outlook Account…" : "Connect Outlook…") {
                store.showingOutlookSettings = true
            }
            Divider()
            Button("Quit CalTray") {
                // Quitting while the popover is open can leave the auto-hidden Dock unable to slide in, so it closes first.
                onClose()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { NSApp.terminate(nil) }
            }
        } label: {
            Image(systemName: "gearshape")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Footer button that refetches all calendars; shows a spinner while any source is syncing.
private struct SyncButton: View {
    @ObservedObject var outlook: OutlookCalendar
    @ObservedObject var web: OutlookWeb
    let calendarsSyncing: Bool
    let calendarsLastSync: Date?
    let action: () -> Void

    var body: some View {
        let syncing = calendarsSyncing || outlook.isSyncing || web.isSyncing
        Button(action: action) {
            if syncing {
                ProgressView().controlSize(.small).frame(width: 16, height: 16)
            } else {
                Image(systemName: "arrow.clockwise")
            }
        }
        .buttonStyle(.borderless)
        .disabled(syncing)
        .help(tooltip(syncing: syncing))
    }

    /// "Sync Now" (or "Syncing…"), then the last sync time of each connected source.
    private func tooltip(syncing: Bool) -> String {
        var lines = [syncing ? "Syncing…" : "Sync Now"]
        if let date = calendarsLastSync { lines.append("macOS Calendars: \(Self.format(date))") }
        if outlook.isSignedIn { lines.append("Outlook: \(outlook.lastSync.map(Self.format) ?? "never")") }
        if web.isConnected { lines.append("Outlook on the web: \(web.lastSync.map(Self.format) ?? "never")") }
        return lines.joined(separator: "\n")
    }

    private static func format(_ date: Date) -> String {
        Calendar.current.isDateInToday(date)
            ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(date: .abbreviated, time: .shortened)
    }
}

private struct EventRow: View {
    /// Width of the start and end times on the left.
    static let timeWidth: CGFloat = 46

    let event: AgendaEvent
    let day: Date
    let now: Date
    let onOpen: () -> Void
    let onJoin: (URL) -> Void
    @StateObject private var hover = HoverState()

    var body: some View {
        let ongoing = event.isOngoing(at: now) && !event.isAllDay
        let ended = event.hasEnded(at: now)
        HStack(alignment: .top, spacing: 10) {
            times
                .frame(width: Self.timeWidth, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2)
                .fill(event.color)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(2)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let location = event.location, event.meetingURL == nil || !location.contains("://") {
                    Text(location)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if let url = event.meetingURL, !ended {
                Button { onJoin(url) } label: {
                    Label("Join", systemImage: "video.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(ongoing ? .green : .accentColor)
                .help(url.absoluteString)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(ongoing ? event.color.opacity(0.14) : hover.hovering ? Color.primary.opacity(0.06) : .clear)
        )
        .padding(.horizontal, 4)
        .opacity(ended ? 0.5 : 1)
        .contentShape(Rectangle())
        .onHover { hover.hovering = $0 && !event.isOutlook }
        .onTapGesture(count: 2) { if !event.isOutlook { onOpen() } }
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

    /// Start over end on the left; "…" for a start or end on another day; "all-day" for all-day events.
    private var times: some View {
        let calendar = Calendar.current
        return VStack(alignment: .trailing, spacing: 1) {
            if event.isAllDay {
                Text("all-day")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else {
                let startsToday = calendar.isDate(event.start, inSameDayAs: day)
                let endsToday = calendar.isDate(event.end.addingTimeInterval(-1), inSameDayAs: day)
                Text(startsToday ? event.start.formatted(date: .omitted, time: .shortened) : "…")
                    .font(.caption.weight(.semibold).monospacedDigit())
                Text(endsToday ? event.end.formatted(date: .omitted, time: .shortened) : "…")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.top, 2)
    }

    private var subtitle: String {
        let source = event.accountTitle.isEmpty || event.accountTitle == event.calendarTitle
            ? event.calendarTitle : "\(event.calendarTitle) · \(event.accountTitle)"
        guard event.isOngoing(at: now), !event.isAllDay else { return source }
        return "\(CalendarStore.duration(event.end.timeIntervalSince(now))) left · \(source)"
    }
}

/// Shown at the top of the popover while the Outlook on the web session has expired.
private struct OutlookExpiredBanner: View {
    @ObservedObject var web: OutlookWeb

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("Outlook sign-in expired")
                    .font(.callout.weight(.semibold))
                Text(web.lastSync.map { "Outlook events as of \($0.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "Outlook events are not up to date")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Sign In…") { web.signIn() }
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.15))
    }
}
