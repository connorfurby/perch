import AppKit
import Carbon.HIToolbox
import SwiftUI

/// A little glass card that stays on screen while agents work. Drag it where you like.
@MainActor
final class Strip: NSPanel {
    private let model: Model
    private var revision = 0
    private var layout = ""
    private var down: NSEvent?
    private var corner: NSPoint?
    private let prefs = UserDefaults.standard

    init(_ model: Model) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: Strip.width, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        acceptsMouseMovedEvents = true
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
        let next = "\(prefs.bool(forKey: "island"))-\(prefs.string(forKey: "display") ?? "")"
        if next != layout { layout = next; orderOut(nil); contentView = nil }
        let busy = prefs.bool(forKey: "island") || model.completion != nil || !model.status.needsYou.isEmpty || !model.status.list(.working).isEmpty
        if hide || !busy || !model.strip {
            if isVisible { orderOut(nil); contentView = nil }
        } else if !isVisible {
            revision += 1
            let current = revision
            let host = NSHostingView(rootView: StripView(model: model) { [weak self] size in
                // Never while the view is still being laid out.
                DispatchQueue.main.async { if self?.revision == current { self?.fit(size) } }
            }.frame(maxHeight: .infinity, alignment: .top))
            host.sizingOptions = []
            contentView = host
            fit(prefs.bool(forKey: "island") ? CGSize(width: 190, height: 39) : CGSize(width: Strip.width, height: 240))
            orderFrontRegardless()
        }
    }

    private func fit(_ size: CGSize) {
        let height = ceil(size.height)
        guard height > 1, let main = NSScreen.screens.first else { return }
        if prefs.bool(forKey: "island") {
            let screens = NSScreen.screens
            let i = Int(prefs.string(forKey: "display") ?? "") ?? -1
            let screen = screens.indices.contains(i) ? screens[i] : main
            let width = ceil(size.width)
            setFrame(NSRect(x: screen.frame.midX - width / 2, y: screen.visibleFrame.maxY - height, width: width, height: height), display: true)
            return
        }
        let home = NSPoint(x: main.visibleFrame.maxX - 2, y: main.visibleFrame.maxY - 2)
        var c = corner ?? home
        // The screen it was on may be gone.
        if !NSScreen.screens.contains(where: { $0.frame.insetBy(dx: -4, dy: -4).contains(c) }) { c = home }
        setFrame(NSRect(x: c.x - Strip.width, y: c.y - height, width: Strip.width, height: height), display: true)
    }

    /// A press that moves drags the card. A press that doesn't is a click on what is under it.
    override func sendEvent(_ e: NSEvent) {
        if e.type == .leftMouseDown { down = e }
        if !prefs.bool(forKey: "island"), e.type == .leftMouseDragged, let d = down, hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 4 {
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
    var resize: (CGSize) -> Void = { _ in }

    @AppStorage("island") var island = false
    @AppStorage("streamer") var privacy = false
    @State private var hovered = false
    @State private var collapse: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) var reduce
    var body: some View {
        let list = model.status.needsYou + model.status.list(.working), calm = model.status.needsYou.isEmpty
        let compact = privacy || (island && !hovered && model.asks.isEmpty)
        VStack(spacing: 0) {
            if compact {
                Button { model.mission.show() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: model.completion != nil ? "checkmark.circle.fill" : list.isEmpty ? "bird.fill" : "waveform")
                            .symbolEffect(.pulse, isActive: !reduce && !list.isEmpty)
                            .foregroundStyle(calm ? Color.mint : Color.orange)
                        Text(model.completion != nil ? "Task complete" : list.isEmpty ? "All quiet  ·  zzz" : model.status.summary)
                            .font(.system(size: 12, weight: .semibold))
                        if !calm { Text("\(model.status.list(.working).count) live").font(.caption) }
                    }.foregroundStyle(.white).frame(width: 184, height: 33).background(.black, in: Capsule())
                }.buttonStyle(.plain)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    if island {
                        Button { model.mission.show() } label: {
                            HStack {
                                Image(systemName: "bird.fill").foregroundStyle(.mint)
                                Text(model.status.summary).fontWeight(.semibold)
                                Spacer()
                                Text("Open AgentsAbove").foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption)
                            }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if !list.isEmpty { Divider() }
                    }
                    ForEach(list.prefix(4)) { s in
                        Button { model.open(s.id) } label: {
                            HStack(spacing: 9) {
                                Identity(model: model, session: s)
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
                    if let ask = model.asks.first, let source = list.first(where: { $0.id == ask.session }) {
                        Divider()
                        Text(source.agent.tool + " · " + source.heading).font(.caption.bold()).lineLimit(2).padding(.horizontal, 8)
                        Request(ask: ask, model: model).padding(8)
                    }
                    if list.isEmpty && !island { Button("Open AgentsAbove") { model.mission.show() }.padding() }
                    if list.count > 4 { Text("and \(list.count - 4) more").font(.system(size: 11)).foregroundStyle(.secondary).padding(.leading, 39).padding(.bottom, 4) }
                }
                .padding(5)
                .frame(width: island ? 352 : 280)
                .modifier(StripSurface(island: island, calm: calm))
            }
        }
        .padding(island ? 3 : 10)
        .contentShape(Rectangle())
        .onHover { inside in
            collapse?.cancel()
            if inside { hovered = true }
            else {
                collapse = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(260))
                    guard !Task.isCancelled else { return }
                    hovered = false
                }
            }
        }
        .onDisappear { collapse?.cancel() }
        .contextMenu { Button("Turn Off the Floating Card") { model.strip = false } }
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { resize($0) }
    }
}

private struct StripSurface: ViewModifier {
    var island: Bool
    var calm: Bool
    func body(content: Content) -> some View {
        if island {
            content.environment(\.colorScheme, .dark)
                .foregroundStyle(.white)
                .background(.black.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        } else {
            content.glass(20, tint: calm ? nil : .orange.opacity(0.2))
        }
    }
}

/// Control, Option and P opens AgentsAbove from anywhere.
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
