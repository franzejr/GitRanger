import SwiftUI

@MainActor
struct ReviewScopeView: View {
    @Bindable var session: PRReviewViewModel
    @State private var summary: String?
    @State private var omitted: [String] = []

    private struct PreviewKey: Equatable {
        let source: ObjectIdentifier
        let includeGenerated: Bool
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let summary {
                Label("PR diff · " + summary, systemImage: "doc.text")
                if session.contextStatus == nil {
                    Text(AIServiceFactory.activeProvider().usesReviewCheckout
                         ? "Will try an isolated checkout of the PR commit." : "Diff only")
                }
            }
            if !omitted.isEmpty || session.includeGenerated {
                Toggle("Include generated files", isOn: $session.includeGenerated)
                    .disabled(session.activity != nil)
                if !omitted.isEmpty {
                    Text(omitted.prefix(4).joined(separator: ", ")).lineLimit(2)
                        .help(omitted.joined(separator: "\n"))
                }
            }
            if let status = session.contextStatus {
                Text(status).foregroundStyle(.primary)
            }
            if session.isCached || !session.agentCached.isEmpty || !session.customAgentCached.isEmpty {
                Text("Cached results may use an earlier scope. Run again to use the current input.")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .task(id: PreviewKey(source: ObjectIdentifier(session.files), includeGenerated: session.includeGenerated)) {
            await updateSummary()
        }
    }

    private func updateSummary() async {
        guard let diff = session.diff else { return }
        let include = session.includeGenerated
        let scope = await Task.detached { ReviewDiffScope(diff, includeGenerated: include) }.value
        guard !Task.isCancelled, session.includeGenerated == include else { return }
        summary = scope.summary
        omitted = scope.omitted
    }
}
