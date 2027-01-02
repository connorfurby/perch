import AppKit
import SwiftUI

/// Liquid Glass on macOS 26, and the closest thing older versions have.
struct GlassCard: ViewModifier {
    var radius: CGFloat = 22
    var tint: Color?
    var press = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content.glassEffect(press ? .regular.tint(tint).interactive() : .regular.tint(tint), in: shape)
        } else { old(content, shape) }
        #else
        old(content, shape)
        #endif
    }

    private func old(_ content: Content, _ shape: RoundedRectangle) -> some View {
        content
            .background { ZStack { Frost(); tint.map { $0.opacity(0.5) } }.clipShape(shape) }
            .overlay(shape.strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

/// Pieces of glass that sit together have to be drawn together.
struct GlassGroup<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: 6) { content } } else { content }
        #else
        content
        #endif
    }
}

private struct Frost: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

extension View {
    func glass(_ radius: CGFloat = 22, tint: Color? = nil, press: Bool = false) -> some View { modifier(GlassCard(radius: radius, tint: tint, press: press)) }
}

/// A clear window under the menu bar icon, so each piece of glass floats on its own the way
/// Control Center's do.
@MainActor
final class Floating: NSPanel {
    static let edge: CGFloat = 14
    private var generation = 0
    private var anchor = NSPoint.zero
    private var room: CGFloat = 800
    private var watch: Any?
    var closed: () -> Void = {}

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 360, height: 10), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .utilityWindow
    }
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { dismiss() }

    /// Shows a view with its top right corner below a point, as tall as it needs to be.
    func present(below button: NSRect, on screen: NSScreen, width: CGFloat = 340 + Floating.edge * 2, _ view: (_ room: CGFloat, _ resize: @escaping (CGFloat) -> Void) -> AnyView) {
        if let watch { NSEvent.removeMonitor(watch); self.watch = nil }
        generation += 1
        let revision = generation
        let area = screen.visibleFrame
        let x = min(max(button.midX - width / 2, area.minX), area.maxX - width)
        anchor = NSPoint(x: x, y: min(button.minY, area.maxY) - 2)
        room = anchor.y - area.minY
        if !isVisible { alphaValue = 0 }
        let host = NSHostingView(rootView: view(room) { [weak self] h in guard let self, revision == self.generation else { return }; self.resize(h, width) })
        host.sizingOptions = []
        contentView = host
        setFrame(NSRect(x: anchor.x, y: anchor.y - 600, width: width, height: 600), display: true)
        makeKeyAndOrderFront(nil)
        // Otherwise the first text box grabs the keyboard.
        DispatchQueue.main.async { self.makeFirstResponder(nil) }
        watch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in MainActor.assumeIsolated { self?.dismiss() } }
    }

    private func resize(_ height: CGFloat, _ width: CGFloat) {
        guard height > 1 else { return }
        let h = min(height, room)
        setFrame(NSRect(x: anchor.x, y: anchor.y - h, width: width, height: h), display: true)
        if alphaValue < 1 { animator().alphaValue = 1 }
    }

    func presentTools(_ model: Model, below button: NSRect, on screen: NSScreen) {
        let width = min(604, screen.visibleFrame.width)
        present(below: button, on: screen, width: width) { room, resize in
            let height = min(room, 666)
            return AnyView(Dashboard(model: model, draft: model.mission.draft)
                .frame(width: width - 24, height: height - 26)
                .glass(24)
                .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 21)
                .onAppear { DispatchQueue.main.async { resize(height) } })
        }
    }

    func dismiss() {
        guard isVisible else { return }
        generation += 1
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
        orderOut(nil)
        // Nothing is drawn while AgentsAbove is closed.
        contentView = nil
        closed()
    }
}
