import SwiftUI

// MARK: - Markdown Rendering

@MainActor
extension PRReviewView {
    func markdownView(_ text: String) -> some View {
        ReviewMarkdown(text: text)
    }
}

struct ReviewMarkdown: View {
    let text: String

    var body: some View {
        let blocks = ReviewBlock.parse(text)
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .empty:
                    Spacer().frame(height: 4)
                case .patch(let file): ProposalPatchView(file: file)
                case .code(let code):
                    codeBlockView(code)
                case .line(let line):
                    markdownLine(line)
                }
            }
        }
        .textSelection(.enabled)
    }

    private func codeBlockView(_ code: String) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .textBackgroundColor).opacity(0.5))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(.quaternary)
        )
    }

    @ViewBuilder
    private func markdownLine(_ line: String) -> some View {
        if line.hasPrefix("# ") {
            Text(inlineMarkdown(String(line.dropFirst(2))))
                .font(.title2.bold())
                .padding(.top, 4)
        } else if line.hasPrefix("## ") {
            Text(inlineMarkdown(String(line.dropFirst(3))))
                .font(.title3.bold())
                .padding(.top, 4)
        } else if line.hasPrefix("#### ") {
            Text(inlineMarkdown(String(line.dropFirst(5))))
                .font(.subheadline.bold())
                .padding(.top, 6)
        } else if line.hasPrefix("### ") {
            Text(inlineMarkdown(String(line.dropFirst(4))))
                .font(.headline)
                .padding(.top, 2)
        } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
            HStack(alignment: .top, spacing: 6) {
                Text("\u{2022}")
                    .foregroundStyle(.secondary)
                Text(inlineMarkdown(String(line.dropFirst(2))))
                    .font(.body)
                    .lineSpacing(3)
            }
            .padding(.leading, 8)
        } else if line.match(#"^\d+\. "#) {
            numberedListItem(line)
        } else {
            Text(inlineMarkdown(line))
                .font(.body)
                .lineSpacing(3)
        }
    }

    private func numberedListItem(_ line: String) -> some View {
        let parts = line.split(separator: ".", maxSplits: 1)
        let number = parts.first.map(String.init) ?? ""
        let content = parts.count > 1
            ? String(parts[1]).trimmingCharacters(in: .whitespaces)
            : ""
        return HStack(alignment: .top, spacing: 6) {
            Text("\(number).")
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)
            Text(inlineMarkdown(content))
                .font(.body)
                .lineSpacing(3)
        }
        .padding(.leading, 4)
    }

    private func inlineMarkdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace
        )
        return (try? AttributedString(markdown: text, options: options))
            ?? AttributedString(text)
    }
}
