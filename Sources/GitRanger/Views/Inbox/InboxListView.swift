import SwiftUI

@MainActor
struct InboxListView: View {
    @Bindable var model: InboxViewModel
    let repo: Repo
    let sessions: PRReviewSessionStore
    @FocusState private var focused: Bool
    @State private var refreshID = UUID()
    @State private var accounts: [String] = []
    @State private var group: InboxGroup?
    @State private var reviewFilter = InboxReviewFilter.all

    private var rows: [InboxItem] {
        model.visible.filter { (group == nil || $0.group == group) && reviewFilter.matches($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if reviewFilter != .all {
                Button {
                    reviewFilter = .all
                } label: {
                    Label(reviewFilter.rawValue, systemImage: "xmark.circle")
                }.controlSize(.small).padding(.bottom, 8)
            }
            if !model.errors.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.errors, id: \.self) { error in
                        Label(error, systemImage: "exclamationmark.triangle")
                            .lineLimit(3).help(error)
                    }
                    Button("Retry") { refreshID = UUID() }
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(GRTheme.warning.opacity(0.12))
            }
            if rows.isEmpty {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                queue
            }
            footer
        }
        .task { accounts = await GitHubService.shared.listAccounts() }
        .task(id: refreshID) { await model.refresh(repo: repo) }
    }

    private var controls: some View {
        HStack {
            let done = model.items.filter(model.isDone).count
            Picker("Status", selection: $model.showDone) {
                Text("Pending \(model.items.count - done)").tag(false)
                Text("Done \(done)").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented)
            GitHubAccountMenu(repo: repo, accounts: accounts).menuIndicator(.hidden).fixedSize()
            Menu {
                Picker("Show", selection: $group) {
                    Text("All groups").tag(InboxGroup?.none)
                    ForEach(InboxGroup.allCases, id: \.self) { section in
                        Text(section.rawValue).tag(Optional(section))
                    }
                }
                Divider()
                Picker("Review status", selection: $reviewFilter) {
                    ForEach(InboxReviewFilter.allCases, id: \.self) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
            } label: {
                Label("Filter", systemImage: group == nil && reviewFilter == .all ? "line.3.horizontal.decrease.circle"
                      : "line.3.horizontal.decrease.circle.fill")
            }
            .menuIndicator(.hidden).fixedSize()
            .onChange(of: reviewFilter) { _, _ in model.select(nil) }
            .onChange(of: group) { _, _ in model.select(nil) }
            if model.loading {
                ProgressView().controlSize(.small).accessibilityLabel("Refreshing inbox")
            } else {
                Button("Refresh", systemImage: "arrow.clockwise") { refreshID = UUID() }
                    .keyboardShortcut("r").help("Refresh inbox (⌘R)")
            }
        }
        .labelStyle(.iconOnly)
        .controlSize(.small)
        .padding(12)
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.loading {
            ProgressView("Checking GitHub…")
        } else if !model.errors.isEmpty {
            ContentUnavailableView("Inbox Incomplete", systemImage: "wifi.exclamationmark")
        } else if group != nil || reviewFilter != .all {
            ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease.circle",
                                   description: Text(group?.rawValue ?? reviewFilter.rawValue))
            Button("Clear filters") {
                group = nil
                reviewFilter = .all
            }
        } else if model.showDone {
            ContentUnavailableView("Nothing Completed", systemImage: "checkmark.circle",
                                   description: Text("Items you finish on this Mac appear here while open."))
        } else {
            ContentUnavailableView("All Caught Up", systemImage: "tray",
                                   description: Text("New activity brings completed items back here."))
        }
    }

    private var queue: some View {
        let visible = rows
        let selection = Binding<String?>(
            get: { model.selection?.id },
            set: { id in model.select(visible.first { $0.id == id }) }
        )
        return ScrollViewReader { proxy in
            List(selection: selection) {
                ForEach(InboxGroup.allCases, id: \.self) { section in
                    let matches = visible.filter { $0.group == section }
                    if !matches.isEmpty {
                        Section("\(section.rawValue) · \(matches.count)") {
                            ForEach(matches) { item in
                                row(item).tag(item.id).id(item.id)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(keys: ["j", "k"]) { event in
                guard event.modifiers.isEmpty else { return .ignored }
                let step = event.key == "j" ? 1 : -1
                let index = visible.firstIndex { $0.id == model.selection?.id }
                let next = index.map { $0 + step } ?? (step == 1 ? 0 : visible.count - 1)
                guard visible.indices.contains(next) else { return .handled }
                model.select(visible[next])
                proxy.scrollTo(visible[next].id)
                return .handled
            }
        }
    }

    private func row(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label("#\(item.number)", systemImage: item.pr == nil ? "circle.dotted" : "arrow.triangle.pull")
                    .font(.system(.caption, design: .monospaced))
                Text("@\(item.author)").lineLimit(1)
                Spacer()
                Text(item.version.updated, style: .relative)
            }
            .foregroundStyle(.secondary)
            Text(item.title).font(.body.weight(.medium)).lineLimit(2)
            HStack(spacing: 8) {
                if let change = model.change(item) {
                    Text(change).bold().padding(.horizontal, 6).padding(.vertical, 2)
                        .background(GRTheme.accent.opacity(0.24), in: Capsule())
                }
                if let pr = item.pr {
                    reviewStatus(pr)
                }
                switch model.answers[item.id] {
                case .waiting: Text("Asking AI…")
                case .result: Text("AI response")
                case .failed: Text("AI error")
                case nil: EmptyView()
                }
            }
        }
        .font(.caption)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .contextMenu {
            Button(model.showDone ? "Move to Pending" : "Mark Done") { model.move(item) }
        }
    }

    @ViewBuilder
    private func reviewStatus(_ pr: PullRequest) -> some View {
        if pr.isDraft { Text("Draft") }
        if pr.hasChangesRequested { Text("Changes requested") }
        if pr.isApproved { Text("Approved") }
        let key = PRReviewSessionKey(repoURL: repo.url, pullRequest: pr, account: repo.ghAccount)
        let session = sessions.sessions[key]
        if let activity = session?.activity {
            Text(activity == .reviewing ? "Reviewing…" : "Loading…")
        } else if session?.hasSubAgentResults == true || session?.review != nil {
            Text("Review ready")
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if let move = model.lastMove {
                HStack {
                    Text("#\(move.item.number) moved to \(move.completed ? "Done" : "Pending")")
                    Spacer()
                    Button("Undo") {
                        group = nil
                        reviewFilter = .all
                        model.undo()
                    }.keyboardShortcut("z")
                }
            }
            HStack {
                Text("J / K  Navigate")
                Spacer()
                Text("Up to \(GitHubService.prPageSize) open per group")
            }
            .foregroundStyle(.secondary)
        }
        .font(.caption)
        .padding(12)
    }
}
