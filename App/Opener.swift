import AppKit

/// Takes you to a chat: its own tab if it is still running, a resumed one if it isn't.
@MainActor
enum Opener {
    static func open(_ s: Session, _ account: Account) {
        if s.isCloud {
            if safe(s.id) { website(account, "https://claude.ai/code/" + s.id) }
            return
        }
        if Processes.alive(s.pid), let app = Processes.app(of: s.pid) {
            switch app.bundleIdentifier ?? "" {
            case "com.apple.Terminal": tab(s, terminal, app)
            case "com.googlecode.iterm2": tab(s, iterm, app)
            case "com.anthropic.claudefordesktop": desktop(s, account, app)
            case "com.openai.codex", "com.openai.chat": codexApp(s, app)
            case let id where editors.contains(where: id.contains):
                // Opening the folder brings forward the window that already has it.
                if let url = app.bundleURL, !s.cwd.isEmpty {
                    NSWorkspace.shared.open([URL(fileURLWithPath: s.cwd)], withApplicationAt: url, configuration: NSWorkspace.OpenConfiguration())
                } else { app.activate() }
            default: app.activate()
            }
        } else if Processes.alive(s.pid) {
            // Running where AgentsAbove can't see a window, such as tmux. Bring the terminal forward
            // rather than start a second copy of a live chat.
            let terminals = ["com.mitchellh.ghostty", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.apple.Terminal"]
            terminals.lazy.compactMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first }.first?.activate()
        } else if s.agent == .codex, s.pid == 0, s.phase != .recent,
                  let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.openai.codex").first {
            codexApp(s, app)
        } else if s.entry == "claude-desktop" {
            desktop(s, account, nil)
        } else {
            resume(s, account)
        }
    }

    private static let editors = ["VSCode", "todesktop", "VSCodium", "windsurf", "dev.zed"]

    private static func safe(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }

    private static func desktop(_ s: Session, _ account: Account, _ app: NSRunningApplication?) {
        app?.activate()
        guard safe(s.id) else { return }
        // Claude Code's own way to show a session in the desktop app.
        Task { _ = await Processes.run("/bin/zsh", ["-lic", "\(account.prefix)claude --desktop --resume \(s.id)"], cwd: s.cwd) }
    }

    private static func codexApp(_ s: Session, _ app: NSRunningApplication) {
        if safe(s.id), let url = URL(string: "codex://threads/\(s.id)"), NSWorkspace.shared.open(url) { return }
        app.activate()
    }

    private static func tab(_ s: Session, _ script: (String) -> String, _ app: NSRunningApplication) {
        guard s.tty.range(of: "^ttys[0-9]+$", options: .regularExpression) != nil else { app.activate(); return }
        var error: NSDictionary?
        NSAppleScript(source: script("/dev/" + s.tty))?.executeAndReturnError(&error)
        if error != nil { app.activate() }
    }

    private static func terminal(_ tty: String) -> String {
        """
        tell application "Terminal"
          repeat with w in windows
            repeat with t in tabs of w
              if tty of t is "\(tty)" then
                set selected of t to true
                set index of w to 1
                activate
                return
              end if
            end repeat
          end repeat
          activate
        end tell
        """
    }

    private static func iterm(_ tty: String) -> String {
        """
        tell application "iTerm2"
          repeat with w in windows
            repeat with t in tabs of w
              repeat with s in sessions of t
                if tty of s is "\(tty)" then
                  select w
                  select t
                  select s
                  activate
                  return
                end if
              end repeat
            end repeat
          end repeat
          activate
        end tell
        """
    }

    private static func resume(_ s: Session, _ account: Account) {
        guard safe(s.id) else { return }
        let command = [Agent.claude: "claude --resume", .codex: "codex resume", .grok: "grok --resume"][s.agent]!
        run("\(command) \(s.id)", account, folder: s.cwd)
    }

    /// Starts a chat in a folder, with its first message already sent if there is one.
    @discardableResult static func start(_ a: Account, folder: String = "", prompt: String = "") -> Bool {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return run(a.command, a, folder: folder) }
        // Through a file, so nothing in the message can be taken for a command.
        let file = Paths.root.appendingPathComponent("ask-\(UUID().uuidString).md")
        guard (try? (text.hasPrefix("-") ? " " + text : text).write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let p = quoted(file.path)
        return run("ask=$(cat \(p)); rm -f \(p); exec \(a.command) \"$ask\"", a, folder: folder, stay: true)
    }

    static func signIn(_ a: Account) {
        run("""
        echo "Signing in to \(a.agent.tool)\(a.browser.map { " with " + $0.label } ?? "")."
        echo "If a different browser opens, copy the link below into the right one."
        echo
        \(a.login)
        """, a, stay: true)
    }

    /// Opens a terminal set up for one account: its folder, and its browser for any link.
    @discardableResult private static func run(_ command: String, _ a: Account, folder: String = "", stay: Bool = false) -> Bool {
        var lines = ["#!/bin/zsh -li", "rm -f -- \"$0\""]
        for (k, v) in a.environment { lines.append("export \(k)=\(quoted(v))") }
        if let shim = shim(a) { lines += ["export BROWSER=\(quoted(shim + "/open"))", "export PATH=\(quoted(shim)):$PATH"] }
        if !folder.isEmpty { lines.append("cd -- \(quoted(folder)) || exit") }
        lines.append(stay ? command : "exec " + command)
        let file = Paths.root.appendingPathComponent("chat-\(UUID().uuidString).command")
        guard (try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)) != nil else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        return NSWorkspace.shared.open(file)
    }

    /// Tools open links with the "open" command. This one sends web links to the account's
    /// browser and passes everything else along.
    private static func shim(_ a: Account) -> String? {
        guard let b = a.browser else { return nil }
        let dir = Paths.root.appendingPathComponent("browsers/\(a.id)")
        let words = b.arguments("@").dropLast().map(quoted).joined(separator: " ")
        let text = """
        #!/bin/sh
        case "$1" in
          http://*|https://*) exec /usr/bin/open \(words) "$1" ;;
          *) exec /usr/bin/open "$@" ;;
        esac

        """
        let file = dir.appendingPathComponent("open")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        } catch { return nil }
        return dir.path
    }

    static func website(_ a: Account, _ page: String? = nil) {
        let page = page ?? a.site
        guard let b = a.browser else { NSWorkspace.shared.open(URL(string: page)!); return }
        Task { _ = await Processes.run("/usr/bin/open", b.arguments(page)) }
    }
}

/// Every browser on this Mac, with the profiles of those that let another app pick one.
enum Browsers {
    private static let data = [
        "com.google.Chrome": "Google/Chrome", "com.google.Chrome.beta": "Google/Chrome Beta", "com.brave.Browser": "BraveSoftware/Brave-Browser",
        "com.microsoft.edgemac": "Microsoft Edge", "com.vivaldi.Vivaldi": "Vivaldi", "org.chromium.Chromium": "Chromium",
    ]

    static func all() -> [Browser] {
        var seen = Set<String>(), out: [Browser] = []
        for app in NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!) {
            guard let bundle = Bundle(url: app), let id = bundle.bundleIdentifier, seen.insert(id).inserted else { continue }
            // Editors and chat apps say they open links too. A browser also opens web pages from disk.
            let types = bundle.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
            let html = types.contains { ($0["LSItemContentTypes"] as? [String] ?? []).contains("public.html") || ($0["CFBundleTypeExtensions"] as? [String] ?? []).contains("html") }
            guard html else { continue }
            let name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "").replacingOccurrences(of: "Google ", with: "")
            let state = data[id].map { Paths.home.appendingPathComponent("Library/Application Support/\($0)/Local State") }
            let j = state.flatMap { try? Data(contentsOf: $0) }.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            let profiles = Browser.profiles(j)
            if profiles.isEmpty { out.append(Browser(app: app.path, name: name)) }
            for p in profiles { out.append(Browser(app: app.path, name: name, profile: p.folder, profileName: p.name, email: p.email)) }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
