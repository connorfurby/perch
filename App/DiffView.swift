import SwiftUI

struct DiffView: View {
    @ObservedObject var model: Model
    @ObservedObject var draft: Draft
    @State private var changes: Changes?
    @State private var selected: String?
    @State private var sessionStart = true
    @State private var failure = ""
    var base: String {
        if let t = model.flight.trees.first(where: { $0.path == draft.folder }) { return t.base }
        return model.baselines[draft.session?.id ?? ""] ?? "HEAD"
    }
    var body: some View {
        Surface(title: "Workspace changes", icon: "plusminus.square") {
            if let checkout = model.flight.trees.first(where: { $0.path == draft.folder }) {
                Button("Back to comparison") {
                    draft.select(checkout.origin)
                    draft.page = .race
                }
            }
            HStack {
                if base != "HEAD" { Toggle("Since first observed commit", isOn: $sessionStart) }
                Spacer()
                Button("Show all") { selected = nil }
                Button("Copy tracked patch") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(changes?.patch ?? "", forType: .string)
                }.disabled(changes == nil || changes?.clipped == true || selected != nil)
            }
            Text("Includes pre-existing edits and work by other agents. New files appear separately. Refreshes every four seconds.").font(
                .caption
            ).foregroundStyle(.secondary)
            if !failure.isEmpty { Text(failure).foregroundStyle(.orange) }
            if let changes {
                Text(changes.totals).font(.headline.monospacedDigit())
                ForEach(changes.files) { f in
                    HStack {
                        Button(f.file) { selected = selected == f.file ? nil : f.file }.buttonStyle(.plain).lineLimit(1).truncationMode(
                            .middle)
                        Spacer()
                        Text("+\(f.added)").foregroundStyle(.green)
                        Text("−\(f.removed)").foregroundStyle(.red)
                        Menu("Open") {
                            let url = URL(fileURLWithPath: changes.root).appendingPathComponent(f.file)
                            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            ForEach(["Cursor", "Visual Studio Code", "Xcode"], id: \.self) { name in
                                Button(name) {
                                    NSWorkspace.shared.open(
                                        [url], withApplicationAt: URL(fileURLWithPath: "/Applications/\(name).app"), configuration: .init())
                                }
                            }
                            Button("Copy patch") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(changes.patch, forType: .string)
                            }
                            .disabled(selected != f.file || changes.clipped)
                        }.fixedSize()
                    }.font(.body.monospaced())
                    if selected == f.file { patch(changes) }
                }
                if selected == nil && !changes.patch.isEmpty { patch(changes) }
            }
        }.task(id: [draft.folder, selected ?? "", sessionStart ? base : "HEAD"]) {
            changes = nil
            let repo = Repository(folder: draft.folder)
            let file = selected
            let rev = sessionStart ? base : "HEAD"
            while !Task.isCancelled {
                do {
                    let diff = try await Task.detached { try repo.changes(base: rev, file: file) }.value
                    guard !Task.isCancelled else { return }
                    failure = ""
                    changes = diff
                } catch {
                    guard !Task.isCancelled else { return }
                    failure = error.localizedDescription
                    changes = nil
                    if file != nil { selected = nil }
                }
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }
    @ViewBuilder func patch(_ diff: Changes) -> some View {
        if diff.clipped { Text("Preview truncated at 350 KB.").foregroundStyle(.orange) }
        ScrollView([.horizontal, .vertical]) {
            LazyVStack(alignment: .leading, spacing: 2) {
                let lines = diff.patch.components(separatedBy: "\n")
                ForEach(lines.indices, id: \.self) { i in
                    Text(verbatim: lines[i]).foregroundStyle(
                        lines[i].hasPrefix("+")
                            ? Color.green
                            : lines[i].hasPrefix("-") ? Color.red : lines[i].hasPrefix("@@") ? Color.cyan : Color.white.opacity(0.85))
                }
            }.font(.system(size: 12, design: .monospaced)).padding(12).textSelection(.enabled)
        }.frame(height: 320).background(Color(red: 0.08, green: 0.09, blue: 0.14), in: RoundedRectangle(cornerRadius: 10))
    }
}
