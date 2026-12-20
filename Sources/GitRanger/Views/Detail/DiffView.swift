import SwiftUI

enum DiffPresentation {
    case inline
    case split
}

struct DiffView: View {
    let diff: String
    let contentID: String
    var presentation: DiffPresentation = .inline
    @State private var lines: [DiffLine] = []

    var body: some View {
        DiffRows(lines: lines, presentation: presentation)
            // contentID is deliberately small and stable. Using the complete diff
            // as a task identity would make SwiftUI hash megabytes of text during
            // every unrelated view update.
            .task(id: contentID) {
                lines = []
                let source = diff
                let parsed = await Task.detached(priority: .userInitiated) {
                    DiffParser.parse(source)
                }.value
                guard !Task.isCancelled else { return }
                lines = parsed
            }
    }
}

struct DiffRows: View {
    let lines: [DiffLine]
    let presentation: DiffPresentation
    var axes: Axis.Set = .horizontal
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Group {
            if axes.isEmpty {
                rows
            } else {
                ScrollView(axes, showsIndicators: true) { rows }
            }
        }
        .background(GRTheme.code(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .stroke(GRTheme.line(colorScheme), lineWidth: 1)
        }
        .textSelection(.enabled)
    }

    private var rows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(lines.indices, id: \.self) { index in
                let line = lines[index]
                if presentation == .split,
                   line.kind != .hunk,
                   line.kind != .metadata {
                    splitRow(line)
                } else {
                    inlineRow(line)
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func inlineRow(_ line: DiffLine) -> some View {
        cell(line, number: line.inlineNumber, visible: true, minimumWidth: presentation == .split ? 1_000 : 620)
    }

    private func splitRow(_ line: DiffLine) -> some View {
        HStack(alignment: .top, spacing: 0) {
            cell(line, number: line.oldNumber, visible: line.isVisible(on: .old), minimumWidth: 430)
            Divider()
            cell(line, number: line.newNumber, visible: line.isVisible(on: .new), minimumWidth: 430)
        }
    }

    private func cell(_ line: DiffLine, number: String?, visible: Bool, minimumWidth: CGFloat) -> some View {
        let wrap = !axes.contains(.horizontal)
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(visible ? number ?? "" : "")
                .foregroundStyle(GRTheme.mutedSecondary(colorScheme))
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, 10)
            Text(visible ? line.sign : "")
                .frame(width: 14, alignment: .leading)
            Text(verbatim: visible ? line.text : "")
                .fixedSize(horizontal: !wrap, vertical: true)
                .frame(minWidth: wrap ? 0 : minimumWidth, maxWidth: wrap ? .infinity : nil, alignment: .leading)
                .padding(.trailing, 12)
        }
        .font(.system(size: wrap ? 12 : 10.5, design: .monospaced))
        .foregroundStyle(foreground(for: line.kind))
        .frame(minHeight: 18, alignment: .topLeading)
        .padding(.vertical, wrap ? 1 : 0)
        .background(visible ? background(for: line.kind) : .clear)
    }

    private func foreground(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .hunk: GRTheme.link(colorScheme)
        case .addition, .deletion, .context:
            if colorScheme == .dark {
                Color(red: 0.812, green: 0.820, blue: 0.847)
            } else {
                Color(red: 0.165, green: 0.169, blue: 0.192)
            }
        case .metadata: GRTheme.muted(colorScheme)
        }
    }

    private func background(for kind: DiffLine.Kind) -> Color {
        switch kind {
        case .addition:
            GRTheme.success.opacity(colorScheme == .dark ? 0.13 : 0.18)
        case .deletion:
            GRTheme.danger.opacity(colorScheme == .dark ? 0.15 : 0.18)
        case .hunk:
            GRTheme.link(colorScheme).opacity(colorScheme == .dark ? 0.12 : 0.10)
        case .context, .metadata:
            .clear
        }
    }
}

private enum DiffSide: Sendable {
    case old
    case new
}

struct DiffLine: Sendable {
    enum Kind: Sendable {
        case addition
        case deletion
        case hunk
        case context
        case metadata
    }

    let oldNumber: String?
    let newNumber: String?
    let sign: String
    let text: String
    let kind: Kind

    var inlineNumber: String? {
        kind == .deletion ? oldNumber : newNumber
    }

    fileprivate func isVisible(on side: DiffSide) -> Bool {
        switch kind {
        case .addition:
            side == .new
        case .deletion:
            side == .old
        case .context:
            true
        case .hunk, .metadata:
            false
        }
    }
}

enum DiffParser {
    static func parse(_ diff: String) -> [DiffLine] {
        var oldLine: Int?
        var newLine: Int?

        return diff.components(separatedBy: "\n").map { raw in
            parseLine(raw, oldLine: &oldLine, newLine: &newLine)
        }
    }

    private static func parseLine(
        _ raw: String,
        oldLine: inout Int?,
        newLine: inout Int?
    ) -> DiffLine {
        if raw.hasPrefix("@@") {
            let starts = hunkStarts(raw)
            oldLine = starts.old
            newLine = starts.new
            return line(raw, kind: .hunk)
        }
        if raw.hasPrefix("+") && !raw.hasPrefix("+++") {
            return addition(raw, newLine: &newLine)
        }
        if raw.hasPrefix("-") && !raw.hasPrefix("---") {
            return deletion(raw, oldLine: &oldLine)
        }
        if raw.hasPrefix(" ") {
            return context(raw, oldLine: &oldLine, newLine: &newLine)
        }
        return line(raw, kind: .metadata)
    }

    private static func addition(_ raw: String, newLine: inout Int?) -> DiffLine {
        let number = newLine.map(String.init)
        newLine = newLine.map { $0 + 1 }
        return line(String(raw.dropFirst()), newNumber: number, sign: "+", kind: .addition)
    }

    private static func deletion(_ raw: String, oldLine: inout Int?) -> DiffLine {
        let number = oldLine.map(String.init)
        oldLine = oldLine.map { $0 + 1 }
        return line(String(raw.dropFirst()), oldNumber: number, sign: "−", kind: .deletion)
    }

    private static func context(
        _ raw: String,
        oldLine: inout Int?,
        newLine: inout Int?
    ) -> DiffLine {
        let line = line(
            String(raw.dropFirst()),
            oldNumber: oldLine.map(String.init),
            newNumber: newLine.map(String.init),
            kind: .context
        )
        oldLine = oldLine.map { $0 + 1 }
        newLine = newLine.map { $0 + 1 }
        return line
    }

    private static func line(
        _ text: String,
        oldNumber: String? = nil,
        newNumber: String? = nil,
        sign: String = "",
        kind: DiffLine.Kind
    ) -> DiffLine {
        DiffLine(
            oldNumber: oldNumber,
            newNumber: newNumber,
            sign: sign,
            text: text,
            kind: kind
        )
    }

    private static func hunkStarts(_ line: String) -> (old: Int?, new: Int?) {
        let parts = line.split(separator: " ")
        guard parts.count >= 3 else { return (nil, nil) }
        return (
            parseStart(parts[1].dropFirst()),
            parseStart(parts[2].dropFirst())
        )
    }

    private static func parseStart(_ token: Substring) -> Int? {
        Int(token.split(separator: ",").first ?? token)
    }
}
