import SwiftUI

struct Identity: View {
    @ObservedObject var model: Model
    let session: Session
    @AppStorage("pixels") var pixels = false
    @Environment(\.accessibilityReduceMotion) var reduce
    static let colors: [String: Color] = ["Indigo": .indigo, "Mint": .mint, "Orange": .orange, "Pink": .pink, "Blue": .blue]
    var body: some View {
        let color = Self.colors[model.flight.colors[session.account] ?? ""] ?? session.agent.tint
        let used = model.room(session.account)
        ZStack {
            Circle().stroke(color.opacity(0.15), lineWidth: 2)
            Circle().trim(from: 0, to: max(0, min(1, used / 100))).stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if let a = model.flight.avatars[session.account], !a.isEmpty {
                Text(String(a.prefix(1))).font(.title3)
            } else if pixels {
                TimelineView(.animation(minimumInterval: 0.4, paused: reduce || session.phase != .working)) { time in
                    let step = Int(time.date.timeIntervalSince1970 * 2) % 2
                    Canvas { ctx, _ in
                        let grid = ["0011100", "0111110", "1101011", "1111111", "0111110", step == 0 ? "0100010" : "0010100"]
                        for (y, row) in grid.enumerated() {
                            for (x, c) in row.enumerated() where c == "1" {
                                ctx.fill(Path(CGRect(x: x * 3, y: y * 3, width: 3, height: 3)), with: .color(color))
                            }
                        }
                    }.frame(width: 21, height: 18)
                }
            } else {
                Badge(agent: session.agent, size: 22)
            }
        }.frame(width: 36, height: 36).help(session.agent.tool + " · " + session.place)
    }
}

struct Appearance: View {
    @ObservedObject var model: Model
    @AppStorage("streamer") var privacy = false
    @AppStorage("island") var island = false
    @AppStorage("display") var display = ""
    @AppStorage("dense") var dense = false
    @AppStorage("pixels") var pixels = false
    @AppStorage("menuIcon") var icon = ""
    var body: some View {
        Group {
            Surface(title: "Desktop", icon: "macwindow") {
                Toggle("Show floating card", isOn: $model.strip)
                Toggle("Agent Island · hover to expand", isOn: $island)
                Picker("Island display", selection: $display) {
                    Text("Main display").tag("")
                    ForEach(NSScreen.screens.indices, id: \.self) { i in Text(NSScreen.screens[i].localizedName).tag(String(i)) }
                }
                Picker("Menu bar", selection: $icon) {
                    Text("Usage ring").tag("")
                    Text("Bird").tag("bird.fill")
                    Text("Terminal").tag("terminal.fill")
                    Text("Activity").tag("waveform.path.ecg")
                }
                Toggle("Compact menu", isOn: $dense)
                Toggle("Animated pixel agents", isOn: $pixels)
                Toggle("Streamer mode", isOn: $privacy)
                Text("Hides details in AgentsAbove windows and new notifications. Widgets, Terminal and previous notifications remain visible.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Surface(title: "Agents", icon: "person.2") {
                ForEach(model.shown) { a in
                    HStack {
                        Identity(model: model, session: Session(id: a.id, agent: a.agent, account: a.id))
                        Text(a.name)
                        Spacer()
                        TextField(
                            "Avatar",
                            text: Binding(
                                get: { model.flight.avatars[a.id] ?? "" }, set: { model.flight.avatars[a.id] = String($0.prefix(1)) })
                        ).frame(width: 65)
                        Picker(
                            "Color", selection: Binding(get: { model.flight.colors[a.id] ?? "" }, set: { model.flight.colors[a.id] = $0 })
                        ) {
                            Text("Default").tag("")
                            ForEach(Identity.colors.keys.sorted(), id: \.self) { Text($0).tag($0) }
                        }.frame(width: 150)
                    }
                }
                Divider()
                ForEach(Agent.allCases, id: \.self) { agent in
                    Picker(
                        agent.tool + " completion sound",
                        selection: Binding(
                            get: { model.flight.chimes[agent.rawValue] ?? "" },
                            set: {
                                model.flight.chimes[agent.rawValue] = $0
                                if !$0.isEmpty { NSSound(named: NSSound.Name($0))?.play() }
                            })
                    ) {
                        Text("Silent").tag("")
                        ForEach(["Glass", "Pop", "Ping", "Purr", "Tink"], id: \.self) { Text($0).tag($0) }
                    }
                }
            }
        }
        .onChange(of: island) { _, on in
            if on { model.strip = true }
            model.changed()
        }
        .onChange(of: display) { model.changed() }
        .onChange(of: icon) { model.changed() }
        .onChange(of: privacy) { model.changed() }
    }
}
