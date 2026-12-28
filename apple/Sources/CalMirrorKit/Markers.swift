import Foundation

/// Per-mirror tagging of destination events, encoded in each copy's `url`.
///
/// Copy marker:      `x-calmirror:<mirrorId>~<base64url occurrenceKey>`
/// Heartbeat marker: `x-calmirror-status:<mirrorId>`
///
/// The `~` delimiter is RFC-3986 *unreserved* (never percent-encoded) and is
/// absent from the base64url alphabet, so it round-trips through URL storage.
public enum Markers {
    public static let scheme = "x-calmirror"
    public static let heartbeatScheme = "x-calmirror-status"

    public static func copyURL(mirrorId: String, key: String) -> URL? {
        URL(string: "\(scheme):\(mirrorId)~\(key)")
    }

    public static func heartbeatURL(mirrorId: String) -> URL? {
        URL(string: "\(heartbeatScheme):\(mirrorId)")
    }

    /// Owning mirror id + occurrence key for a destination event's URL, or nil
    /// if untagged. Honors each mirror's optional `legacyScheme`.
    public static func owner(of url: URL?, mirrors: [Mirror]) -> (id: String, key: String)? {
        guard let url, let scheme = url.scheme else { return nil }
        let s = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        guard let colon = s.firstIndex(of: ":") else { return nil }
        let opaque = String(s[s.index(after: colon)...])
        if scheme == Markers.scheme {
            // primary "~"; tolerate "|" from pre-fix builds
            guard let d = opaque.firstIndex(where: { $0 == "~" || $0 == "|" }) else { return nil }
            return (String(opaque[..<d]), String(opaque[opaque.index(after: d)...]))
        }
        if let m = mirrors.first(where: { $0.legacyScheme == scheme }) { return (m.id, opaque) }
        return nil
    }

    // MARK: Rule events

    /// Rule marker: `x-calmirror-rule:<ruleId>~<yyyy-mm-dd>~<flags>`, where the
    /// flags are `m` (hidden from mirrors) and `a` (hidden from AskWhen.me).
    ///
    /// The flags travel in the event so that any device reading the calendar
    /// can honor them without having the rule.
    public static let ruleScheme = "x-calmirror-rule"

    public struct RuleMarker: Equatable, Sendable {
        public let ruleId: String
        public let day: CalendarDay
        public let hiddenFromMirrors: Bool
        public let hiddenFromAskWhen: Bool

        public init(ruleId: String, day: CalendarDay, hiddenFromMirrors: Bool, hiddenFromAskWhen: Bool) {
            self.ruleId = ruleId; self.day = day
            self.hiddenFromMirrors = hiddenFromMirrors; self.hiddenFromAskWhen = hiddenFromAskWhen
        }

        public init(_ rule: Rule, on day: CalendarDay) {
            self.init(ruleId: rule.id, day: day,
                      hiddenFromMirrors: rule.hideFromMirrors, hiddenFromAskWhen: rule.hideFromAskWhen)
        }

        public var url: URL? {
            let flags = (hiddenFromMirrors ? "m" : "") + (hiddenFromAskWhen ? "a" : "")
            return URL(string: "\(Markers.ruleScheme):\(ruleId)~\(day)~\(flags)")
        }
    }

    public static func rule(of url: URL?) -> RuleMarker? {
        guard let url, url.scheme == ruleScheme else { return nil }
        let s = url.absoluteString.removingPercentEncoding ?? url.absoluteString
        let fields = s.dropFirst(ruleScheme.count + 1).split(separator: "~", omittingEmptySubsequences: false)
        guard fields.count == 3, !fields[0].isEmpty, let day = CalendarDay(String(fields[1])) else { return nil }
        return RuleMarker(ruleId: String(fields[0]), day: day,
                          hiddenFromMirrors: fields[2].contains("m"), hiddenFromAskWhen: fields[2].contains("a"))
    }

    /// Ends the key of a copy whose source is a rule event hidden from
    /// AskWhen.me. Without it the copy, on a calendar the page watches, would
    /// block the time its source does not. `~` is outside the key's alphabet.
    public static let hiddenFromAskWhenSuffix = "~a"

    /// Whether the Request Page should look past this event: a rule event that
    /// says so, or a mirror's copy of one.
    public static func hiddenFromAskWhen(_ url: URL?) -> Bool {
        if let rule = rule(of: url) { return rule.hiddenFromAskWhen }
        return owner(of: url, mirrors: [])?.key.hasSuffix(hiddenFromAskWhenSuffix) ?? false
    }

    /// True if a URL is any mirror/heartbeat/rule marker (used by `--purge`).
    public static func isMirrorTag(_ url: URL?) -> Bool {
        guard let sc = url?.scheme else { return false }
        return sc.hasPrefix("x-calmirror") || sc.hasPrefix("x-jhmirror")
    }
}
