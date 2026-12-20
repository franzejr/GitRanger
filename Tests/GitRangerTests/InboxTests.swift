import XCTest
@testable import GitRanger

@MainActor
final class InboxTests: XCTestCase {
    private func request(_ head: String = "abc", number: Int = 7) -> PullRequest {
        PullRequest(
            number: number, title: "Check edge cases", authorLogin: "alice", state: "OPEN",
            headRefName: "topic", headRefOid: head, baseRefName: "main",
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 2),
            additions: 2, deletions: 1, changedFiles: 1, url: "https://github.com/a/b/pull/7",
            isDraft: false, reviewDecision: "", reviewRequests: ["bob"], latestReviews: []
        )
    }

    private func issue(_ time: TimeInterval = 1) throws -> InboxItem {
        .issue(InboxIssue(number: 7, title: "Broken button", author: nil, body: "Steps to reproduce",
                          url: try XCTUnwrap(URL(string: "https://github.com/a/b/issues/7")),
                          updatedAt: Date(timeIntervalSince1970: time)))
    }

    func testReadDoneUndoAndPersistenceAreScoped() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = InboxViewModel(defaults: defaults)
        model.configure(repository: "a/b", user: "bob")
        let item = try issue()
        XCTAssertEqual(model.change(item), "New")
        model.select(item)
        XCTAssertNil(model.change(item))
        XCTAssertEqual(model.selectedChange, "New")
        model.move(item)
        XCTAssertTrue(model.isDone(item))
        XCTAssertNil(model.selection)
        XCTAssertFalse(model.isDone(.review(request())))
        let other = InboxViewModel(defaults: defaults)
        other.configure(repository: "A/B", user: "Bob")
        XCTAssertTrue(other.isDone(item))
        XCTAssertNil(other.change(item))
        let update = try issue(2)
        XCTAssertFalse(other.isDone(update))
        XCTAssertEqual(other.change(update), "Updated")
        other.configure(repository: "a/c", user: "bob")
        XCTAssertFalse(other.isDone(item))
        other.configure(repository: "a/b", user: "another")
        XCTAssertEqual(other.change(item), "New")
        model.undo()
        XCTAssertFalse(model.isDone(item))
        XCTAssertNil(model.change(item))
    }

    func testPartialFailureDeduplicationOrderAndNewHead() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = InboxViewModel(defaults: defaults)
        model.configure(repository: "a/b", user: "bob")
        let pr = request()
        let mine = request(number: 9)
        let issue = try issue()
        await model.fetch { group in
            switch group {
            case .requested: [.review(pr)]
            case .assigned: [issue]
            case .authored: [.authored(mine), .authored(pr)]
            }
        }
        XCTAssertEqual(model.visible.map(\.id), ["pr-7", "issue-7", "pr-9"])
        model.move(.review(pr))
        model.showDone = true
        XCTAssertEqual(model.visible.map(\.id), ["pr-7"])
        let next = request("next")
        await model.fetch { group in
            if group == .assigned { throw GitHubError.ghNotAuthenticated }
            return group == .requested ? [.review(next)] : []
        }
        XCTAssertTrue(model.visible.isEmpty)
        XCTAssertNil(model.lastMove)
        model.showDone = false
        XCTAssertEqual(model.visible.map(\.id), ["pr-7", "issue-7"])
        XCTAssertEqual(model.change(.review(next)), "New revision")
        XCTAssertEqual(model.errors.count, 1)
        XCTAssertTrue(model.errors[0].contains("cached"))
        let sessions = PRReviewSessionStore()
        XCTAssertTrue(sessions.select(pr, repoURL: "repo", account: "bob"))
        XCTAssertFalse(sessions.select(pr, repoURL: "repo", account: "bob"))
        XCTAssertTrue(sessions.select(pr, repoURL: "repo", account: "PAT @alice"))
    }

    func testResolutionUsesItemContextAndExpiresOnActivity() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = InboxViewModel(defaults: defaults)
        model.configure(repository: "a/b", user: "bob")
        let item = try issue()
        await model.fetch { $0 == .assigned ? [item] : [] }
        let prompt = item.resolutionPrompt(repository: "b", detail: nil, diff: nil, findings: "")
        XCTAssertTrue(prompt.contains("Broken button"))
        XCTAssertTrue(prompt.contains("Steps to reproduce"))
        XCTAssertTrue(prompt.contains("unified diff"))
        XCTAssertTrue(model.answers.isEmpty)
        await model.ask(item) {
            try await EchoProvider().generate(prompt: prompt, repoPath: URL(fileURLWithPath: "/tmp"))
        }
        guard case .result(let answer) = model.answers[item.id] else { return XCTFail("Missing result") }
        XCTAssertEqual(answer, prompt)
        let changed = try issue(3)
        await model.fetch { $0 == .assigned ? [changed] : [] }
        XCTAssertTrue(model.answers.isEmpty)
        let review = InboxItem.review(request()).resolutionPrompt(
            repository: "b", detail: PRDetail(title: "PR", body: "Background"),
            diff: "+new code", findings: "Missing guard"
        )
        for fragment in ["Background", "+new code", "Missing guard", "abc"] {
            XCTAssertTrue(review.contains(fragment))
        }
    }

    func testReviewDecisionChangesAndFilters() throws {
        var pr = request()
        let previous = InboxItem.review(pr).version
        pr.reviewDecision = "CHANGES_REQUESTED"
        let changed = InboxItem.review(pr)
        XCTAssertEqual(changed.change(since: previous), "Review changed")
        XCTAssertTrue(InboxReviewFilter.changes.matches(changed))
        XCTAssertFalse(InboxReviewFilter.approved.matches(changed))
        XCTAssertFalse(InboxReviewFilter.draft.matches(changed))
        XCTAssertTrue(InboxReviewFilter.all.matches(try issue()))
        XCTAssertFalse(InboxReviewFilter.changes.matches(try issue()))
    }

    func testTokenIsolationAndRedaction() async throws {
        let fake = "fixture-only"
        let env = try await GitHubService.shared.shellEnv(account: "PAT @tester") { login in
            XCTAssertEqual(login, "tester")
            return fake
        }
        XCTAssertEqual(env["GH_TOKEN"], fake)
        XCTAssertEqual(env["GH_HOST"], "github.com")
        XCTAssertNil(env["GH_DEBUG"])
        XCTAssertNil(env["GITHUB_TOKEN"])
        XCTAssertThrowsError(try GitHubToken.environment([:], token: "   "))
        do {
            _ = try await GitHubService.shared.shellEnv(account: "PAT @tester") { _ in
                throw GitHubToken.Failure.missing
            }
            XCTFail("Missing Keychain item must not fall back to the default CLI user")
        } catch GitHubToken.Failure.missing {}
        _ = try await GitHubService.shared.shellEnv(account: nil) { _ in
            XCTFail("CLI authentication must not read the PAT")
            return fake
        }
        for code: Int32 in [0, 1] {
            let result = ShellService.ShellResult(stdout: fake, stderr: "denied \(fake)", exitCode: code)
            XCTAssertThrowsError(try GitHubService.checkedOutput(result, token: fake)) {
                XCTAssertFalse($0.localizedDescription.contains(fake))
            }
        }
    }

    func testFlatFileNavigationAndFiltering() async {
        let browser = InboxFileBrowser()
        let paths = ["app/company.rb", "README", "spec/company.rb", "db/schema.rb"]
        await browser.prepare(paths.map { "diff --git a/\($0) b/\($0)\n+test" }.joined(separator: "\n"))
        XCTAssertEqual(browser.visible.map(\.path), paths)
        XCTAssertEqual(browser.visible.map(\.name), ["company.rb", "README", "company.rb", "schema.rb"])
        XCTAssertEqual(browser.visible.map(\.directory), ["app", "", "spec", "db"])
        browser.move(by: -1)
        XCTAssertEqual(browser.selectedID, 0)
        browser.query = "COMPANY"
        browser.move(by: 1)
        XCTAssertEqual(browser.selectedID, 2)
        browser.move(by: 1)
        XCTAssertEqual(browser.position, 1)
        browser.query = "db/"
        XCTAssertEqual(browser.selectedID, 3)
        browser.query = "no matches"
        browser.move(by: -1)
        XCTAssertNil(browser.position)
        browser.query = ""
        XCTAssertEqual(browser.position, 3)
        browser.move(by: -1)
        XCTAssertEqual(browser.selectedID, 2)
    }

    func testFileBrowserReusesParsedLinesUntilDiffChanges() async throws {
        let review = PRReviewViewModel()
        let source = (0..<12).map { "diff --git a/src/\($0) b/src/\($0)\n+change \($0)" }.joined(separator: "\n")
        review.diff = source
        let browser = review.files
        await browser.prepare(source)
        XCTAssertTrue(browser.ready)
        XCTAssertEqual(browser.visible.count, 12)
        XCTAssertEqual(browser.lines?.last?.text, "change 0")
        browser.select(1)
        XCTAssertNil(browser.lines)
        await browser.loadSelection()
        XCTAssertEqual(browser.lines?.last?.text, "change 1")
        browser.select(0)
        XCTAssertEqual(browser.lines?.last?.text, "change 0")
        for index in 2..<12 {
            browser.select(index)
            await browser.loadSelection()
        }
        browser.select(0)
        XCTAssertNil(browser.lines, "Older entries should be evicted")
        review.diff = "diff --git a/new b/new\n+replacement"
        XCTAssertFalse(review.files.ready)
        XCTAssertNil(review.files.lines)
        await review.files.prepare(try XCTUnwrap(review.diff))
        XCTAssertEqual(review.files.lines?.last?.text, "replacement")
    }

    func testFileBoundariesAndUntrackedPreview() async throws {
        let diff = "diff --git a/a b/a\n+x\ndiff --git a/b c b/b c\n-y"
        let patches = InboxPatch.parse(diff)
        XCTAssertEqual(patches.map(\.path), ["a", "b c"])
        XCTAssertEqual(patches.map(\.text).joined(separator: "\n"), diff)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try "sample\n".write(to: dir.appendingPathComponent("new file"), atomically: true, encoding: .utf8)
        let preview = try await GitService.shared.untrackedDiff(repoPath: dir, path: "new file")
        XCTAssertTrue(preview.contains("+sample"))
    }
}

private struct EchoProvider: AIServiceProtocol {
    let displayName = "Test"
    let modelName = "Test"
    let requiresAPIKey = false
    func isAvailable() async -> Bool { true }
    func generate(prompt: String, repoPath: URL?) async throws -> String { prompt }
    func summarize(commitMessage: String, diff: String, repoPath: URL?) async throws -> CommitSummary {
        throw CancellationError()
    }
}
