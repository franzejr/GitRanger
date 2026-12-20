import Foundation

/// Reuse the imported repository's object database, never its checked-out files.
struct ReviewWorkspace: Sendable {
    let repository: URL
    let head: String
    let ref: String

    init(repository: URL, pr: PullRequest, gitLab: Bool) {
        self.repository = repository
        head = pr.headRefOid
        ref = gitLab ? "refs/merge-requests/\(pr.number)/head" : "refs/pull/\(pr.number)/head"
    }

    private func git(_ args: [String]) async throws -> String {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_LFS_SKIP_SMUDGE"] = "1"
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"] { env[key] = nil }
        return try await ShellService.shared.execute(
            "git", arguments: ["--no-replace-objects", "-c", "core.hooksPath=/dev/null"] + args,
            cwd: repository, environment: env, timeout: 90
        )
    }

    private func valid(_ sha: String) -> Bool {
        (sha.count == 40 || sha.count == 64) && sha.allSatisfy(\.isHexDigit)
    }

    func ensureHead() async throws {
        guard valid(head) else { throw GitError.notARepo("Unknown PR commit") }
        if (try? await git(["cat-file", "-e", "\(head)^{commit}"])) == nil {
            try Task.checkCancellation()
            _ = try await git([
                "fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules",
                "--refmap=", "origin", ref
            ])
        }
        let actual = try await git(["rev-parse", "--verify", "\(head)^{commit}"])
        guard actual.trimmingCharacters(in: .whitespacesAndNewlines) == head else {
            throw GitError.notARepo("PR commit unavailable")
        }
    }

    func delta(since previous: String) async throws -> String? {
        guard valid(previous), valid(head), previous != head else { return nil }
        _ = try await git(["merge-base", "--is-ancestor", previous, head])
        let diff = try await git(["diff", "--no-ext-diff", "--no-textconv", "--no-color", previous, head, "--"])
        return diff.isEmpty ? nil : diff
    }

    fileprivate func checkout() async throws -> URL {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("GitRanger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        do {
            _ = try await git(["worktree", "add", "--detach", path.path, head])
            try Task.checkCancellation()
            return path
        } catch {
            await remove(path)
            throw error
        }
    }

    fileprivate func remove(_ path: URL) async {
        // Cleanup must survive cancellation of the provider job.
        await Task.detached {
            _ = try? await git(["worktree", "remove", "--force", path.path])
            try? FileManager.default.removeItem(at: path)
        }.value
    }
}

struct ReviewMaterial: Sendable {
    let scope: ReviewDiffScope
    let checkout: URL?
    let context: String
    let previous: String?

    static func withContext<T>(
        workspace: ReviewWorkspace, diff: String, provider: any AIServiceProtocol,
        since: String? = nil, includeGenerated: Bool = false,
        perform: (ReviewMaterial) async throws -> T
    ) async throws -> T {
        let wantsFiles = provider.usesReviewCheckout
        var checkout: URL?
        var delta: String?
        if wantsFiles || since != nil {
            do {
                try await workspace.ensureHead()
                if let since { delta = try? await workspace.delta(since: since) }
                if wantsFiles { checkout = try await workspace.checkout() }
            } catch {
                try Task.checkCancellation()
            }
        }
        let scope = ReviewDiffScope(delta ?? diff, includeGenerated: includeGenerated)
        var context = checkout == nil
            ? (wantsFiles ? "Diff only (checkout unavailable)" : "Diff only")
            : "Isolated checkout at \(workspace.head.prefix(8))"
        if let since {
            context += delta == nil ? " · Full PR (incremental diff unavailable)"
                : " · Incremental since \(since.prefix(8))"
        }
        let material = ReviewMaterial(scope: scope, checkout: checkout, context: context,
                                      previous: delta == nil ? nil : since)
        do {
            try Task.checkCancellation()
            let result = try await perform(material)
            if let checkout { await workspace.remove(checkout) }
            return result
        } catch {
            if let checkout { await workspace.remove(checkout) }
            throw error
        }
    }

    func generate(
        provider: any AIServiceProtocol, priorReview: String? = nil,
        prompt: (String) -> String
    ) async throws -> String {
        var results: [String] = []
        for (index, part) in scope.parts.enumerated() {
            try Task.checkCancellation()
            var instructions = scope.instructions(at: index)
            if let checkout {
                instructions += "\nRead files only in the PR checkout at \(checkout.path) to verify findings."
            } else {
                instructions += "\nUse only the supplied context. Do not inspect a local checkout."
            }
            if let previous {
                instructions += "\nReview only changes since \(previous). Recheck relevant previous findings."
                if let priorReview { instructions += "\nPrevious review excerpt:\n\(priorReview.prefix(8000))" }
            }
            let text = try await provider.generate(
                prompt: instructions + "\n\n" + prompt(part.text), repoPath: checkout
            )
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIError.invalidResponse("No response for diff part \(index + 1).")
            }
            results.append(text)
        }
        try Task.checkCancellation()
        let report = ReviewDiffScope.combined(results)
        let notice = scope.notice.map { "\n\n" + $0 } ?? ""
        return report + "\n\n_\(context) · \(scope.summary)_" + notice
    }
}
