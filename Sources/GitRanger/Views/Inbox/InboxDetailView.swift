import SwiftUI

@MainActor
struct InboxDetailView: View {
    let model: InboxViewModel
    let item: InboxItem
    let repo: Repo
    let review: PRReviewViewModel?
    private enum Pane { case overview, files, solution }
    @State private var pane = Pane.overview

    private var session: PRReviewViewModel? {
        guard let pr = item.pr, review?.selectedPR?.number == pr.number,
              review?.selectedPR?.headRefOid == pr.headRefOid else { return nil }
        return review
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Detail", selection: $pane) {
                    Text(item.pr == nil ? "Issue" : "Review").tag(Pane.overview)
                    if item.pr != nil { Text("Files & Diff").tag(Pane.files) }
                    Text("AI Fix").tag(Pane.solution)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button(model.isDone(item) ? "Reopen" : "Done", systemImage: "checkmark.circle") {
                    model.move(item)
                }
                .keyboardShortcut(.return, modifiers: .command)
                .help("Move between Pending and Done on this Mac (⌘Return)")
            }
            .padding(12)
            HStack(spacing: 8) {
                Text("#\(item.number)").monospacedDigit()
                if let change = model.selectedChange {
                    Label(change, systemImage: "sparkle").bold()
                }
                Spacer()
                if pane != .overview {
                    Button(item.pr == nil ? "⌘1 Issue" : "⌘1 Review") { pane = .overview }.keyboardShortcut("1")
                }
                if item.pr != nil && pane != .files {
                    Button("⌘D Diff") { pane = .files }.keyboardShortcut("d")
                }
                if pane != .solution {
                    Button("⌘⇧P AI Fix") { pane = .solution }.keyboardShortcut("p", modifiers: [.command, .shift])
                }
                Text("⌘↩ Status")
            }
            .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.bottom, 10)
            Divider()
            Group {
                if pane == .solution {
                    solution
                } else if let issue = item.issueData {
                    issueDetail(issue)
                } else if let session {
                    Group {
                        if pane == .files, session.diff != nil {
                            InboxFilesView(browser: session.files)
                        } else {
                            PRReviewView(viewModel: session, repo: repo, showInlineDiff: false)
                        }
                    }
                    .task(id: ObjectIdentifier(session.files)) {
                        if let diff = session.diff { await session.files.prepare(diff) }
                    }
                } else {
                    ProgressView("Opening review…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func issueDetail(_ issue: InboxIssue) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(issue.title).font(.title2.bold())
                HStack {
                    Text("@\(item.author) · Updated \(issue.updatedAt.formatted())")
                    Spacer()
                    Link("Open on GitHub", destination: issue.url)
                }.foregroundStyle(.secondary)
                Divider()
                Text(verbatim: issue.body.flatMap { $0.isEmpty ? nil : $0 } ?? "No description provided.")
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
    }

    private var findings: String {
        guard let session else { return "" }
        let general = [session.review, session.secondReview].compactMap { $0 }
        let builtIn = session.agentReviews.values.sorted()
        return (general + builtIn + session.customAgentReviews.values.sorted()).joined(separator: "\n")
    }

    private var solution: some View {
        let provider = AIServiceFactory.activeProvider()
        return GeometryReader { viewport in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title).font(.title2.bold())
                    if case .result(let text) = model.answers[item.id] {
                        HStack {
                            Label("Proposal only · No changes applied", systemImage: "doc.text")
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            ProposalCopyButton(text: text, title: "Copy proposal")
                        }
                        Divider()
                        ReviewMarkdown(text: text)
                        Divider()
                        DisclosureGroup("Context & retry") {
                            requestControls(provider)
                                .padding(.top, 8)
                        }
                    } else {
                        requestControls(provider)
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .topLeading)
            }
        }
    }

    @ViewBuilder
    private func requestControls(_ provider: any AIServiceProtocol) -> some View {
        Text("Ask \(provider.displayName) for a proposed patch and tests. Sends item details, "
             + "diff and review excerpts. CLI providers may read the checkout per settings. "
             + "No changes are applied or posted.")
            .foregroundStyle(.secondary)
        if let session {
            ReviewScopeView(session: session)
        }
        if item.pr != nil && session?.diff == nil {
            Text("Open Review to load or retry the diff before asking.")
        } else if case .waiting = model.answers[item.id] {
            Spacer(minLength: 0)
            ProgressView("Waiting for guidance…")
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        } else {
            Button(model.answers[item.id] == nil ? "Propose a fix with AI" : "Ask again") {
                requestFix(using: provider)
            }.buttonStyle(.borderedProminent)
        }
        if case .failed(let error) = model.answers[item.id] {
            Label(error, systemImage: "exclamationmark.triangle")
        }
    }

    private func requestFix(using provider: any AIServiceProtocol) {
        let session = session
        let findings = findings
        let name = repo.name
        let detail = session?.prDetail
        let path = URL(fileURLWithPath: repo.localPath)
        Task {
            await model.ask(item) {
                if let pr = item.pr {
                    guard let session, let diff = session.diff else {
                        throw AIError.invalidResponse("The PR diff is unavailable. Reload the review and try again.")
                    }
                    return try await session.runReview(repo: repo, pr: pr, diff: diff, provider: provider) { part in
                        item.resolutionPrompt(repository: name, detail: detail, diff: part, findings: findings)
                    }
                }
                let prompt = item.resolutionPrompt(repository: name, detail: nil, diff: nil, findings: "")
                return try await provider.generate(prompt: prompt, repoPath: path)
            }
        }
    }
}
