import AppKit
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
    let model = Model()
    let window = Floating()
    lazy var strip = Strip(model)
    private var expanded = false
    private var closedAt = Date.distantPast
    var item: NSStatusItem!

    func applicationDidFinishLaunching(_ n: Notification) {
        // Two copies would fight over the same notes.
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { NSApp.terminate(nil); return }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        window.closed = { [weak self] in self?.expanded = false; self?.closedAt = Date(); self?.draw() }
        Shortcut.listen { [weak self] in self?.toggle() }
        model.changed = { [weak self] in self?.draw() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.model.refresh() }
        }
        let menu = NSMenu()
        let edit = NSMenu(title: "Edit")
        for (label, selector, key) in [("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle: label, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        let application = NSMenu(title: "AgentsAbove")
        application.addItem(withTitle: "Quit AgentsAbove", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appItem = NSMenuItem(), editItem = NSMenuItem()
        menu.addItem(appItem); appItem.submenu = application
        menu.addItem(editItem); editItem.submenu = edit
        NSApp.mainMenu = menu
        NSApp.servicesProvider = self
        model.mission.present = { [weak self] in self?.show(tools: true) }
        model.mission.back = { [weak self] in self?.show() }
        model.start()
        draw()
        if !UserDefaults.standard.bool(forKey: "opened") {
            UserDefaults.standard.set(true, forKey: "opened")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.show() }
        }
    }

    func applicationWillTerminate(_ n: Notification) { if item != nil { model.saveBook(); model.letGoOfAll(); try? FileManager.default.removeItem(at: Paths.pid) } }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool { show(); return false }

    /// agentsabove://session/<id> from the desktop widget. Only chats AgentsAbove already knows open.
    func application(_ a: NSApplication, open urls: [URL]) {
        guard let u = urls.first, u.scheme == "agentsabove" || u.scheme == "perch" else { return }
        if u.host == "mission" { model.mission.show() }
        else if u.host == "launch" {
            let path = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "folder" }?.value ?? ""
            model.mission.show(.launch, folder: path.hasPrefix("/") ? path : "")
        } else if u.host == "session" { model.open(u.lastPathComponent) } else { show() }
    }

    @objc func newAgentsAboveTask(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        guard let url = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL else { return }
        model.mission.show(.launch, folder: url.hasDirectoryPath ? url.path : url.deletingLastPathComponent().path)
    }

    @objc func toggle() {
        if window.isVisible { window.dismiss(); return }
        // The click that closed it lands here too.
        if Date().timeIntervalSince(closedAt) > 0.2 { show() }
    }

    func show(tools: Bool = false) {
        guard let b = item?.button, let w = b.window, !window.isVisible || tools != expanded else { return }
        expanded = tools
        if !window.isVisible { model.refresh() }
        strip.update(hide: true)
        if tools {
            window.presentTools(model, below: w.convertToScreen(b.convert(b.bounds, to: nil)), on: w.screen ?? NSScreen.main ?? NSScreen.screens[0])
            return
        }
        window.present(below: w.convertToScreen(b.convert(b.bounds, to: nil)), on: w.screen ?? NSScreen.main ?? NSScreen.screens[0]) { room, resize in
            AnyView(Panel(model: model, room: room, resize: resize, close: { [weak window] in window?.dismiss() }))
        }
    }

    func draw() {
        guard let b = item?.button else { return }
        let s = model.status
        strip.update(hide: window.isVisible)
        b.image = Icon.menu(peak: s.peak, waiting: s.needsYou.count)
        if s.needsYou.isEmpty, let icon = UserDefaults.standard.string(forKey: "menuIcon"), !icon.isEmpty {
            b.image = NSImage(systemSymbolName: icon, accessibilityDescription: "AgentsAbove")
        }
        b.imagePosition = .imageLeading
        b.title = s.peak.map { " \(Int($0.rounded()))%" } ?? ""
        b.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        b.setAccessibilityLabel("AgentsAbove, \(s.needsYou.count) waiting, highest limit \(Int(s.peak ?? 0)) percent used")
    }
}

enum Icon {
    /// A ring that fills with your fullest limit, or an orange count when a chat needs you.
    static func menu(peak: Double?, waiting: Int) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { r in
            if waiting > 0 {
                NSColor.systemOrange.setFill()
                NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
                let t = NSAttributedString(string: waiting > 9 ? "9+" : "\(waiting)", attributes: [.font: NSFont.systemFont(ofSize: waiting > 9 ? 9 : 11, weight: .bold), .foregroundColor: NSColor.white])
                t.draw(at: NSPoint(x: r.midX - t.size().width / 2, y: r.midY - t.size().height / 2))
                return true
            }
            ring(in: r.insetBy(dx: 3, dy: 3), width: 2.6, used: peak ?? 0, color: .black, back: NSColor.black.withAlphaComponent(0.28))
            return true
        }
        img.isTemplate = waiting == 0
        return img
    }

    static func ring(in r: NSRect, width: CGFloat, used: Double, color: NSColor, back: NSColor) {
        let c = NSPoint(x: r.midX, y: r.midY)
        let all = NSBezierPath(ovalIn: r)
        all.lineWidth = width
        back.setStroke(); all.stroke()
        guard used > 0 else { return }
        let arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: r.width / 2, startAngle: 90, endAngle: 90 - 360 * min(99.9, used) / 100, clockwise: true)
        arc.lineWidth = width; arc.lineCapStyle = .round
        color.setStroke(); arc.stroke()
    }

    static func app() -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { r in
            let box = NSBezierPath(roundedRect: r.insetBy(dx: 100, dy: 100), xRadius: 186, yRadius: 186)
            NSGradient(starting: NSColor(red: 0.13, green: 0.15, blue: 0.24, alpha: 1), ending: NSColor(red: 0.24, green: 0.28, blue: 0.44, alpha: 1))!.draw(in: box, angle: 90)
            ring(in: r.insetBy(dx: 300, dy: 300), width: 84, used: 68, color: .white, back: NSColor.white.withAlphaComponent(0.2))
            NSColor.systemOrange.setFill()
            NSBezierPath(ovalIn: NSRect(x: 452, y: 452, width: 120, height: 120)).fill()
            return true
        }
    }
}

@MainActor
enum Pictures {
    static func png(_ img: NSImage, _ size: Int, _ path: String) {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    static func shoot(_ content: some View, _ dark: Bool, _ path: String) {
        let view = NSHostingView(rootView: content.background(Color(nsColor: .windowBackgroundColor)))
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: view.fittingSize), styleMask: .borderless, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        w.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
    }

    /// Draws the widgets and icons with made-up chats.
    static func widgets(_ folder: String) {
        for (name, size, w, h) in [("small", WidgetBody.Size.small, 170.0, 170.0), ("medium", .medium, 364, 170), ("large", .large, 364, 382)] {
            shoot(WidgetBody(status: .demo, size: size).padding(16).frame(width: w, height: h), size == .medium, "\(folder)/widget-\(name).png")
        }
        png(Icon.menu(peak: 81, waiting: 0), 72, "\(folder)/menu.png")
        png(Icon.menu(peak: 81, waiting: 2), 72, "\(folder)/menu-waiting.png")
    }

    /// Shows the real panel with made-up chats over a colourful backdrop, for a screenshot.
    /// Glass only looks like glass on a screen, so it can't be drawn to a file directly.
    static func stage(_ which: String) {
        let screen = NSScreen.screens[0]
        let dark = which.hasSuffix("dark")
        NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let back = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        back.contentView = NSHostingView(rootView: LinearGradient(colors: dark ? [.indigo, .black, .teal] : [.cyan, .blue, .pink, .orange], startPoint: .topLeading, endPoint: .bottomTrailing).ignoresSafeArea())
        back.orderFront(nil)
        let m = Model()
        var demo = Status.demo
        if which == "island" {
            UserDefaults.standard.register(defaults: ["island": true, "strip": true, "streamer": false])
            demo.sessions = Array(demo.list(.working).prefix(1))
        }
        m.pretend(demo)
        let w = Floating()
        if which.hasPrefix("mission") {
            w.presentTools(m, below: NSRect(x: screen.visibleFrame.maxX - 85, y: screen.visibleFrame.maxY, width: 24, height: 22), on: screen)
            stageWindows = [back, w]
            stageModel = m
            return
        }
        if which == "island" {
            let island = Strip(m)
            stageWindows = [back, island]
            island.update(hide: false)
            if ProcessInfo.processInfo.environment["CI"] == "true" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let point = CGPoint(x: island.frame.midX, y: screen.frame.maxY - island.frame.midY)
                    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                    guard island.frame.width >= 350, island.frame.height >= 80 else {
                        print("Island failed to expand: \(island.frame)")
                        exit(1)
                    }
                }
            }
            return
        }
        if which.hasPrefix("strip") {
            let h = NSHostingView(rootView: StripView(model: m))
            let p = NSPanel(contentRect: NSRect(x: 600, y: 300, width: Strip.width, height: 220), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            p.isOpaque = false; p.backgroundColor = .clear; p.contentView = h; p.level = .statusBar; p.orderFrontRegardless()
            stageWindows = [back, p]
            return
        }
        let tab = Tab.allCases.first { which.hasPrefix($0.rawValue) } ?? .now
        w.present(below: NSRect(x: screen.frame.midX, y: screen.visibleFrame.maxY, width: 20, height: 22), on: screen) { room, resize in
            AnyView(Panel(model: m, room: room, tab: tab, composing: which.hasPrefix("compose") ? Compose(text: "Add a dark mode switch", project: "site") : nil, settings: which.hasPrefix("settings"), open: which.hasPrefix("settings") ? "claude" : nil, resize: resize))
        }
        stageWindows = [back, w]
    }
    static var stageModel: Model?
    static var stageWindows: [NSWindow] = []
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let args = CommandLine.arguments
    if args.count == 3, args[1] == "--icon" { Pictures.png(Icon.app(), 1024, args[2]); exit(0) }
    if args.count == 3, args[1] == "--pictures" { Pictures.widgets(args[2]); exit(0) }
    if args.count == 3, args[1] == "--stage" { app.setActivationPolicy(.accessory); app.finishLaunching(); Pictures.stage(args[2]); app.run() }
    let delegate = Delegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
