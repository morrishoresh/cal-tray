import AppKit
import EventKit
import SwiftUI

/// One occurrence of an event, copied out of EventKit or Microsoft Graph for display.
struct AgendaEvent: Identifiable {
    let id: String
    let eventIdentifier: String
    let title: String
    let start: Date
    let end: Date
    let isAllDay: Bool
    let calendarID: String
    let color: Color
    let calendarTitle: String
    let accountTitle: String
    let location: String?
    let meetingURL: URL?
    /// Outlook on the web page of an Outlook event; nil for EventKit events.
    var webLink: URL? = nil

    /// Outlook events do not open on click: Outlook for Mac has no way to open a given event.
    var isOutlook: Bool { webLink != nil }

    func isOngoing(at now: Date) -> Bool { start <= now && now < end }
    func hasEnded(at now: Date) -> Bool { end <= now }
}

struct AgendaDay: Identifiable {
    let id: Date
    let events: [AgendaEvent]
}

/// A calendar or reminder list in the calendar filter.
struct CalendarEntry: Identifiable {
    let id: String
    let title: String
    let isReminders: Bool
}

/// The calendars of one account (EventKit source or Outlook), for the calendar filter.
struct AccountCalendars: Identifiable {
    let id: String
    let title: String
    let calendars: [CalendarEntry]
}

/// An incomplete reminder from the Reminders app, or a projected later occurrence of a repeating one.
struct ReminderItem: Identifiable {
    /// Identifies the occurrence, not the reminder: EventKit keeps the identifier of a repeating reminder when
    /// completing it moves its due date, and LazyVStack can keep showing the old row for an unchanged id.
    let id: String
    /// calendarItemIdentifier of the reminder in EventKit.
    let reminderID: String
    let title: String
    let due: Date?
    let hasTime: Bool
    let color: Color
    let listTitle: String
    /// 1 (high) to 9 (low); 0 for none.
    let priority: Int
    let recurrence: Recurrence?
    /// A later occurrence of a repeating reminder: shown, but it cannot be ticked off.
    var isProjected = false

    /// This reminder's occurrence on `day`, keeping its time of day.
    func projected(on day: Date) -> ReminderItem {
        let calendar = Calendar.current
        var date = day
        if hasTime, let due {
            let time = calendar.dateComponents([.hour, .minute], from: due)
            date = calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: day) ?? day
        }
        return ReminderItem(id: Self.occurrenceID(reminderID, due: day) + "/projected", reminderID: reminderID, title: title,
                            due: date, hasTime: hasTime, color: color, listTitle: listTitle, priority: priority,
                            recurrence: recurrence, isProjected: true)
    }

    static func occurrenceID(_ reminderID: String, due: Date?) -> String {
        "\(reminderID)@\(due.map { String($0.timeIntervalSince1970) } ?? "undated")"
    }

    /// False for an occurrence of a repeating reminder due after today: ticking it would skip that occurrence.
    func canToggle(at now: Date) -> Bool {
        if isProjected { return false }
        guard recurrence != nil, let due else { return true }
        let calendar = Calendar.current
        return calendar.startOfDay(for: due) <= calendar.startOfDay(for: now)
    }

    func isOverdue(at now: Date) -> Bool {
        guard let due else { return false }
        return hasTime ? due < now : due < Calendar.current.startOfDay(for: now)
    }
}

/// Reads events of every calendar macOS knows about (all accounts in Internet Accounts) through EventKit,
/// the Outlook calendars CalTray signs in to itself, and incomplete reminders.
final class CalendarStore: ObservableObject {
    enum Access { case unknown, granted, denied }
    enum Mode: String { case day, list, reminders }

    private let eventStore = EKEventStore()
    let outlook = OutlookCalendar()
    let outlookWeb = OutlookWeb()
    @Published private(set) var access: Access = .unknown
    @Published private(set) var remindersAccess: Access = .unknown
    @Published private(set) var reminders: [ReminderItem] = []
    /// Reminders just checked off, shown ticked until the next reload removes them.
    @Published private(set) var completedReminderIDs: Set<String> = []
    @Published var showingOutlookSettings = false
    private var reminderReloadWork: DispatchWorkItem?
    @Published private(set) var days: [AgendaDay] = []
    @Published private(set) var accounts: [AccountCalendars] = []
    @Published var hiddenCalendarIDs: Set<String> {
        didSet {
            UserDefaults.standard.set(Array(hiddenCalendarIDs), forKey: "hiddenCalendarIDs")
            reload()
        }
    }
    @Published var daysAhead: Int {
        didSet {
            UserDefaults.standard.set(daysAhead, forKey: "daysAhead")
            reload()
        }
    }
    @Published var showNextInMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(showNextInMenuBar, forKey: "showNextInMenuBar")
            onReload?()
        }
    }
    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    /// Day shown in the timeline and highlighted in the month grid (start of day).
    @Published var selectedDay = Calendar.current.startOfDay(for: Date()) {
        didSet {
            let month = Self.monthStart(of: selectedDay)
            if month != displayedMonth { displayedMonth = month }
            loadSelectedDay()
        }
    }
    /// First day of the month shown in the month grid.
    @Published var displayedMonth = CalendarStore.monthStart(of: Date()) {
        didSet { loadMonth() }
    }
    @Published private(set) var selectedEvents: [AgendaEvent] = []
    /// Days of the month grid, from the week containing the 1st to the week containing the last day.
    @Published private(set) var monthGrid: [Date] = []
    /// Colours of the distinct calendars with events on each day of the month grid.
    @Published private(set) var monthDots: [Date: [Color]] = [:]
    /// Timed events of today and later, in start order, for the menu bar title.
    private(set) var timedEvents: [AgendaEvent] = []
    var onReload: (() -> Void)?
    /// True from Sync Now until the macOS calendars report a change, or for at most `calendarSyncTimeout`:
    /// refreshSourcesIfNecessary() has no completion, and posts no change when nothing changed.
    @Published private(set) var isSyncingCalendars = false
    /// When the macOS calendars were first loaded, last reported a change, or a Sync Now of them ended.
    @Published private(set) var calendarsLastSync: Date?
    private var calendarSyncStart = Date.distantPast
    private var calendarSyncEnd: DispatchWorkItem?
    private static let calendarSyncTimeout: TimeInterval = 3
    /// Shortest spin, so a fast change notification does not just flash the spinner.
    private static let calendarSyncMinimum: TimeInterval = 0.6

    init() {
        let defaults = UserDefaults.standard
        hiddenCalendarIDs = Set(defaults.stringArray(forKey: "hiddenCalendarIDs") ?? [])
        daysAhead = defaults.object(forKey: "daysAhead") as? Int ?? 7
        showNextInMenuBar = defaults.object(forKey: "showNextInMenuBar") as? Bool ?? true
        mode = Mode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .day
        outlook.onChange = { [weak self] in self?.reload() }
        outlookWeb.onChange = { [weak self] in self?.reload() }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: eventStore, queue: .main) { [weak self] _ in
            guard let self else { return }
            calendarsLastSync = Date()
            if isSyncingCalendars {
                endCalendarSync(after: Self.calendarSyncMinimum - Date().timeIntervalSince(calendarSyncStart))
            }
            reload()
        }
        NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            self?.goToToday()
            self?.reload()
        }
    }

    /// Asks for calendar access, then for reminders access.
    func requestAccess() {
        request(.event) { [weak self] granted in
            guard let self else { return }
            access = granted ? .granted : .denied
            // First load counts as a sync, so the tooltip shows the macOS calendars before any Sync Now.
            if granted, calendarsLastSync == nil { calendarsLastSync = Date() }
            request(.reminder) { [weak self] granted in
                guard let self else { return }
                remindersAccess = granted ? .granted : .denied
                reload()
            }
        }
    }

    private func request(_ type: EKEntityType, completion: @escaping (Bool) -> Void) {
        let status = EKEventStore.authorizationStatus(for: type)
        if isGranted(status) { return completion(true) }
        guard status == .notDetermined else { return completion(false) }
        let handler: (Bool, Error?) -> Void = { [weak self] granted, _ in
            DispatchQueue.main.async {
                if granted { self?.eventStore.reset() }
                completion(granted)
            }
        }
        if #available(macOS 14, *) {
            if type == .event {
                eventStore.requestFullAccessToEvents(completion: handler)
            } else {
                eventStore.requestFullAccessToReminders(completion: handler)
            }
        } else {
            eventStore.requestAccess(to: type, completion: handler)
        }
    }

    private func isGranted(_ status: EKAuthorizationStatus) -> Bool {
        if #available(macOS 14, *) { return status == .fullAccess }
        return status == .authorized
    }

    func toggle(_ calendar: CalendarEntry) {
        if hiddenCalendarIDs.contains(calendar.id) {
            hiddenCalendarIDs.remove(calendar.id)
        } else {
            hiddenCalendarIDs.insert(calendar.id)
        }
    }

    func setAccount(_ account: AccountCalendars, visible: Bool) {
        let ids = account.calendars.map(\.id)
        if visible { hiddenCalendarIDs.subtract(ids) } else { hiddenCalendarIDs.formUnion(ids) }
    }

    /// Whether there is anything to show: macOS calendars or a signed-in Outlook account.
    var hasCalendars: Bool { access == .granted || outlook.isSignedIn || outlookWeb.isConnected }

    /// Refetches every source now: macOS calendar accounts, Outlook (Graph) and Outlook on the web.
    func syncNow() {
        if access == .granted || remindersAccess == .granted {
            isSyncingCalendars = true
            calendarSyncStart = Date()
            endCalendarSync(after: Self.calendarSyncTimeout)
            eventStore.refreshSourcesIfNecessary()
        }
        outlook.refresh()
        outlookWeb.refresh()
        reload()
    }

    private func endCalendarSync(after seconds: TimeInterval) {
        calendarSyncEnd?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.isSyncingCalendars = false
            self?.calendarsLastSync = Date()
        }
        calendarSyncEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, seconds), execute: work)
    }

    func reload() {
        var calendars: [EKCalendar] = []
        if access == .granted { calendars += eventStore.calendars(for: .event) }
        if remindersAccess == .granted { calendars += eventStore.calendars(for: .reminder) }
        var accounts = Dictionary(grouping: calendars) { $0.source?.sourceIdentifier ?? "" }
            .map { id, calendars in
                AccountCalendars(
                    id: id, title: calendars.first?.source?.title ?? "Other",
                    calendars: calendars
                        .map { CalendarEntry(id: $0.calendarIdentifier, title: $0.title, isReminders: $0.allowedEntityTypes.contains(.reminder)) }
                        .sorted { ($0.isReminders ? 1 : 0, $0.title.lowercased()) < ($1.isReminders ? 1 : 0, $1.title.lowercased()) })
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        if outlook.isSignedIn, !outlook.calendars.isEmpty {
            accounts.append(AccountCalendars(
                id: "outlook", title: "Outlook" + (outlook.username.map { " (\($0))" } ?? ""),
                calendars: outlook.calendars.map { CalendarEntry(id: $0.id, title: $0.name, isReminders: false) }))
        }
        if outlookWeb.isConnected {
            accounts.append(AccountCalendars(
                id: "owa", title: "Outlook on the web",
                calendars: [CalendarEntry(id: OutlookWeb.calendarID, title: "Outlook", isReminders: false)]))
        }
        self.accounts = accounts

        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: daysAhead, to: today)!
        let events = fetch(from: today, to: end)
        outlook.ensure(from: min(today, monthGrid.first ?? today), to: max(end, monthGridEnd))
        outlookWeb.ensure(from: min(today, monthGrid.first ?? today), to: max(end, monthGridEnd))
        loadReminders()
        timedEvents = events.filter { !$0.isAllDay }.sorted { $0.start < $1.start }
        listEvents = events
        rebuildDays()
        loadSelectedDay()
        loadMonth()
        onReload?()
    }

    /// Events of the list's date range, kept so the list can be rebuilt when reminders arrive.
    private var listEvents: [AgendaEvent] = []

    /// List days: today, and every later day with events or reminders.
    private func rebuildDays() {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: daysAhead, to: today)!
        var days: [AgendaDay] = []
        var day = today
        while day < end {
            let next = calendar.date(byAdding: .day, value: 1, to: day)!
            let dayEvents = listEvents.filter { Self.overlaps($0, day: day, next: next) }
            if day == today || !dayEvents.isEmpty || !reminders(on: day).isEmpty {
                days.append(AgendaDay(id: day, events: dayEvents))
            }
            day = next
        }
        self.days = days
    }

    func goToToday() {
        selectedDay = Calendar.current.startOfDay(for: Date())
        displayedMonth = Self.monthStart(of: selectedDay)
    }

    func moveDay(by days: Int) {
        selectedDay = Calendar.current.date(byAdding: .day, value: days, to: selectedDay)!
    }

    func moveMonth(by months: Int) {
        displayedMonth = Calendar.current.date(byAdding: .month, value: months, to: displayedMonth)!
    }

    static func monthStart(of date: Date) -> Date {
        Calendar.current.date(from: Calendar.current.dateComponents([.year, .month], from: date))!
    }

    /// Events of the visible calendars overlapping [start, end), all-day ones first, then by start.
    private func fetch(from start: Date, to end: Date) -> [AgendaEvent] {
        var events = outlook.events(from: start, to: end, hidden: hiddenCalendarIDs)
            + outlookWeb.events(from: start, to: end, hidden: hiddenCalendarIDs)
        if access == .granted {
            let visible = eventStore.calendars(for: .event).filter { !hiddenCalendarIDs.contains($0.calendarIdentifier) }
            if !visible.isEmpty {
                let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: visible)
                events += eventStore.events(matching: predicate).filter { !isDeclined($0) }.map(agendaEvent)
            }
        }
        return events
            .sorted { ($0.isAllDay ? 0 : 1, $0.start, $0.title) < ($1.isAllDay ? 0 : 1, $1.start, $1.title) }
    }

    private static func overlaps(_ event: AgendaEvent, day: Date, next: Date) -> Bool {
        event.start < next && (event.end > day || event.start >= day)
    }

    private func loadSelectedDay() {
        let next = Calendar.current.date(byAdding: .day, value: 1, to: selectedDay)!
        selectedEvents = fetch(from: selectedDay, to: next)
    }

    private func loadMonth() {
        let calendar = Calendar.current
        let first = displayedMonth
        let offset = (calendar.component(.weekday, from: first) - calendar.firstWeekday + 7) % 7
        let length = calendar.range(of: .day, in: .month, for: first)!.count
        let rows = (offset + length + 6) / 7
        let start = calendar.date(byAdding: .day, value: -offset, to: first)!
        let grid = (0..<rows * 7).map { calendar.date(byAdding: .day, value: $0, to: start)! }
        let end = calendar.date(byAdding: .day, value: 1, to: grid.last!)!
        let events = fetch(from: start, to: end)
        var dots: [Date: [Color]] = [:]
        for (index, day) in grid.enumerated() {
            let next = index + 1 < grid.count ? grid[index + 1] : end
            var seen = Set<String>()
            var colors: [Color] = []
            for event in events where Self.overlaps(event, day: day, next: next) && seen.insert(event.calendarID).inserted {
                colors.append(event.color)
            }
            if !colors.isEmpty { dots[day] = colors }
        }
        monthGrid = grid
        monthDots = dots
        outlook.ensure(from: start, to: end)
        outlookWeb.ensure(from: start, to: end)
    }

    private var monthGridEnd: Date {
        monthGrid.last.flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) } ?? Date()
    }

    // MARK: - Reminders

    private func loadReminders() {
        guard remindersAccess == .granted else {
            reminders = []
            return
        }
        let lists = eventStore.calendars(for: .reminder).filter { !hiddenCalendarIDs.contains($0.calendarIdentifier) }
        guard !lists.isEmpty else {
            reminders = []
            return
        }
        let predicate = eventStore.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
        eventStore.fetchReminders(matching: predicate) { [weak self] found in
            let items = (found ?? []).map { reminder -> ReminderItem in
                let components = reminder.dueDateComponents
                let due = components.flatMap { Calendar.current.date(from: $0) }
                return ReminderItem(
                    id: ReminderItem.occurrenceID(reminder.calendarItemIdentifier, due: due),
                    reminderID: reminder.calendarItemIdentifier,
                    title: reminder.title?.isEmpty == false ? reminder.title : "(No title)",
                    due: due,
                    hasTime: components?.hour != nil,
                    color: Color(nsColor: reminder.calendar?.color ?? .systemOrange),
                    listTitle: reminder.calendar?.title ?? "",
                    priority: reminder.priority,
                    recurrence: reminder.recurrenceRules?.first.flatMap(Recurrence.init)
                )
            }
            .sorted { ($0.due ?? .distantFuture, $0.priority == 0 ? 10 : $0.priority, $0.title) < ($1.due ?? .distantFuture, $1.priority == 0 ? 10 : $1.priority, $1.title) }
            DispatchQueue.main.async {
                self?.reminders = items
                self?.completedReminderIDs = []
                self?.rebuildDays()
            }
        }
    }

    /// Checks a reminder off, or back on if it was just checked off. The list refreshes shortly after,
    /// so an accidental tick can still be undone.
    func toggleReminder(_ item: ReminderItem) {
        guard item.canToggle(at: Date()),
              let reminder = eventStore.calendarItem(withIdentifier: item.reminderID) as? EKReminder else { return }
        let completing = !completedReminderIDs.contains(item.id)
        reminder.isCompleted = completing
        do {
            try eventStore.save(reminder, commit: true)
        } catch {
            NSSound.beep()
            return
        }
        if completing { completedReminderIDs.insert(item.id) } else { completedReminderIDs.remove(item.id) }
        reminderReloadWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.loadReminders() }
        reminderReloadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    /// Reminders due on the day: on today also the overdue ones, on later days also the projected
    /// occurrences of repeating reminders.
    func reminders(on day: Date) -> [ReminderItem] {
        let calendar = Calendar.current
        let next = calendar.date(byAdding: .day, value: 1, to: day)!
        let today = calendar.startOfDay(for: Date())
        var items = reminders.filter { item in
            guard let due = item.due else { return false }
            return (due >= day && due < next) || (day == today && due < day)
        }
        if day > today {
            items += reminders.compactMap { item in
                guard let recurrence = item.recurrence, let due = item.due, day > calendar.startOfDay(for: due),
                      recurrence.matches(day, anchor: due) else { return nil }
                return item.projected(on: day)
            }
        }
        return items.sorted { ($0.hasTime ? 1 : 0, $0.due ?? .distantPast, $0.title) < ($1.hasTime ? 1 : 0, $1.due ?? .distantPast, $1.title) }
    }

    /// Reminders grouped for the Reminders view: Overdue, one section per day, then those without a date.
    var reminderSections: [(title: String, items: [ReminderItem])] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var sections: [(title: String, items: [ReminderItem])] = []
        let overdue = reminders.filter { ($0.due ?? .distantFuture) < today }
        if !overdue.isEmpty { sections.append(("Overdue", overdue)) }
        let dated = Dictionary(grouping: reminders.filter { ($0.due ?? .distantPast) >= today }) { calendar.startOfDay(for: $0.due!) }
        for day in dated.keys.sorted() {
            let title = calendar.isDateInToday(day) ? "Today"
                : calendar.isDateInTomorrow(day) ? "Tomorrow"
                : day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
            sections.append((title, dated[day]!))
        }
        let undated = reminders.filter { $0.due == nil }
        if !undated.isEmpty { sections.append(("No Date", undated)) }
        return sections
    }

    func openInReminders(_ item: ReminderItem) {
        if let url = URL(string: "x-apple-reminderkit://REMCDReminder/\(item.reminderID)"), NSWorkspace.shared.open(url) { return }
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    private func isDeclined(_ event: EKEvent) -> Bool {
        event.attendees?.first(where: \.isCurrentUser)?.participantStatus == .declined
    }

    private func agendaEvent(_ event: EKEvent) -> AgendaEvent {
        let identifier = event.eventIdentifier ?? UUID().uuidString
        return AgendaEvent(
            id: "\(identifier)@\(event.startDate.timeIntervalSince1970)",
            eventIdentifier: identifier,
            title: event.title?.isEmpty == false ? event.title : "(No title)",
            start: event.startDate,
            end: event.endDate,
            isAllDay: event.isAllDay,
            calendarID: event.calendar?.calendarIdentifier ?? "",
            color: Color(nsColor: event.calendar?.color ?? .systemGray),
            calendarTitle: event.calendar?.title ?? "",
            accountTitle: event.calendar?.source?.title ?? "",
            location: event.location?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            meetingURL: MeetingLink.find(in: event)
        )
    }

    /// Short text for the menu bar: the event about to start, the one in progress, or the next one today.
    func menuBarTitle(now: Date = Date()) -> String? {
        guard showNextInMenuBar else { return nil }
        let endOfDay = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))!
        let upcoming = timedEvents.first { $0.start > now && $0.start < endOfDay }
        let ongoing = timedEvents.last { $0.isOngoing(at: now) }
        if let upcoming, upcoming.start.timeIntervalSince(now) <= 10 * 60 || ongoing == nil {
            return "\(Self.short(upcoming.title)) · in \(Self.duration(upcoming.start.timeIntervalSince(now)))"
        }
        if let ongoing {
            return "\(Self.short(ongoing.title)) · \(Self.duration(ongoing.end.timeIntervalSince(now))) left"
        }
        return nil
    }

    private static func short(_ title: String) -> String {
        title.count > 22 ? title.prefix(21).trimmingCharacters(in: .whitespaces) + "…" : title
    }

    static func duration(_ interval: TimeInterval) -> String {
        let minutes = max(Int((interval / 60).rounded(.up)), 1)
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    func openInCalendar(_ event: AgendaEvent) {
        if let link = event.webLink {
            NSWorkspace.shared.open(link)
            return
        }
        if let url = URL(string: "ical://ekevent/\(event.eventIdentifier)?method=show&options=more"),
           NSWorkspace.shared.open(url) { return }
        openCalendarApp()
    }

    func openCalendarApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
