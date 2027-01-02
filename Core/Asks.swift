import CoreFoundation
import Foundation

/// A request for approval that you can answer from AgentsAbove. The agent's hook is waiting for the
/// answer in ~/.perch/answers.
struct Ask: Identifiable, Equatable {
    /// The name of the note that brought it, which starts with the hook's process number.
    var id: String
    var session: String
    var agent: Agent
    var tool: String
    /// Everything it wants to do, not a summary. You can't say yes to what you can't see.
    var text: String
    var reason: String
    var at: Date
    var pid: Int32 { Int32(id.prefix { $0 != "-" }) ?? 0 }

    init?(_ e: Event, at: Date) {
        guard !e.ticket.isEmpty, e.name == "PermissionRequest", e.agent != .grok else { return nil }
        tool = e.text("tool_name")
        // These want a choice or edits, not a yes.
        guard !tool.isEmpty, tool != "AskUserQuestion", tool != "ExitPlanMode" else { return nil }
        let input = e.json["tool_input"] as? [String: Any] ?? [:]
        id = e.ticket
        session = e.session
        agent = e.agent
        text = Ask.plain(Ask.full(tool, input))
        reason = Ask.plain(input["description"] as? String ?? "")
        self.at = at
        // Too long to read here. The agent's own window shows it better.
        if text.count > 20_000 { return nil }
    }

    /// Short enough for a notification to show all of it.
    var brief: Bool { text.count <= 110 && !text.contains("\n") }

    static func full(_ tool: String, _ input: [String: Any]) -> String {
        var rest = input
        func take(_ k: String) -> String? { (rest.removeValue(forKey: k)) as? String }
        rest["description"] = nil
        rest["timeout"] = nil
        var out: [String] = []
        if let list = input["command"] as? [String] { out.append(list.map(quoted).joined(separator: " ")); rest["command"] = nil }
        else if let c = take("command") { out.append(c) }
        else { out.append(tool.hasPrefix("mcp__") ? "Use " + tool.dropFirst(5).replacingOccurrences(of: "__", with: ": ") : tool) }
        for k in ["file_path", "notebook_path", "path", "url"] { if let p = take(k) { out.append(p) } }
        func marked(_ t: String, _ m: String) -> String { t.components(separatedBy: "\n").map { m + $0 }.joined(separator: "\n") }
        if let o = take("old_string") { out.append(marked(o, "- ")) }
        if let n = take("new_string") { out.append(marked(n, "+ ")) }
        if let c = take("content") { out.append(c) }
        // Anything else it was given, such as leave to run outside the sandbox.
        for k in rest.keys.sorted() {
            let v = rest[k]!
            if let b = v as? NSNumber, CFGetTypeID(b) == CFBooleanGetTypeID() { if b.boolValue { out.append("\(k): yes") }; continue }
            if let s = v as? String { out.append("\(k): \(s)"); continue }
            if JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .withoutEscapingSlashes]) { out.append("\(k): \(String(decoding: d, as: UTF8.self))") }
            else { out.append("\(k): \(v)") }
        }
        return out.joined(separator: "\n")
    }

    /// Spells out characters that are invisible or reorder the text around them, so what you
    /// read is what would run.
    static func plain(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u.properties.generalCategory {
            case .control where u != "\n" && u != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out += "⟨U+\(String(u.value, radix: 16, uppercase: true))⟩"
            default: out.unicodeScalars.append(u)
            }
        }
        return out
    }

    enum Answer: String { case hold, allow, deny, pass }
    /// Tells the waiting hook. `pass` leaves it to the agent's own prompt.
    static func write(_ a: Answer, _ id: String, in folder: URL = Paths.answers) {
        try? (a.rawValue + "\n").write(to: folder.appendingPathComponent(id), atomically: true, encoding: .utf8)
    }
}
