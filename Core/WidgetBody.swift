import SwiftUI

/// What the desktop widget draws. It lives here so the app can take pictures of it too.
struct WidgetBody: View {
    enum Size { case small, medium, large }
    var status: Status?
    var size: Size

    var body: some View {
        Group {
            if let s = status {
                switch size {
                case .small:
                    VStack(alignment: .leading, spacing: 0) {
                        headline(s)
                        Spacer(minLength: 6)
                        rings(s, 44)
                    }
                case .medium:
                    HStack(alignment: .top, spacing: 14) {
                        chats(s, 3).frame(maxWidth: .infinity, alignment: .topLeading)
                        rings(s, 46).frame(width: 116).frame(maxHeight: .infinity)
                    }
                case .large:
                    VStack(alignment: .leading, spacing: 14) {
                        chats(s, 5)
                        Spacer(minLength: 0)
                        VStack(spacing: 9) {
                            ForEach(s.usage.filter { !$0.limits.isEmpty }.prefix(4)) { u in
                                HStack(spacing: 14) {
                                    // The first is the one that runs out soonest, so the name says enough.
                                    ForEach(Array(u.limits.prefix(2).enumerated()), id: \.offset) { n, l in
                                        LimitRow(limit: Limit(name: n == 0 ? u.name : l.name, used: l.used, resets: l.resets), tint: u.agent.tint)
                                    }
                                    if u.limits.count == 1 { Color.clear.frame(maxWidth: .infinity, maxHeight: 1) }
                                }
                            }
                        }
                    }
                }
            } else {
                Text("Open AgentsAbove to get started").font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func headline(_ s: Status) -> some View {
        HStack(spacing: 5) {
            if !s.needsYou.isEmpty { Image(systemName: "hand.raised.fill").foregroundStyle(.orange) }
            Text(s.summary)
        }
        .font(.system(size: 14, weight: .semibold))
    }

    /// Up to four accounts, each by its fullest limit.
    private func rings(_ s: Status, _ side: CGFloat) -> some View {
        let all = Array(s.usage.filter { !$0.limits.isEmpty }.prefix(4))
        return Grid(horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: all.count, by: 2)), id: \.self) { i in
                GridRow {
                    ForEach(all[i..<min(i + 2, all.count)]) { u in
                        VStack(spacing: 1) {
                            Ring(agent: u.agent, used: u.tightest?.now(), size: side - 4, number: true)
                            Text(u.name).font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: side + 8)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func chats(_ s: Status, _ most: Int) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            headline(s)
            ForEach((s.needsYou + s.list(.working) + s.list(.done)).prefix(most)) { x in
                Link(destination: URL(string: "agentsabove://session/\(x.id)") ?? URL(string: "agentsabove://open")!) {
                    HStack(spacing: 8) {
                        Badge(agent: x.agent, size: 22)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(x.heading).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.primary).lineLimit(1)
                            Text(x.activity ?? x.phase.label).lineLimit(1).font(.system(size: 10, weight: x.phase.needsYou ? .semibold : .regular)).foregroundStyle(x.phase.needsYou ? Color.orange : .secondary)
                        }
                    }
                }
            }
        }
    }
}
