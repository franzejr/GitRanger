import Foundation

struct InboxPatch: Identifiable, Sendable {
    let id: Int
    let path: String
    let text: String

    var name: String { (path as NSString).lastPathComponent }
    var directory: String { (path as NSString).deletingLastPathComponent }

    static func parse(_ diff: String) -> [InboxPatch] {
        guard !diff.isEmpty else { return [] }
        let chunks = diff.components(separatedBy: "\ndiff --git ")
        return chunks.enumerated().map { index, chunk in
            let text = index == 0 ? chunk : "diff --git " + chunk
            let header = String(text.prefix { !$0.isNewline })
            let path = header.components(separatedBy: " b/").last ?? header
            return InboxPatch(id: index, path: header.hasPrefix("diff --git ") ? path : "Patch", text: text)
        }
    }
}

@MainActor
@Observable
final class InboxFileBrowser {
    private(set) var files: [InboxPatch] = []
    private(set) var visible: [InboxPatch] = []
    var query = "" {
        didSet {
            showFiles = true
            visible = query.isEmpty ? files : files.filter { $0.path.localizedCaseInsensitiveContains(query) }
            if let first = visible.first, position == nil { select(first.id) }
        }
    }
    var position: Int? { visible.firstIndex { $0.id == selectedID } }
    private(set) var ready = false
    private(set) var selectedID = 0
    private(set) var lines: [DiffLine]?
    var split = false
    var showFiles = true

    // Bound both the number of retained files and the total rows per review session.
    private var recent: [(id: Int, lines: [DiffLine])] = []
    private var indexing = false

    func prepare(_ diff: String) async {
        guard !ready, !indexing else { return }
        indexing = true
        defer { indexing = false }
        files = await Task.detached(priority: .userInitiated) { InboxPatch.parse(diff) }.value
        visible = files
        if let first = files.first, first.text.utf8.count <= 128_000 {
            let parsed = await Task.detached(priority: .userInitiated) {
                DiffParser.parse(first.text)
            }.value
            remember(parsed, for: first)
        }
        ready = true
    }

    func move(by offset: Int) {
        guard let position, visible.indices.contains(position + offset) else { return }
        select(visible[position + offset].id)
    }

    func select(_ id: Int) {
        guard files.indices.contains(id), id != selectedID else { return }
        selectedID = id
        lines = recent.first { $0.id == id }?.lines
    }

    func loadSelection() async {
        guard lines == nil, files.indices.contains(selectedID) else { return }
        let file = files[selectedID]
        let parsed = await Task.detached(priority: .userInitiated) {
            DiffParser.parse(file.text)
        }.value
        guard !Task.isCancelled, selectedID == file.id else { return }
        remember(parsed, for: file)
    }

    private func remember(_ parsed: [DiffLine], for file: InboxPatch) {
        lines = parsed
        guard parsed.count <= 10_000 else { return }
        recent.append((file.id, parsed))
        while recent.count > 8 || recent.reduce(0, { $0 + $1.lines.count }) > 10_000 {
            recent.removeFirst()
        }
    }
}
