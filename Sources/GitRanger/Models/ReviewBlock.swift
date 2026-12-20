import Foundation

enum ReviewBlock {
    case line(String)
    case code(String)
    case patch(InboxPatch)
    case empty

    static func parse(_ text: String) -> [ReviewBlock] {
        var result: [ReviewBlock] = []
        var fence: String?
        var language = ""
        var code: [String] = []

        func finishCode() {
            let source = code.joined(separator: "\n")
            let unified = source.hasPrefix("diff --git ") ||
                (source.hasPrefix("--- ") && source.contains("\n+++ ") && source.contains("\n@@ "))
            if language == "diff" || language == "patch" || (language.isEmpty && unified) {
                result.append(contentsOf: InboxPatch.parse(source).map(ReviewBlock.patch))
            } else {
                result.append(.code(source))
            }
            code.removeAll()
            fence = nil
        }

        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let fence {
                if trimmed == fence {
                    finishCode()
                } else {
                    code.append(line)
                }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let marker = trimmed.prefix { $0 == trimmed.first }
                fence = String(marker)
                language = trimmed.dropFirst(marker.count).trimmingCharacters(in: .whitespaces).lowercased()
            } else if trimmed.isEmpty {
                result.append(.empty)
            } else {
                result.append(.line(trimmed))
            }
        }
        if !code.isEmpty { finishCode() }
        return result
    }
}
