import CryptoKit
import Foundation

/// The browser, and the profile inside it, where an account is signed in.
struct Browser: Codable, Hashable, Identifiable {
    var app: String          // path to the .app
    var name: String         // "Chrome"
    var profile: String?     // the profile's folder, "Profile 1"
    var profileName: String? // what you called it, "Work"
    var email: String?
    var id: String { app + "|" + (profile ?? "") }
    var label: String { profileName.map { "\(name) · \($0)" } ?? name }

    /// What to hand /usr/bin/open.
    func arguments(_ url: String) -> [String] {
        if let profile { return ["-n", "-a", app, "--args", "--profile-directory=\(profile)", url] }
        return ["-a", app, url]
    }

    /// The profiles in a Chrome-style browser's "Local State" file.
    static func profiles(_ j: [String: Any]) -> [(folder: String, name: String, email: String?)] {
        let cache = (j["profile"] as? [String: Any])?["info_cache"] as? [String: Any] ?? [:]
        return cache.compactMap { folder, v in
            guard let v = v as? [String: Any], !folder.isEmpty else { return nil }
            let mail = v["user_name"] as? String ?? ""
            return (folder, v["name"] as? String ?? folder, mail.isEmpty ? nil : mail)
        }.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }
    }
}

/// One sign-in. Every tool keeps a sign-in, its settings and its chats in one folder, and will
/// use another folder if told to, so an account is a folder with a name.
struct Account: Codable, Identifiable, Equatable {
    var id: String
    var agent: Agent
    var name: String
    var folder: String
    var browser: Browser?
    /// Picked by you, so AgentsAbove won't choose for you again.
    var browserPicked = false
    var hidden = false

    static let dirs: [Agent: String] = [.claude: ".claude", .codex: ".codex", .grok: ".grok"]
    static let variables: [Agent: String] = [.claude: "CLAUDE_CONFIG_DIR", .codex: "CODEX_HOME", .grok: "GROK_HOME"]

    static func main(_ a: Agent, home: URL = Paths.home) -> Account {
        Account(id: a.rawValue, agent: a, name: a.name, folder: home.appendingPathComponent(dirs[a]!).path)
    }

    var isMain: Bool { id == agent.rawValue }
    func file(_ path: String) -> URL { URL(fileURLWithPath: folder).appendingPathComponent(path) }

    /// The tool's own folder needs no setting.
    var environment: [String: String] { isMain ? [:] : [Account.variables[agent]!: folder] }
    /// Words to put in front of a command in a terminal.
    var prefix: String { environment.map { "\($0)=\(quoted($1)) " }.joined() }

    /// claude, codex or grok: each tool's command is its name.
    var command: String { agent.rawValue }
    var login: String { agent == .claude ? "claude auth login" : "\(agent.rawValue) login" }
    var site: String { [.claude: "https://claude.ai", .codex: "https://chatgpt.com", .grok: "https://grok.com"][agent]! }

    /// Claude Code names its Keychain entry after the folder it was told to use.
    var keychain: String {
        guard !isMain else { return "Claude Code-credentials" }
        let hash = SHA256.hash(data: Data(folder.precomposedStringWithCanonicalMapping.utf8))
        return "Claude Code-credentials-" + hash.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// The address this account is signed in with, from the tool's own files.
    func email(home: URL = Paths.home) -> String? {
        func read(_ u: URL) -> [String: Any]? { (try? Data(contentsOf: u)).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        switch agent {
        case .claude:
            let j = read(isMain ? home.appendingPathComponent(".claude.json") : file(".claude.json"))
            return (j?["oauthAccount"] as? [String: Any])?["emailAddress"] as? String
        case .codex:
            let t = (read(file("auth.json"))?["tokens"] as? [String: Any])?["id_token"] as? String
            return t.flatMap(Account.claims)?["email"] as? String
        case .grok:
            return read(file("auth.json"))?.values.lazy.compactMap { ($0 as? [String: Any])?["email"] as? String }.first
        }
    }

    /// The readable middle of a sign-in token.
    static func claims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var s = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return Data(base64Encoded: s).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }

    /// The saved list, plus any account folder already on this Mac that isn't in it.
    static func find(_ saved: [Account], home: URL = Paths.home) -> [Account] {
        let fm = FileManager.default
        var out = saved
        func add(_ a: Account) { if !out.contains(where: { $0.id == a.id || $0.folder == a.folder }) { out.append(a) } }
        for a in Agent.allCases where fm.fileExists(atPath: home.appendingPathComponent(dirs[a]!).path) { add(main(a, home: home)) }
        for name in ((try? fm.contentsOfDirectory(atPath: home.path)) ?? []).sorted() {
            for a in Agent.allCases where name.hasPrefix(dirs[a]! + "-") {
                let url = home.appendingPathComponent(name)
                // Other tools use names like .claude-something. Only a real sign-in counts.
                let proof = a == .claude ? [".claude.json", ".credentials.json"] : ["auth.json"]
                guard proof.contains(where: { fm.fileExists(atPath: url.appendingPathComponent($0).path) }) else { continue }
                add(Account(id: String(name.dropFirst()), agent: a, name: String(name.dropFirst(dirs[a]!.count + 1)).capitalized, folder: url.path))
            }
        }
        return out.sorted { ($0.agent.order, $0.isMain ? 0 : 1) < ($1.agent.order, $1.isMain ? 0 : 1) }
    }

    /// A new account with a folder nobody is using.
    static func fresh(_ a: Agent, among all: [Account], home: URL = Paths.home) -> Account {
        if !all.contains(where: { $0.id == a.rawValue }) { return main(a, home: home) }
        var n = 2
        func folder(_ n: Int) -> String { home.appendingPathComponent("\(dirs[a]!)-\(n)").path }
        while all.contains(where: { $0.folder == folder(n) }) || FileManager.default.fileExists(atPath: folder(n)) { n += 1 }
        return Account(id: "\(a.rawValue)-\(n)", agent: a, name: "\(a.name) \(n)", folder: folder(n))
    }

    /// The one browser profile signed in with the same address, if there is exactly one.
    static func match(_ email: String?, _ all: [Browser]) -> Browser? {
        guard let email = email?.lowercased() else { return nil }
        let hits = all.filter { $0.email?.lowercased() == email }
        return hits.count == 1 ? hits[0] : nil
    }
}

/// Safe to put in a shell command.
func quoted(_ s: String) -> String {
    if s.range(of: "^[A-Za-z0-9_./-]+$", options: .regularExpression) != nil { return s }
    return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}
