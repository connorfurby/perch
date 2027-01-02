import Charts
import SwiftUI

struct Insights: View {
    @ObservedObject var model: Model
    @State var account = ""
    var days: [String] {
        (0..<56).reversed().compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: Date()).map { Book.day($0) } }
    }
    func minutes(_ keys: ArraySlice<String>) -> Double {
        keys.reduce(0.0) { $0 + (model.book.days[$1]?.total ?? 0) }
    }
    var recap: String {
        let week = days.suffix(7)
        let chats = Set(week.flatMap { model.book.days[$0]?.chats ?? [] })
        let projects = Set(week.flatMap { model.book.days[$0]?.projects.keys.map { $0 } ?? [] })
        return
            "AgentsAbove · Last 7 days\n\(worked(minutes(week))) of agent time across \(chats.count) chats and \(projects.count) projects.\nPrevious 7 days · \(worked(minutes(days.dropLast(7).suffix(7))))"
    }
    var usage: Usage? { model.status.usage.first { $0.account == account } ?? model.status.usage.first }
    var history: [Reading] {
        model.flight.history.filter { $0.account == usage?.account && $0.date > Date().addingTimeInterval(-14 * 86400) }
    }
    var estimates: [String: Double] {
        var result = [String: Double]()
        for (window, list) in Dictionary(grouping: history, by: \.window) {
            for (prev, next) in zip(list, list.dropFirst())
            where next.reset == prev.reset && next.percent > prev.percent && !next.projects.isEmpty {
                for p in next.projects {
                    let key = "\(model.book.projects[p]?.name ?? p) · \(window)"
                    result[key, default: 0] += (next.percent - prev.percent) / Double(next.projects.count)
                }
            }
        }
        return result
    }
    private func dayTile(_ day: String) -> some View {
        let total: Double = model.book.days[day]?.total ?? 0
        let intensity: Double = 0.07 + Swift.min(0.93, total / 360.0)
        let label: String = day + " · " + worked(total)
        return RoundedRectangle(cornerRadius: 5)
            .fill(Color.teal.opacity(intensity))
            .frame(height: 22)
            .help(Text(label))
            .accessibilityLabel(Text(label))
    }

    var body: some View {
        Group {
            heatmap
            planHistory
            breakdown
        }
    }

    private var heatmap: some View {
        Surface(title: "Eight weeks of agent time", icon: "calendar") {
            let keys = days
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 14), spacing: 5) {
                ForEach(keys, id: \.self) { day in
                    dayTile(day)
                }
            }
            HStack {
                Text(recap).fixedSize(horizontal: false, vertical: true)
                Spacer()
                ShareLink(item: recap) { Label("Share recap", systemImage: "square.and.arrow.up") }
            }
        }
    }

    private var planHistory: some View {
        Surface(title: "Plan history · 14 days", icon: "chart.xyaxis.line") {
            if let u = usage {
                Picker("Account", selection: Binding(get: { u.account }, set: { account = $0 })) {
                    ForEach(model.status.usage) { item in Text(item.name).tag(item.account) }
                }
                if history.count > 1 {
                    Chart(history, id: \.self) { r in
                        LineMark(x: .value("Time", r.date), y: .value("Used", r.percent))
                            .foregroundStyle(by: .value("Limit", r.window))
                    }.chartYScale(domain: 0...100).frame(height: 180)
                } else {
                    Text("History builds with each successful refresh.").foregroundStyle(.secondary)
                }
                ForEach(u.limits) { limit in
                    HStack {
                        Text(limit.name)
                        ProgressView(value: min(100, max(0, limit.now())), total: 100)
                        Text("\(Int(limit.now()))%").monospacedDigit()
                        if let date = limit.runsOut() {
                            Text("May run out in " + short(date.timeIntervalSinceNow)).foregroundStyle(.orange)
                        } else if limit.now() >= 99.5 {
                            Text("At limit").foregroundStyle(.orange)
                        } else {
                            Text("Within pace").foregroundStyle(.secondary)
                        }
                    }
                }
                let peaks = history.filter { $0.percent >= 98 }
                let full = Set(peaks.compactMap(\.reset)).count
                if full > 1 {
                    Text("Near capacity in \(full) windows. Consider moving tasks to a less busy plan.").foregroundStyle(.orange)
                } else if let first = history.first, first.date.timeIntervalSinceNow < -604800, history.allSatisfy({ $0.percent < 25 })
                {
                    Text("Observed usage stayed below 25%. Review whether you need this subscription.")
                }
            } else {
                Text("Connect an account to begin recording usage.")
            }
        }
    }

    private var breakdown: some View {
        Surface(title: "Estimated project usage", icon: "folder") {
            Text(
                "Percentage points split between projects active at each sample. Idle intervals and reset boundaries are excluded. This is an estimate, not billing data."
            ).font(.caption).foregroundStyle(.secondary)
            let rows = estimates
            ForEach(rows.keys.sorted(), id: \.self) { key in
                HStack {
                    Text(key)
                    Spacer()
                    Text(String(format: "%.1f points", rows[key] ?? 0)).monospacedDigit()
                }
            }
            if rows.isEmpty { Text("Waiting for usage changes during a session.").foregroundStyle(.secondary) }
        }
    }
}
