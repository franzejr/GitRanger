import XCTest
@testable import GitRanger

final class ReviewContextTests: XCTestCase {
    func testLargePRFitsAndOversizedPatchIsLossless() {
        let diff = String(repeating: "é", count: 102_424)
        XCTAssertEqual(ReviewDiffScope(diff).parts.map(\.text), [diff])
        XCTAssertNil(ReviewDiffScope.warning(for: diff))
        let large = String(repeating: "🌱", count: 150_001)
        let scope = ReviewDiffScope(large)
        XCTAssertEqual(scope.parts.map { $0.text.count }, [150_000, 1])
        XCTAssertEqual(scope.parts.map(\.text).joined(), large)
    }

    func testFilteringAndFileBoundaries() {
        let first = "diff --git a/a b/a\n+keep\n"
        let asset = "diff --git a/app.min.js b/app.min.js\n+bundle\n"
        let second = "diff --git a/b b/b\n+last"
        let original = first + asset + second
        let scope = ReviewDiffScope(original, limit: first.count)
        XCTAssertEqual(scope.omitted, ["app.min.js"])
        XCTAssertEqual(scope.parts.map(\.text), [first, second])
        XCTAssertTrue(scope.notice?.contains("app.min.js") == true)
        XCTAssertEqual(ReviewDiffScope(asset).parts.first?.text, asset)
        let full = ReviewDiffScope(original, includeGenerated: true, limit: 21)
        XCTAssertTrue(full.parts.allSatisfy { $0.text.count <= 21 })
        XCTAssertEqual(full.parts.map(\.text).joined(), original)
        XCTAssertNil(full.notice)
    }

    func testEveryPartIsSentAndFailDominates() async throws {
        let material = ReviewMaterial(
            scope: ReviewDiffScope("first\nsecond", limit: 6), checkout: nil, context: "Diff only", previous: nil
        )
        let provider = RecordingProvider()
        let result = try await material.generate(provider: provider) { $0 }
        XCTAssertEqual(provider.prompts.count, 2)
        XCTAssertTrue(provider.prompts[0].hasSuffix("first\n"))
        XCTAssertTrue(provider.prompts[1].hasSuffix("second"))
        XCTAssertTrue(result.hasPrefix("VERDICT: FAIL"))
        XCTAssertTrue(result.contains("finding 1"))
        XCTAssertTrue(result.contains("finding 2"))
    }

    func testRoutineRequiresEveryPartForEveryAgent() {
        let success = "VERDICT: PASS\nLooks fine"
        let failure = "VERDICT: FAIL\nLate issue"
        let combined = RoutineReviewPipeline.combineBatches([
            ["a": success, "b": success, "c": success],
            ["a": failure, "c": "no verdict"]
        ], agentIDs: ["a", "b", "c"])
        XCTAssertTrue(combined["a"]?.hasPrefix("VERDICT: FAIL") == true)
        XCTAssertNil(combined["b"])
        XCTAssertNil(combined["c"])
    }

    private func workspace(_ repo: URL, head: String) -> ReviewWorkspace {
        let pr = PullRequest(
            number: 1, title: "Example", authorLogin: "author", state: "OPEN", headRefName: "topic",
            headRefOid: head, baseRefName: "main", createdAt: .now, updatedAt: .now, additions: 1,
            deletions: 0, changedFiles: 1, url: "https://github.com/example/project/pull/1",
            isDraft: false, reviewDecision: "", reviewRequests: [], latestReviews: []
        )
        return ReviewWorkspace(repository: repo, pr: pr, gitLab: false)
    }

    func testUnavailableCheckoutAndDivergentHistoryFallBack() async throws {
        let missing = workspace(FileManager.default.temporaryDirectory, head: "invalid")
        try await ReviewMaterial.withContext(
            workspace: missing, diff: "+full", provider: RecordingProvider(usesCheckout: true), since: "abc"
        ) { material in
            XCTAssertNil(material.checkout)
            XCTAssertNil(material.previous)
            XCTAssertTrue(material.context.contains("unavailable"))
            XCTAssertEqual(material.scope.parts.first?.text, "+full")
        }
    }

    func testTemporaryWorktreeAndIncrementalReviewUseLocalHistory() async throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let shell = ShellService.shared
        // Only local objects. No commits, network remotes, credentials, or provider processes.
        _ = try await shell.execute("git", arguments: [
            "clone", "--local", "--no-checkout", "--no-hardlinks", source.path, dir.path
        ])
        let head = try await shell.execute("git", arguments: ["rev-parse", "HEAD"], cwd: dir)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = try? await shell.execute("git", arguments: ["rev-parse", "HEAD^"], cwd: dir)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let target = workspace(dir, head: head)
        let provider = RecordingProvider(usesCheckout: true)
        var path: URL?
        try await ReviewMaterial.withContext(
            workspace: target, diff: "full", provider: provider, since: previous
        ) { material in
            let checkout = try XCTUnwrap(material.checkout)
            path = checkout
            XCTAssertNotEqual(dir, checkout)
            let actual = try await shell.execute("git", arguments: ["rev-parse", "HEAD"], cwd: checkout)
            XCTAssertEqual(actual.trimmingCharacters(in: .whitespacesAndNewlines), head)
            if let previous {
                XCTAssertEqual(material.previous, previous)
                XCTAssertTrue(material.scope.parts.first?.text.hasPrefix("diff --git") == true)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(path).path))
        do {
            try await ReviewMaterial.withContext(
                workspace: target, diff: "full", provider: provider, since: String(repeating: "0", count: 40)
            ) { material in
                path = try XCTUnwrap(material.checkout)
                XCTAssertNil(material.previous)
                throw CancellationError()
            }
            XCTFail("Cancellation should propagate")
        } catch is CancellationError {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(path).path))
        let list = try await shell.execute("git", arguments: ["worktree", "list", "--porcelain"], cwd: dir)
        XCTAssertEqual(list.components(separatedBy: "worktree ").count, 2)
    }
}

private final class RecordingProvider: AIServiceProtocol {
    var prompts: [String] = []
    let usesReviewCheckout: Bool
    let displayName = "Test"
    let modelName = "Test"
    let requiresAPIKey = false
    init(usesCheckout: Bool = false) { usesReviewCheckout = usesCheckout }
    func isAvailable() async -> Bool { true }
    func generate(prompt: String, repoPath: URL?) async throws -> String {
        prompts.append(prompt)
        return "VERDICT: \(prompts.count == 1 ? "PASS" : "FAIL")\nfinding \(prompts.count)"
    }
    func summarize(commitMessage: String, diff: String, repoPath: URL?) async throws -> CommitSummary {
        throw CancellationError()
    }
}
