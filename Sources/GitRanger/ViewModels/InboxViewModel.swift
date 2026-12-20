import Foundation

@MainActor
@Observable
final class InboxViewModel {
    struct Mark: Codable {
        var seen: InboxItem.Version?
        var done: InboxItem.Version?
    }

    struct Transition {
        let item: InboxItem
        let previous: Mark?
        let completed: Bool
    }

    enum Answer {
        case waiting
        case result(String)
        case failed(String)
    }

    private let defaults: UserDefaults
    private var storageKey = ""
    private var marks: [String: Mark] = [:]
    private var requestID = UUID()
    private(set) var items: [InboxItem] = []
    private(set) var selection: InboxItem?
    private(set) var selectedChange: String?
    private(set) var lastMove: Transition?
    private(set) var answers: [String: Answer] = [:]
    private(set) var loading = false
    private(set) var errors: [String] = []
    var showDone = false {
        didSet { if oldValue != showDone { select(nil) } }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var visible: [InboxItem] { items.filter { isDone($0) == showDone } }

    func isDone(_ item: InboxItem) -> Bool { marks[item.id]?.done == item.version }

    func change(_ item: InboxItem) -> String? { item.change(since: marks[item.id]?.seen) }

    func select(_ item: InboxItem?) {
        selection = item
        selectedChange = item.flatMap(change)
        guard let item, selectedChange != nil else { return }
        marks[item.id, default: Mark()].seen = item.version
        save()
    }

    func move(_ item: InboxItem) {
        let completed = !isDone(item)
        lastMove = Transition(item: item, previous: marks[item.id], completed: completed)
        marks[item.id] = Mark(seen: item.version, done: completed ? item.version : nil)
        save()
        if selection?.id == item.id { select(nil) }
    }

    func undo() {
        guard let lastMove else { return }
        marks[lastMove.item.id] = lastMove.previous
        save()
        self.lastMove = nil
        showDone = !lastMove.completed
    }

    private func save() {
        if let data = try? JSONEncoder().encode(marks) {
            defaults.set(data, forKey: storageKey)
        }
    }

    func refresh(repo: Repo) async {
        let id = UUID()
        requestID = id
        loading = true
        errors = []
        defer { if id == requestID { loading = false } }
        let service = GitHubService.shared
        let url = repo.url
        let account = repo.ghAccount
        guard let slug = service.extractRepoSlug(url: url) else {
            errors = ["Inbox requires a GitHub repository."]
            return
        }
        let available = await service.isAvailable()
        guard id == requestID, !Task.isCancelled else { return }
        guard available else {
            errors = [GitHubError.ghNotInstalled.localizedDescription]
            return
        }
        let user = await service.currentUser(account: account)
        guard id == requestID, !Task.isCancelled else { return }
        guard let user, account == nil || user.lowercased() == GitHubToken.login(for: account)?.lowercased() else {
            errors = ["Check your connection and GitHub authentication in Settings → Accounts."]
            return
        }
        configure(repository: slug, user: user)
        await fetch { group in
            try await service.inboxItems(group: group, repoURL: url, account: account)
        }
        guard id == requestID, !Task.isCancelled else { return }
        let requests = items.filter { !isDone($0) }.compactMap(\.pr).prefix(3).map {
            PRContentRequest(repoURL: url, prNumber: $0.number, headSHA: $0.headRefOid,
                             githubAccount: account, gitlabHost: repo.glHost)
        }
        await PRContentLoader.shared.prefetch(requests)
    }

    func configure(repository: String, user: String) {
        let key = "Inbox.v1.\(repository.lowercased()).\(user.lowercased())"
        guard storageKey != key else { return }
        storageKey = key
        retainedVersion = [:]
        marks = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([String: Mark].self, from: $0)
        } ?? [:]
        items = []
        answers = [:]
        lastMove = nil
        select(nil)
        showDone = false
    }

    func fetch(_ load: @escaping @Sendable (InboxGroup) async throws -> [InboxItem]) async {
        let id = requestID
        await withTaskGroup(of: (InboxGroup, Result<[InboxItem], Error>).self) { group in
            for section in InboxGroup.allCases {
                group.addTask {
                    do {
                        return (section, .success(try await load(section)))
                    } catch {
                        return (section, .failure(error))
                    }
                }
            }
            var sections = Dictionary(grouping: items, by: \.group)
            for await (section, result) in group {
                guard id == requestID, !Task.isCancelled else { return }
                switch result {
                case .success(let loaded):
                    sections[section] = loaded
                case .failure(let error):
                    let cached = sections[section] == nil ? "" : " (cached)"
                    errors.append("\(section.rawValue)\(cached): \(error.localizedDescription)")
                }
            }
            guard id == requestID, !Task.isCancelled else { return }
            apply(sections)
        }
    }

    private func apply(_ sections: [InboxGroup: [InboxItem]]) {
        var ids = Set<String>()
        let ordered = InboxGroup.allCases.flatMap { section in
            (sections[section] ?? []).sorted {
                if $0.version.updated != $1.version.updated { return $0.version.updated > $1.version.updated }
                return $0.number > $1.number
            }
        }
        items = ordered.filter { ids.insert($0.id).inserted }
        let versions = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.version) })
        if let selection, versions[selection.id] != selection.version { select(nil) }
        if let lastMove, versions[lastMove.item.id] != lastMove.item.version { self.lastMove = nil }
        answers = answers.filter { key, _ in versions[key] == retainedVersion[key] }
        retainedVersion = versions
        for item in items where marks[item.id]?.done != nil && !isDone(item) {
            marks[item.id]?.done = nil
        }
        save()
    }

    private var retainedVersion: [String: InboxItem.Version] = [:]

    func ask(
        _ item: InboxItem, generate: () async throws -> String
    ) async {
        guard retainedVersion[item.id] == item.version else { return }
        if case .waiting = answers[item.id] { return }
        let scope = storageKey
        answers[item.id] = .waiting
        let answer: Answer
        do {
            let text = try await generate()
            answer = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? .failed("The provider returned no guidance.") : .result(text)
        } catch {
            answer = .failed(error.localizedDescription)
        }
        guard scope == storageKey, retainedVersion[item.id] == item.version else { return }
        answers[item.id] = answer
    }
}
