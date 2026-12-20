import SwiftUI

struct ProposalPatchView: View {
    let file: InboxPatch
    @State private var expanded = false
    @State private var lines: [DiffLine] = []
    @State private var additions = 0
    @State private var deletions = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .foregroundStyle(.secondary).frame(width: 12)
                        Text(verbatim: file.path)
                            .font(.system(.body, design: .monospaced).weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Text("+\(additions)").foregroundStyle(.green)
                        Text("−\(deletions)").foregroundStyle(.red)
                    }
                    .monospacedDigit()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .help(file.path)
                ProposalCopyButton(text: file.text, title: "Copy patch")
            }
            .padding(12)
            if expanded {
                DiffRows(lines: lines, presentation: .inline, axes: [])
            }
        }
        .grCard()
        .task(id: file.text) {
            let source = file.text
            let parsed = await Task.detached { DiffParser.parse(source) }.value
            guard !Task.isCancelled else { return }
            lines = parsed
            additions = parsed.filter { $0.kind == .addition }.count
            deletions = parsed.filter { $0.kind == .deletion }.count
        }
    }
}

struct ProposalCopyButton: View {
    let text: String
    let title: String
    @State private var copied = false

    var body: some View {
        Button(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            copied = NSPasteboard.general.setString(text, forType: .string)
        }
        .controlSize(.small)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
