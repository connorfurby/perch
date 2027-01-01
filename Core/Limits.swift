import Foundation

/// Reads each company's usage answer. None of these are published APIs, so every field is
/// optional and a surprise shows up as "no numbers", never as a wrong one.
enum Limits {
    static func number(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    static func date(_ v: Any?) -> Date? {
        if let n = number(v) { return Date(timeIntervalSince1970: n) }
        guard let s = v as? String else { return nil }
        // Fractions of a second come in any length, which ISO8601DateFormatter won't take.
        let plain = s.replacingOccurrences(of: "\\.\\d+", with: "", options: .regularExpression)
        return ISO8601DateFormatter().date(from: plain)
    }

    static func name(seconds: Double) -> String {
        switch seconds {
        case ..<(23 * 3600): return "Session"
        case ..<(2 * 86400): return "Day"
        case ..<(10 * 86400): return "Week"
        default: return "Month"
        }
    }

    static func claude(_ j: [String: Any]) -> [Limit] {
        var out: [Limit] = []
        for (key, name) in [("five_hour", "Session"), ("seven_day", "Week"), ("seven_day_opus", "Opus week"), ("seven_day_sonnet", "Sonnet week")] {
            if let w = j[key] as? [String: Any], let used = number(w["utilization"]) {
                out.append(Limit(name: name, used: used, resets: date(w["resets_at"])))
            }
        }
        for w in j["limits"] as? [[String: Any]] ?? [] {
            guard let used = number(w["percent"]), let scope = w["scope"] as? [String: Any],
                  let model = (scope["model"] as? [String: Any])?["display_name"] as? String else { continue }
            let name = "\(model) week"
            if !out.contains(where: { $0.name == name }) { out.append(Limit(name: name, used: used, resets: date(w["resets_at"]))) }
        }
        return out
    }

    static func codex(_ j: [String: Any]) -> [Limit] {
        guard let r = j["rate_limit"] as? [String: Any] else { return [] }
        return ["primary_window", "secondary_window"].compactMap { key in
            guard let w = r[key] as? [String: Any], let used = number(w["used_percent"]) else { return nil }
            return Limit(name: name(seconds: number(w["limit_window_seconds"]) ?? 0), used: used, resets: date(w["reset_at"]))
        }
    }

    /// The same numbers as Codex last wrote them in a session's log.
    static func codexLog(_ text: String) -> [Limit] {
        for line in text.components(separatedBy: "\n").reversed() where line.contains("\"rate_limits\"") {
            guard let j = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let r = (j["payload"] as? [String: Any])?["rate_limits"] as? [String: Any] else { continue }
            let found: [Limit] = ["primary", "secondary"].compactMap { key in
                guard let w = r[key] as? [String: Any], let used = number(w["used_percent"]) else { return nil }
                return Limit(name: name(seconds: (number(w["window_minutes"]) ?? 0) * 60), used: used, resets: date(w["resets_at"]))
            }
            if !found.isEmpty { return found }
        }
        return []
    }

    static func grok(_ j: [String: Any]) -> [Limit] {
        guard let c = j["config"] as? [String: Any] else {
            // The older answer counts cents.
            func cents(_ v: Any?) -> Double? { number((v as? [String: Any])?["val"]) }
            guard let cap = cents(j["monthlyLimit"]), cap > 0, let spent = cents((j["usage"] as? [String: Any])?["totalUsed"]) else { return [] }
            return [Limit(name: "Month", used: spent / cap * 100, resets: date((j["billingCycle"] as? [String: Any])?["billingPeriodEnd"]))]
        }
        func val(_ k: String) -> Double? { number((c[k] as? [String: Any])?["val"]) }
        var used = number(c["creditUsagePercent"])
        if used == nil, let spent = val("onDemandUsed"), let cap = val("onDemandCap"), cap > 0 { used = spent / cap * 100 }
        guard let used else { return [] }
        let period = c["currentPeriod"] as? [String: Any]
        let end = date(period?["end"]) ?? date(c["billingPeriodEnd"])
        var label = "Credits"
        if let a = date(period?["start"]), let b = date(period?["end"]) { label = name(seconds: b.timeIntervalSince(a)) }
        return [Limit(name: label, used: used, resets: end)]
    }

    enum GrokAnswer: Equatable { case limits([Limit]), none(String), unknown }

    /// What `grok usage --json` prints, as its manual describes it. A terminal's welcome words
    /// may come first.
    static func grokUsage(_ text: String) -> GrokAnswer {
        guard let from = text.range(of: "{\n") ?? text.range(of: "{\""), let to = text.lastIndex(of: "}"), from.lowerBound < to,
              let j = (try? JSONSerialization.jsonObject(with: Data(text[from.lowerBound...to].utf8))) as? [String: Any] else { return .unknown }
        switch j["status"] as? String {
        case "ok":
            guard let used = number(j["usedPercent"]) else { return .none("Grok doesn't know your usage yet") }
            let period = ["weekly": "Week", "monthly": "Month"][j["period"] as? String ?? ""] ?? "Plan"
            return .limits([Limit(name: period, used: used, resets: date(j["resetsAt"]))])
        case "managedByTeam": return .none("Your team manages this limit")
        case "apiKey": return .none("Signed in with an API key, so there is no plan limit")
        case "modelEndpoint", "selfMetered", "noBillingData": return .none("No plan limits to show")
        default: return .unknown
        }
    }

    /// Claude Code can leave more than one copy of a sign-in behind. The newest is the live one.
    static func newest(_ all: [[String: Any]]) -> (key: String, expires: Date?)? {
        all.compactMap { j -> (key: String, expires: Date?)? in
            guard let o = j["claudeAiOauth"] as? [String: Any], let key = o["accessToken"] as? String, !key.isEmpty else { return nil }
            return (key, number(o["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) })
        }.max { ($0.expires ?? .distantPast) < ($1.expires ?? .distantPast) }
    }

    /// Grok's sign-in file is keyed by the address that issued each key.
    static func grokKey(_ j: [String: Any]) -> (key: String, expires: Date?)? {
        let rank = { (k: String) in k.hasPrefix("https://auth.x.ai::") ? 0 : 1 }
        for k in j.keys.sorted(by: { (rank($0), $0) < (rank($1), $1) }) {
            if let e = j[k] as? [String: Any], let key = e["key"] as? String, !key.isEmpty { return (key, date(e["expires_at"])) }
        }
        return nil
    }
}
