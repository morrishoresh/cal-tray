import EventKit

/// Finds the video-call link of an event in its URL, location or notes.
enum MeetingLink {
    private static let hosts = [
        "zoom.us", "teams.microsoft.com", "teams.live.com", "meet.google.com", "webex.com",
        "gotomeeting.com", "gotomeet.me", "whereby.com", "chime.aws", "meet.jit.si", "around.co",
    ]
    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    static func find(in event: EKEvent) -> URL? {
        find(in: [event.url?.absoluteString, event.location, event.notes].compactMap { $0 })
    }

    static func find(in texts: [String]) -> URL? {
        for text in texts {
            let range = NSRange(text.startIndex..., in: text)
            for match in detector?.matches(in: text, range: range) ?? [] {
                if let url = match.url, isMeeting(url) { return url }
            }
        }
        return nil
    }

    private static func isMeeting(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return hosts.contains { host == $0 || host.hasSuffix("." + $0) }
    }
}
