import Foundation

struct FlightError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Output {
    let text: String
    let status: Int32
    let truncated: Bool
    func require() throws -> String {
        guard status == 0 else { throw FlightError(text.isEmpty ? "Command exited with status \(status)" : String(text.suffix(1000))) }
        return text.trimmingCharacters(in: .newlines)
    }
}

/// Run on a worker thread. No shell interpolation for paths, prompts or branch names.
enum Runner {
    static func run(
        _ executable: String, _ args: [String], in folder: String,
        environment: [String: String] = [:], timeout: Double = 25, limit: Int = 350_000
    ) throws -> Output {
        guard folder.hasPrefix("/") else { throw FlightError("Choose a local folder first.") }
        let p = Process()
        let pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: executable)
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        // Keep CLI diagnostics out of patches, JSON and cross-provider handoffs.
        let errorURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw FlightError("Could not capture command diagnostics.")
        }
        defer { try? FileManager.default.removeItem(at: errorURL) }
        let diagnostics = try FileHandle(forUpdating: errorURL)
        defer { try? diagnostics.close() }
        p.standardError = diagnostics
        try p.run()
        let stop = DispatchWorkItem {
            if p.isRunning {
                p.terminate()
                usleep(500_000)
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }
        var data = Data()
        var clipped = false
        // A background helper can inherit stdout and hold it open after its parent exits.
        var descriptor = pollfd(fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let ready = poll(&descriptor, 1, 150)
            if ready < 0 && errno == EINTR { continue }
            if ready <= 0 {
                if !p.isRunning { break }
                continue
            }
            let n = read(descriptor.fd, &buffer, buffer.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            if n > limit - data.count { clipped = true }
            data.append(contentsOf: buffer.prefix(min(n, limit - data.count)))
        }
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            try diagnostics.seek(toOffset: 0)
            if let message = try diagnostics.read(upToCount: 8192), !message.isEmpty { data.append(message) }
        }
        return Output(text: String(decoding: data, as: UTF8.self), status: p.terminationStatus, truncated: clipped)
    }
}

struct Change: Identifiable {
    var id: String { file }
    var file: String
    var added: String
    var removed: String
    var new: Bool
}

struct Changes {
    var root: String
    var files: [Change]
    var patch: String
    var clipped: Bool
    var summary: String { files.map { "+\($0.added)  −\($0.removed)  \($0.file)" }.joined(separator: "\n") }
    var totals: String {
        let plus = files.compactMap { Int($0.added) }.reduce(0, +)
        let minus = files.compactMap { Int($0.removed) }.reduce(0, +)
        return "\(files.count) files    +\(plus)  −\(minus)"
    }
}

struct Repository {
    let folder: String
    func git(_ args: [String]) throws -> String {
        let result = try Runner.run(
            "/usr/bin/git", ["--no-pager", "-c", "color.ui=false"] + args, in: folder,
            environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"])
        guard !result.truncated else { throw FlightError("Git output is too large. Open the project in your editor.") }
        return try result.require()
    }
    func head() throws -> String { try git(["rev-parse", "--verify", "HEAD"]) }
    func trees() throws -> [String] {
        try git(["worktree", "list", "--porcelain", "-z"]).components(separatedBy: "\0").compactMap {
            $0.hasPrefix("worktree ") ? String($0.dropFirst(9)) : nil
        }
    }
    func create(_ account: String, group: String, base: String, parent: URL = Paths.root.appendingPathComponent("worktrees")) throws
        -> Checkout
    {
        let key = UUID().uuidString.lowercased()
        let branch = "agentsabove/" + key
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let path = parent.appendingPathComponent(key).path
        _ = try git(["worktree", "add", "-b", branch, path, base])
        return Checkout(path: path, branch: branch, base: base, origin: folder, account: account, group: group)
    }
    func merge(_ tree: Checkout) throws {
        guard tree.origin == folder, try git(["status", "--porcelain"]).isEmpty,
            try head() == tree.base
        else { throw FlightError("The original checkout must be clean and still at the starting commit.") }
        let source = Repository(folder: tree.path)
        guard try source.git(["status", "--porcelain"]).isEmpty,
            try source.git(["branch", "--show-current"]) == tree.branch
        else { throw FlightError("Commit changes on the AgentsAbove branch before merging.") }
        let commit = try source.head()
        guard commit != tree.base else { throw FlightError("No new commits to merge.") }
        _ = try git(["merge", "--ff-only", commit])
    }
    func changes(base: String = "HEAD", file: String? = nil) throws -> Changes {
        let root = try git(["rev-parse", "--show-toplevel"])
        let repo = Repository(folder: root)
        let common = ["diff", "--no-ext-diff", "--no-textconv", "--no-renames"]
        let stats = try repo.git(common + ["--numstat", "-z", base, "--"])
        var files = stats.split(separator: "\0").compactMap { record -> Change? in
            let cols = record.split(separator: "\t", maxSplits: 2)
            guard cols.count == 3 else { return nil }
            return Change(file: String(cols[2]), added: String(cols[0]), removed: String(cols[1]), new: false)
        }
        let others = try repo.git(["ls-files", "--others", "--exclude-standard", "-z"])
        for path in others.split(separator: "\0") {
            files.append(Change(file: String(path), added: "new", removed: "0", new: true))
        }
        var args = common + [base, "--"]
        var new = false
        if let file {
            guard let entry = files.first(where: { $0.file == file }) else { throw FlightError("File no longer changed.") }
            new = entry.new
            if new { args = common + ["--no-index", "--", "/dev/null", file] } else { args.append(file) }
        }
        let out = try Runner.run("/usr/bin/git", ["--literal-pathspecs", "--no-pager", "-c", "color.ui=false"] + args, in: root)
        if !(new && out.status == 1) { _ = try out.require() }
        return Changes(root: root, files: files, patch: out.text, clipped: out.truncated)
    }
}
