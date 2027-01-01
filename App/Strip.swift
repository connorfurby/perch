import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A little glass card that stays on screen while agents work. Drag it where you like.
@MainActor
final class Strip: NSPanel {
    private let model: Model
    private var down: NSEvent?
    private var corner: NSPoint?
    private let prefs = UserDefaults.standard

    init(_ model: Model) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: Strip.width, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .statusBar
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
        // Stationary, so clicking the wallpaper doesn't sweep it away with the other windows.
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        if prefs.object(forKey: "stripX") != nil { corner = NSPoint(x: prefs.double(forKey: "stripX"), y: prefs.double(forKey: "stripY")) }
    }
    static let width: CGFloat = 304

    /// On screen only while there is something to show.
    func update(hide: Bool) {
        let busy = !model.status.needsYou.isEmpty || !model.status.list(.working).isEmpty
        if hide || !busy || !model.strip {
            if isVisible { orderOut(nil); contentView = nil }
        } else if !isVisible {
            let host = NSHostingView(rootView: StripView(model: model) { [weak self] h in
                // Never while the view is still being laid out.
                DispatchQueue.main.async { self?.fit(h) }
            }.frame(maxHeight: .infinity, alignment: .top))
            host.sizingOptions = []
            contentView = host
            fit(240)
            orderFrontRegardless()
        }
    }

    private func fit(_ height: CGFloat) {
        guard height > 1, let main = NSScreen.screens.first else { return }
        let home = NSPoint(x: main.visibleFrame.maxX - 2, y: main.visibleFrame.maxY - 2)
        var c = corner ?? home
        // The screen it was on may be gone.
        if !NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(c) }) { c = home }
        setFrame(NSRect(x: c.x - Strip.width, y: c.y - height, width: Strip.width, height: height), display: true)
    }

    /// A press that moves drags the card. A press that doesn't is a click on what is under it.
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { down = e }
        if e.type == .leftMouseDragged, let d = down, hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 4 {
            down = nil
            performDrag(with: d)
            corner = NSPoint(x: frame.maxX, y: frame.maxY)
            prefs.set(frame.maxX, forKey: "stripX"); prefs.set(frame.maxY, forKey: "stripY")
            return
        }
        super.sendEvent(e)
    }
}

struct StripView: View {
    @ObservedObject var model: Model
    var resize: (CGFloat) -> Void = { _ in }

    var body: some View {
        let list = model.status.needsYou + model.status.list(.working), calm = model.status.needsYou.isEmpty
        VStack(alignment: .leading, spacing: 2) {
            ForEach(list.prefix(4)) { s in
                Button { model.open(s.id) } label: {
                    HStack(spacing: 9) {
                        Badge(agent: s.agent, size: 22)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(s.heading).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text(s.phase.needsYou ? s.phase.label : s.activity ?? s.place)
                                .font(.system(size: 11)).lineLimit(1)
                                .foregroundStyle(s.phase.needsYou ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        }
                        Spacer(minLength: 4)
                        Text(s.since, style: .timer).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing).frame(width: 48, alignment: .trailing)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if list.count > 4 { Text("and \(list.count - 4) more").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 39).padding(.bottom, 4) }
        }
        .padding(5)
        .frame(width: 280)
        .glass(20, tint: calm ? nil : .orange.opacity(0.2))
        .contextMenu { Button("Turn Off the Floating Card") { model.strip = false } }
        .padding(12)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { resize($0) }
    }
}

/// Control, Option and P opens Perch from anywhere.
@MainActor
enum Shortcut {
    private static var act: () -> Void = {}
    private static var key: EventHotKeyRef?
    static func listen(_ f: @escaping () -> Void) {
        act = f
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            MainActor.assumeIsolated { Shortcut.act() }
            return noErr
        }, 1, &kind, nil, nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x50524348, id: 1), GetApplicationEventTarget(), 0, &key)
    }
}
