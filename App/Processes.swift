import AppKit
import Darwin

/// Small questions about running programs.
enum Processes {
    static func alive(_ pid: Int32) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    static func info(_ pid: Int32) -> (parent: Int32, started: Double, name: String)? {
        var b = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &b, size) == size else { return nil }
        let name = withUnsafeBytes(of: b.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (Int32(bitPattern: b.pbi_ppid), Double(b.pbi_start_tvsec) + Double(b.pbi_start_tvusec) / 1e6, name)
    }

    /// Programs this one has started since a moment, leaving out the one that keeps the Mac awake.
    static func children(of pid: Int32, since: Date) -> Set<Int32> {
        var pids = [Int32](repeating: 0, count: 256)
        let n = proc_listchildpids(pid, &pids, Int32(pids.count * MemoryLayout<Int32>.size))
        guard n > 0 else { return [] }
        return Set(pids.prefix(Int(min(n, 256))).filter { child in
            guard child > 0, let i = info(child) else { return false }
            return i.started > since.timeIntervalSince1970 + 0.5 && i.name != "caffeinate"
        })
    }

    /// The app whose window a program lives in: Terminal, iTerm, VS Code, Claude and so on.
    static func app(of pid: Int32) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<12 where p > 1 {
            if let a = NSRunningApplication(processIdentifier: p), a.activationPolicy == .regular { return a }
            guard let i = info(p) else { return nil }
            p = i.parent
        }
        return nil
    }

    /// Runs a program off the main thread and hands back what it printed, or nil if it failed.
    /// With `input`, it is a conversation: the lines go in and the program runs until it has
    /// printed a line `done` likes.
    static func run(_ path: String, _ args: [String], cwd: String? = nil, seconds: Double = 30, input: String? = nil, done: ((String) -> Bool)? = nil) async -> Data? {
        await withCheckedContinuation { reply in
            DispatchQueue.global(qos: .utility).async {
                let p = Process(), out = Pipe(), into = Pipe()
                p.executableURL = URL(fileURLWithPath: path)
                p.arguments = args
                if let cwd, FileManager.default.fileExists(atPath: cwd) { p.currentDirectoryURL = URL(fileURLWithPath: cwd) }
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = input == nil ? FileHandle.nullDevice : into
                do { try p.run() } catch { reply.resume(returning: nil); return }
                let limit = DispatchWorkItem { if p.isRunning { p.terminate(); usleep(500_000); if p.isRunning { kill(p.processIdentifier, SIGKILL) } } }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: limit)
                if let input {
                    fcntl(into.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                    try? into.fileHandleForWriting.write(contentsOf: Data(input.utf8))
                }
                var data = Data(), found = false
                while !found {
                    let more = out.fileHandleForReading.availableData
                    if more.isEmpty { break }
                    data += more
                    if let done { found = String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast().contains(where: done) }
                }
                if found { p.terminate() }
                try? into.fileHandleForWriting.close()
                p.waitUntilExit()
                limit.cancel()
                reply.resume(returning: found || (done == nil && p.terminationStatus == 0) ? data : nil)
            }
        }
    }

    /// Runs one of the tools the way your terminal would find it, as one account, without
    /// Perch's own hook noticing.
    static func tool(_ command: String, _ a: Account, seconds: Double, input: String? = nil, done: ((String) -> Bool)? = nil) async -> Data? {
        await run("/bin/zsh", ["-lic", "export PERCH_QUIET=1; exec env \(a.prefix)\(command)"], cwd: Paths.root.path, seconds: seconds, input: input, done: done)
    }
}
