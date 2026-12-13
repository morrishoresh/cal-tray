import SwiftUI

/// Outlook calendars read from Microsoft Graph and cached for the date range the app currently shows.
final class OutlookCalendar: ObservableObject {
    struct Calendar: Identifiable {
        let id: String
        let name: String
        let color: Color
    }

    let auth = OutlookAuth()
    @Published private(set) var isSignedIn: Bool
    @Published private(set) var isSigningIn = false
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var calendars: [Calendar] = []
    @Published var clientID: String { didSet { auth.clientID = clientID } }
    @Published var tenant: String { didSet { auth.tenant = tenant } }
    var username: String? { auth.username }
    /// Called on the main queue when events or calendars change.
    var onChange: (() -> Void)?

    private var events: [AgendaEvent] = []
    private var range: (start: Date, end: Date)?
    private var pendingRange: (start: Date, end: Date)?
    private var timer: Timer?
    /// After a failed fetch, ensure() waits until then, so a failing request is not retried on every reload.
    private var retryAfter = Date.distantPast

    init() {
        isSignedIn = auth.isSignedIn
        clientID = auth.clientID
        tenant = auth.tenant == "organizations" ? "" : auth.tenant
        timer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    static func calendarID(_ graphID: String) -> String { "outlook:" + graphID }

    func signIn() {
        lastError = nil
        isSigningIn = true
        auth.signIn { [weak self] result in
            guard let self else { return }
            isSigningIn = false
            switch result {
            case .success:
                isSignedIn = true
                retryAfter = .distantPast
                onChange?()
            case .failure(let error):
                lastError = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        auth.cancelSignIn()
        isSigningIn = false
    }

    func signOut() {
        auth.signOut()
        isSignedIn = false
        events = []
        calendars = []
        range = nil
        lastSync = nil
        lastError = nil
        onChange?()
    }

    /// Cached events of the given calendars overlapping [start, end).
    func events(from start: Date, to end: Date, hidden: Set<String>) -> [AgendaEvent] {
        events.filter { $0.start < end && ($0.end > start || $0.start >= start) && !hidden.contains($0.calendarID) }
    }

    /// Fetches the range unless the cache already covers it.
    func ensure(from start: Date, to end: Date) {
        guard isSignedIn, Date() >= retryAfter else { return }
        if let range, range.start <= start, range.end >= end { return }
        let merged = range.map { (min($0.start, start), max($0.end, end)) } ?? (start, end)
        fetch(merged)
    }

    func refresh() {
        guard isSignedIn, let range else {
            if isSignedIn { onChange?() }
            return
        }
        fetch(range)
    }

    private func fetch(_ wanted: (start: Date, end: Date)) {
        if isSyncing {
            pendingRange = wanted
            return
        }
        isSyncing = true
        Task {
            do {
                let token = try await auth.validAccessToken()
                let calendars = try await loadCalendars(token: token)
                var events: [AgendaEvent] = []
                for calendar in calendars {
                    events += try await loadEvents(of: calendar, from: wanted.start, to: wanted.end, token: token)
                }
                let loaded = events
                await MainActor.run {
                    self.calendars = calendars
                    self.events = loaded
                    self.range = wanted
                    self.lastSync = Date()
                    self.lastError = nil
                    self.finishFetch()
                }
            } catch {
                await MainActor.run {
                    self.lastError = error.localizedDescription
                    self.isSignedIn = self.auth.isSignedIn
                    self.retryAfter = Date().addingTimeInterval(60)
                    self.isSyncing = false
                    self.pendingRange = nil
                }
            }
        }
    }

    private func finishFetch() {
        isSyncing = false
        onChange?()
        if let pending = pendingRange {
            pendingRange = nil
            ensure(from: pending.start, to: pending.end)
        }
    }

    // MARK: - Graph

    private struct Page<Item: Decodable>: Decodable {
        let value: [Item]
        let nextLink: String?
        enum CodingKeys: String, CodingKey {
            case value
            case nextLink = "@odata.nextLink"
        }
    }

    private struct GraphErrorBody: Decodable {
        struct Inner: Decodable { let code: String?; let message: String? }
        let error: Inner
    }

    private struct GraphCalendar: Decodable {
        let id: String
        let name: String
        let hexColor: String?
        let color: String?
    }

    private struct GraphEvent: Decodable {
        struct Time: Decodable { let dateTime: String }
        struct Location: Decodable { let displayName: String? }
        struct OnlineMeeting: Decodable { let joinUrl: String? }
        struct Response: Decodable { let response: String? }
        let id: String
        let subject: String?
        let start: Time
        let end: Time
        let isAllDay: Bool?
        let isCancelled: Bool?
        let location: Location?
        let onlineMeeting: OnlineMeeting?
        let onlineMeetingUrl: String?
        let webLink: String?
        let responseStatus: Response?
        let bodyPreview: String?
    }

    private func get<Item: Decodable>(_ url: URL, token: String) async throws -> [Item] {
        var items: [Item] = []
        var next: URL? = url
        while let current = next {
            var request = URLRequest(url: current)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("outlook.timezone=\"UTC\"", forHTTPHeaderField: "Prefer")
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                let body = try? JSONDecoder().decode(GraphErrorBody.self, from: data)
                throw OutlookError.message(body?.error.message ?? "Microsoft Graph returned HTTP \(http.statusCode).")
            }
            let page = try JSONDecoder().decode(Page<Item>.self, from: data)
            items += page.value
            next = page.nextLink.flatMap(URL.init(string:))
        }
        return items
    }

    private func loadCalendars(token: String) async throws -> [Calendar] {
        let url = URL(string: "https://graph.microsoft.com/v1.0/me/calendars?$select=id,name,hexColor,color&$top=100")!
        let calendars: [GraphCalendar] = try await get(url, token: token)
        return calendars.map { Calendar(id: Self.calendarID($0.id), name: $0.name, color: Self.color(hex: $0.hexColor, name: $0.color)) }
    }

    private func loadEvents(of calendar: Calendar, from start: Date, to end: Date, token: String) async throws -> [AgendaEvent] {
        let graphID = String(calendar.id.dropFirst("outlook:".count))
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~=")
        let encodedID = graphID.addingPercentEncoding(withAllowedCharacters: allowed) ?? graphID
        var components = URLComponents()
        let iso = ISO8601DateFormatter()
        components.queryItems = [
            URLQueryItem(name: "startDateTime", value: iso.string(from: start)),
            URLQueryItem(name: "endDateTime", value: iso.string(from: end)),
            URLQueryItem(name: "$select", value: "id,subject,start,end,isAllDay,isCancelled,location,onlineMeeting,onlineMeetingUrl,webLink,responseStatus,bodyPreview"),
            URLQueryItem(name: "$top", value: "250"),
        ]
        let query = components.percentEncodedQuery!.replacingOccurrences(of: "+", with: "%2B")
        let url = URL(string: "https://graph.microsoft.com/v1.0/me/calendars/\(encodedID)/calendarView?\(query)")!
        let events: [GraphEvent] = try await get(url, token: token)
        return events.compactMap { event in
            guard event.isCancelled != true, event.responseStatus?.response != "declined",
                  let startDate = Self.date(event.start.dateTime, allDay: event.isAllDay == true),
                  let endDate = Self.date(event.end.dateTime, allDay: event.isAllDay == true)
            else { return nil }
            let location = event.location?.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let join = (event.onlineMeeting?.joinUrl ?? event.onlineMeetingUrl).flatMap(URL.init(string:))
                ?? MeetingLink.find(in: [location, event.bodyPreview].compactMap { $0 })
            return AgendaEvent(
                id: "\(event.id)@\(startDate.timeIntervalSince1970)",
                eventIdentifier: event.id,
                title: event.subject?.isEmpty == false ? event.subject! : "(No title)",
                start: startDate,
                end: endDate,
                isAllDay: event.isAllDay == true,
                calendarID: calendar.id,
                color: calendar.color,
                calendarTitle: calendar.name,
                accountTitle: username ?? "Outlook",
                location: location?.isEmpty == false ? location : nil,
                meetingURL: join,
                webLink: event.webLink.flatMap(URL.init(string:))
            )
        }
    }

    /// Graph times are UTC (Prefer header); all-day events are dates in local time.
    private static func date(_ text: String, allDay: Bool) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        if allDay {
            formatter.dateFormat = "yyyy-MM-dd"
            formatter.timeZone = .current
            return formatter.date(from: String(text.prefix(10)))
        }
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.date(from: String(text.prefix(19)))
    }

    private static func color(hex: String?, name: String?) -> Color {
        if let hex, hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) {
            return Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                         blue: Double(value & 0xFF) / 255)
        }
        switch name {
        case "lightGreen": return .green
        case "lightOrange": return .orange
        case "lightGray": return .gray
        case "lightYellow": return .yellow
        case "lightTeal": return .teal
        case "lightPink": return .pink
        case "lightBrown": return .brown
        case "lightRed": return .red
        default: return Color(.sRGB, red: 0.0, green: 0.47, blue: 0.83)
        }
    }
}
