import SwiftUI
import WidgetKit

/// Colours and small pieces the app and the desktop widget share.
extension Agent {
    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.87, green: 0.47, blue: 0.33)
        case .codex: return Color(red: 0.08, green: 0.67, blue: 0.53)
        // Grok's own colours are black and white.
        case .grok: return Color.primary.opacity(0.8)
        }
    }
    /// The logo's own colour, and the tile behind it, as on each company's app icon.
    var ink: Color { self == .codex ? .black : .white }
    var tile: Color { self == .claude ? Color(red: 0.851, green: 0.467, blue: 0.341) : self == .codex ? .white : .black }
}

extension Color {
    /// A soft fill that still shows on glass, where faint black or white disappears.
    static func wash(_ amount: Double) -> Color { .gray.opacity(amount) }
}

func level(_ used: Double, _ tint: Color) -> Color { used >= 90 ? .red : used >= 75 ? .orange : tint }

/// The tool's logo on a tile, like its app icon.
struct Badge: View {
    @Environment(\.widgetRenderingMode) private var mode
    var agent: Agent
    var size: CGFloat = 26
    var body: some View {
        let flat = mode != .fullColor, shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        Logo(agent: agent).fill(flat ? Color.primary : agent.ink)
            .frame(width: size * 0.64, height: size * 0.64)
            .frame(width: size, height: size)
            .background { shape.fill(flat ? Color.primary.opacity(0.2) : agent.tile) }
            // So a white tile shows on white and a black one on black.
            .overlay { if !flat { shape.strokeBorder(Color.gray.opacity(0.35), lineWidth: 0.5) } }
            .accessibilityElement()
            .accessibilityLabel(agent.tool)
    }
}

/// A gauge around the agent's mark, like the battery widget.
struct Ring: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetRenderingMode) private var mode
    var agent: Agent
    var used: Double?
    var size: CGFloat = 46
    /// The number in the middle instead of the mark, for when a name sits below.
    var number = false
    var body: some View {
        let u = min(100, max(0, used ?? 0))
        ZStack {
            Circle().stroke(Color.wash(0.28), lineWidth: size * 0.11)
            if u > 0 {
                Circle().trim(from: 0, to: max(0.02, u / 100))
                    .stroke(level(u, agent.tint).gradient, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            if number { Text("\(Int(u.rounded()))").font(.system(size: size * 0.34, weight: .bold, design: .rounded)).monospacedDigit() }
            else { Logo(agent: agent)
                // Plain black or white: glass fades the system's own text colour.
                .fill(mode != .fullColor ? Color.primary : agent == .claude ? agent.tile : scheme == .dark ? .white : .black)
                .frame(width: size * 0.44, height: size * 0.44) }
        }
        .padding(size * 0.055)
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel("\(agent.name), \(Int(u)) percent used")
    }
}

struct Bar: View {
    var limit: Limit
    var tint: Color
    var body: some View {
        let used = min(100, max(0, limit.now()))
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.wash(0.28))
                Capsule().fill(level(used, tint).gradient).frame(width: used == 0 ? 0 : max(5, g.size.width * used / 100))
            }
        }
        .frame(height: 5)
    }
}

struct LimitRow: View {
    var limit: Limit
    var tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(limit.name).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("\(Int(limit.now().rounded()))%").fontWeight(.semibold).monospacedDigit().fixedSize()
                if let r = limit.resets, r > Date() {
                    Text(short(r.timeIntervalSinceNow)).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
            .font(.system(size: 11))
            .lineLimit(1)
            Bar(limit: limit, tint: tint)
        }
        .accessibilityElement()
        .accessibilityLabel("\(limit.name), \(Int(limit.now())) percent used")
    }
}
