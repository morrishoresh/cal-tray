import AppKit
import SwiftUI
import WebKit

/// Outlook calendar read from Outlook on the web in CalTray's own web view, signed in by the user
/// (password and MFA) in a CalTray window. In the background the web view opens the month views CalTray
/// needs; a script injected into the page captures the calendar responses Outlook on the web loads for them.
/// Unofficial: depends on Outlook on the web's internal response format.
final class OutlookWeb: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler, NSWindowDelegate {
    enum State { case disconnected, signingIn, connected, needsSignIn }

    static let calendarID = "owa:calendar"
    static let color = Color(.sRGB, red: 0.0, green: 0.47, blue: 0.83)
    private static let enabledKey = "outlookWebEnabled"
    private static let home = URL(string: "https://outlook.office.com/calendar/")!

    @Published private(set) var state: State
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSync: Date?
    @Published private(set) var status: String?
    /// Called on the main queue when events change or the connection state changes.
    var onChange: (() -> Void)?

    private var webView: WKWebView!
    private let hiddenWindow: NSWindow
    private var signInWindow: NSWindow?
    private var events: [String: AgendaEvent] = [:]
    private var loadedMonths: Set<Date> = []
    private var queue: [Date] = []
    /// Month being loaded, with the calendar responses captured for it so far.
    private var current: (month: Date, captures: Int, collected: [AgendaEvent])?
    private var settleWork: DispatchWorkItem?
    private var timeoutWork: DispatchWorkItem?
    private var loginCheckWork: DispatchWorkItem?
    private var timer: Timer?
    private let captureDirectory: URL
    private var captureCount = 0

    override init() {
        state = UserDefaults.standard.bool(forKey: Self.enabledKey) ? .connected : .disconnected
        hiddenWindow = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 1280, height: 900),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        hiddenWindow.isReleasedWhenClosed = false
        hiddenWindow.ignoresMouseEvents = true
        hiddenWindow.collectionBehavior = [.transient, .ignoresCycle]
        captureDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CalTray/owa-captures", isDirectory: true)
        super.init()

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let script = WKUserScript(source: Self.captureScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        configuration.userContentController.addUserScript(script)
        configuration.userContentController.add(self, name: "owa")
        webView = WKWebView(frame: hiddenWindow.contentLayoutRect, configuration: configuration)
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        webView.navigationDelegate = self
        hiddenWindow.contentView = webView
        hiddenWindow.orderFrontRegardless()

        timer = Timer.scheduledTimer(withTimeInterval: 15 * 60, repeats: true) { [weak self] _ in self?.refresh() }
    }

    var isConnected: Bool { state == .connected || state == .needsSignIn }

    /// Cached events overlapping [start, end), unless the Outlook calendar is hidden.
    func events(from start: Date, to end: Date, hidden: Set<String>) -> [AgendaEvent] {
        guard isConnected, !hidden.contains(Self.calendarID) else { return [] }
        return events.values.filter { $0.start < end && ($0.end > start || $0.start >= start) }
    }

    /// Queues the months of [start, end) that have not been loaded yet.
    func ensure(from start: Date, to end: Date) {
        guard state == .connected else { return }
        let calendar = Calendar.current
        var month = CalendarStore.monthStart(of: start)
        while month < end {
            if !loadedMonths.contains(month), !queue.contains(month), current?.month != month { queue.append(month) }
            month = calendar.date(byAdding: .month, value: 1, to: month)!
        }
        startNext()
    }

    /// Reloads every month on the next ensure().
    func refresh() {
        guard state == .connected else { return }
        loadedMonths = []
        onChange?()
    }

    // MARK: - Sign-in

    func signIn() {
        cancelLoads()
        state = .signingIn
        status = nil
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Sign in to Outlook – CalTray"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = webView
        window.center()
        signInWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: Self.home))
    }

    private func completeSignIn() {
        UserDefaults.standard.set(true, forKey: Self.enabledKey)
        state = .connected
        status = nil
        closeSignInWindow()
        loadedMonths = []
        onChange?()
    }

    private func closeSignInWindow() {
        guard let window = signInWindow else { return }
        signInWindow = nil
        window.delegate = nil
        window.orderOut(nil)
        hiddenWindow.contentView = webView
    }

    func windowWillClose(_ notification: Notification) {
        guard state == .signingIn else { return }
        signInWindow = nil
        hiddenWindow.contentView = webView
        state = UserDefaults.standard.bool(forKey: Self.enabledKey) ? .needsSignIn : .disconnected
    }

    /// Signs out by clearing CalTray's web data; nothing outside CalTray is touched.
    func disconnect() {
        cancelLoads()
        closeSignInWindow()
        UserDefaults.standard.set(false, forKey: Self.enabledKey)
        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        webView.load(URLRequest(url: URL(string: "about:blank")!))
        events = [:]
        loadedMonths = []
        lastSync = nil
        status = nil
        state = .disconnected
        onChange?()
    }

    // MARK: - Month loads

    private func startNext() {
        guard current == nil, state == .connected, !queue.isEmpty else { return }
        let month = queue.removeFirst()
        current = (month, 0, [])
        isSyncing = true
        let parts = Calendar.current.dateComponents([.year, .month], from: month)
        let url = URL(string: "https://outlook.office.com/calendar/view/month/\(parts.year!)/\(parts.month!)/1")!
        webView.load(URLRequest(url: url))
        schedule(&timeoutWork, after: 40) { [weak self] in self?.finishCurrent() }
    }

    private func finishCurrent() {
        settleWork?.cancel()
        timeoutWork?.cancel()
        guard let load = current else { return }
        current = nil
        loadedMonths.insert(load.month)
        if load.captures > 0 {
            let monthEnd = Calendar.current.date(byAdding: .month, value: 1, to: load.month)!
            events = events.filter { !($0.value.start < monthEnd && $0.value.end > load.month) }
            for event in load.collected { events[event.id] = event }
            lastSync = Date()
            status = nil
        } else {
            status = "No calendar data was captured from Outlook on the web."
        }
        isSyncing = !queue.isEmpty
        onChange?()
        startNext()
    }

    private func cancelLoads() {
        settleWork?.cancel()
        timeoutWork?.cancel()
        loginCheckWork?.cancel()
        current = nil
        queue = []
        isSyncing = false
    }

    private func schedule(_ work: inout DispatchWorkItem?, after seconds: TimeInterval, _ block: @escaping () -> Void) {
        work?.cancel()
        let item = DispatchWorkItem(block: block)
        work = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    // MARK: - Navigation

    private static func isOutlook(_ url: URL?) -> Bool {
        guard let host = url?.host?.lowercased() else { return false }
        return ["outlook.office.com", "outlook.office365.com", "outlook.cloud.microsoft"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let url = webView.url
        if Self.isOutlook(url), url?.path.contains("/calendar") == true || url?.path.contains("/mail") == true {
            loginCheckWork?.cancel()
            if state == .signingIn {
                // Wait for any redirect back to the sign-in page before treating this as signed in.
                schedule(&loginCheckWork, after: 3) { [weak self] in
                    guard let self, state == .signingIn, Self.isOutlook(self.webView.url) else { return }
                    completeSignIn()
                }
            } else if current != nil {
                schedule(&settleWork, after: 12) { [weak self] in self?.finishCurrent() }
            }
            return
        }
        guard state == .connected, url?.absoluteString != "about:blank" else { return }
        // Not on Outlook: single sign-on may still redirect back; if not, the session has expired.
        schedule(&loginCheckWork, after: 10) { [weak self] in
            guard let self, state == .connected, !Self.isOutlook(self.webView.url) else { return }
            markExpired()
        }
    }

    private func markExpired() {
        guard state == .connected else { return }
        cancelLoads()
        state = .needsSignIn
        status = "Your Outlook on the web sign-in has expired."
        onChange?()
    }

    /// Checks the session if the last successful sync is older than `age`, by reloading the months.
    func checkIfStale(olderThan age: TimeInterval = 5 * 60) {
        guard state == .connected, current == nil, queue.isEmpty else { return }
        if lastSync.map({ Date().timeIntervalSince($0) > age }) ?? true { refresh() }
    }

    // MARK: - Captured responses

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if body["sessionExpired"] as? Bool == true {
            markExpired()
            return
        }
        guard let url = body["url"] as? String, let text = body["body"] as? String else { return }
        saveCapture(url: url, text: text)
        let parsed = OWAParser.events(in: text)
        if var load = current {
            if parsed.isCalendarResponse || url.range(of: "GetCalendarView", options: .caseInsensitive) != nil {
                load.captures += 1
                load.collected += parsed.events
                current = load
                schedule(&settleWork, after: 3) { [weak self] in self?.finishCurrent() }
            }
        } else if !parsed.events.isEmpty {
            for event in parsed.events { events[event.id] = event }
            onChange?()
        }
    }

    /// Keeps the last 30 captured responses, to adapt the parser when Outlook on the web changes.
    private func saveCapture(url: String, text: String) {
        try? FileManager.default.createDirectory(at: captureDirectory, withIntermediateDirectories: true)
        let file = captureDirectory.appendingPathComponent(String(format: "%02d.txt", captureCount % 30))
        captureCount += 1
        try? "\(Date())\n\(url)\n\(text)".write(to: file, atomically: true, encoding: .utf8)
    }

    /// Wraps fetch and XMLHttpRequest to pass calendar-looking responses to the app.
    private static let captureScript = """
    (function () {
      if (window.__calTrayHooked) return;
      window.__calTrayHooked = true;
      const urlPattern = /calendar|service\\.svc|startupdata|events/i;
      const bodyPattern = /CalendarItem|GetCalendarView|"Subject"\\s*:|"subject"\\s*:/;
      const post = (url, text) => {
        try {
          if (text && text.length < 8000000 && bodyPattern.test(text)) {
            window.webkit.messageHandlers.owa.postMessage({ url: String(url), body: text });
          }
        } catch (e) {}
      };
      // Outlook on the web answers 440 (Login Timeout) once the session has expired.
      const checkStatus = status => {
        if (status === 440) {
          try { window.webkit.messageHandlers.owa.postMessage({ sessionExpired: true }); } catch (e) {}
        }
      };
      const originalFetch = window.fetch;
      if (originalFetch) {
        window.fetch = function (input, init) {
          const url = typeof input === 'string' ? input : (input && input.url) || '';
          return originalFetch.apply(this, arguments).then(response => {
            try {
              checkStatus(response.status);
              if (urlPattern.test(url)) response.clone().text().then(text => post(url, text)).catch(() => {});
            } catch (e) {}
            return response;
          });
        };
      }
      const open = XMLHttpRequest.prototype.open;
      const send = XMLHttpRequest.prototype.send;
      XMLHttpRequest.prototype.open = function (method, url) {
        this.__calTrayURL = url;
        return open.apply(this, arguments);
      };
      XMLHttpRequest.prototype.send = function () {
        this.addEventListener('load', function () {
          try {
            checkStatus(this.status);
            const url = String(this.__calTrayURL || '');
            if (!urlPattern.test(url)) return;
            if (this.responseType === '' || this.responseType === 'text') post(url, this.responseText);
            else if (this.responseType === 'json') post(url, JSON.stringify(this.response));
          } catch (e) {}
        });
        return send.apply(this, arguments);
      };
    })();
    """
}

/// Finds calendar items in an Outlook on the web response, whatever wraps them: objects typed
/// "CalendarItem…" (Exchange JSON), or objects with a subject, start and end (REST-style).
enum OWAParser {
    static func events(in text: String) -> (events: [AgendaEvent], isCalendarResponse: Bool) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return ([], false)
        }
        var found: [AgendaEvent] = []
        var sawCalendarItem = false
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                if let type = dict["__type"] as? String, type.hasPrefix("CalendarItem") { sawCalendarItem = true }
                if let event = event(from: dict) {
                    found.append(event)
                } else if !isCancelledOrDeclined(dict) {
                    dict.values.forEach(walk)
                }
            } else if let array = value as? [Any] {
                array.forEach(walk)
            }
        }
        walk(json)
        return (found, sawCalendarItem || !found.isEmpty || text.contains("GetCalendarView"))
    }

    private static func value(_ dict: [String: Any], _ key: String) -> Any? {
        dict[key] ?? dict.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }

    private static func string(_ dict: [String: Any], _ keys: String...) -> String? {
        for key in keys {
            if let text = value(dict, key) as? String, !text.isEmpty { return text }
        }
        return nil
    }

    private static func isCancelledOrDeclined(_ dict: [String: Any]) -> Bool {
        if value(dict, "IsCancelled") as? Bool == true { return true }
        if let response = value(dict, "ResponseType") as? String, response.caseInsensitiveCompare("Decline") == .orderedSame { return true }
        if let status = value(dict, "ResponseStatus") as? [String: Any],
           (value(status, "Response") as? String)?.lowercased() == "declined" { return true }
        return false
    }

    private static func event(from dict: [String: Any]) -> AgendaEvent? {
        if let type = dict["__type"] as? String, !type.hasPrefix("CalendarItem") { return nil }
        guard value(dict, "Subject") != nil || dict["__type"] != nil,
              let startValue = value(dict, "Start"), let endValue = value(dict, "End") else { return nil }
        if isCancelledOrDeclined(dict) { return nil }
        let allDay = (value(dict, "IsAllDayEvent") as? Bool) ?? (value(dict, "IsAllDay") as? Bool) ?? false
        guard let start = date(startValue, allDay: allDay), let end = date(endValue, allDay: allDay) else { return nil }

        let itemID = (value(dict, "ItemId") as? [String: Any]).flatMap { value($0, "Id") as? String }
            ?? string(dict, "Id", "InstanceKey") ?? (string(dict, "Subject") ?? "") + "\(start)"
        let location: String? = {
            if let place = value(dict, "Location") as? [String: Any] { return string(place, "DisplayName") }
            return value(dict, "Location") as? String
        }()?.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = string(dict, "Preview", "BodyPreview")
        var join = string(dict, "OnlineMeetingJoinUrl", "JoinOnlineMeetingUrl", "OnlineMeetingUrl", "SkypeTeamsMeetingUrl")
            .flatMap(URL.init(string:))
        if join == nil, let meeting = value(dict, "OnlineMeeting") as? [String: Any] {
            join = string(meeting, "JoinUrl").flatMap(URL.init(string:))
        }
        if join == nil { join = MeetingLink.find(in: [location, preview].compactMap { $0 }) }
        let day = Calendar.current.dateComponents([.year, .month, .day], from: start)

        return AgendaEvent(
            id: "owa:\(itemID)@\(start.timeIntervalSince1970)",
            eventIdentifier: itemID,
            title: string(dict, "Subject") ?? "(No title)",
            start: start,
            end: end,
            isAllDay: allDay,
            calendarID: OutlookWeb.calendarID,
            color: OutlookWeb.color,
            calendarTitle: "Outlook",
            accountTitle: "",
            location: location?.isEmpty == false ? location : nil,
            meetingURL: join,
            webLink: URL(string: "https://outlook.office.com/calendar/view/day/\(day.year!)/\(day.month!)/\(day.day!)")
        )
    }

    /// Exchange JSON times are ISO 8601 strings with an offset; REST-style ones are {DateTime, TimeZone}.
    /// All-day events are dates in local time.
    private static func date(_ value: Any, allDay: Bool) -> Date? {
        var text: String?
        var zone: TimeZone?
        if let string = value as? String {
            text = string
        } else if let dict = value as? [String: Any] {
            text = Self.string(dict, "DateTime")
            if let name = Self.string(dict, "TimeZone") {
                zone = name.uppercased() == "UTC" ? TimeZone(identifier: "UTC") : TimeZone(identifier: name)
            }
        }
        guard let text, text.count >= 10 else { return nil }
        let plain = DateFormatter()
        plain.locale = Locale(identifier: "en_US_POSIX")
        if allDay {
            plain.dateFormat = "yyyy-MM-dd"
            plain.timeZone = .current
            return plain.date(from: String(text.prefix(10)))
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        plain.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        plain.timeZone = zone ?? .current
        return plain.date(from: String(text.prefix(19)))
    }
}
