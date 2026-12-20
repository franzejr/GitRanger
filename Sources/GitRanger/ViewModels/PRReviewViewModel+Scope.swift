import Foundation
import SwiftData

extension PRReviewViewModel {
    struct PriorReview {
        let head: String
        let findings: [String: String]
    }

    func findPriorReview(repoURL: String, pr: PullRequest) -> PriorReview? {
        guard let modelContext else { return nil }
        let number = pr.number
        let current = pr.headRefOid
        let descriptor = FetchDescriptor<SubAgentReview>(
            predicate: #Predicate { review in
                review.repoUrl == repoURL && review.prNumber == number && review.headSha != current
            },
            sortBy: [SortDescriptor(\.reviewedAt, order: .reverse)]
        )
        guard let reviews = try? modelContext.fetch(descriptor), let head = reviews.first?.headSha else { return nil }
        var findings: [String: String] = [:]
        for review in reviews where review.headSha == head && findings[review.agentKind] == nil {
            findings[review.agentKind] = review.reviewText
        }
        return PriorReview(head: head, findings: findings)
    }

    func withReviewMaterial<T>(
        repo: Repo, pr: PullRequest, diff: String, provider: any AIServiceProtocol,
        since: String? = nil, perform: (ReviewMaterial) async throws -> T
    ) async throws -> T {
        let workspace = ReviewWorkspace(
            repository: URL(fileURLWithPath: repo.localPath), pr: pr,
            gitLab: gitlabService.isGitLabRepo(url: repo.url)
        )
        contextStatus = "Preparing review context…"
        return try await ReviewMaterial.withContext(
            workspace: workspace, diff: diff, provider: provider, since: since,
            includeGenerated: includeGenerated
        ) { material in
            await MainActor.run {
                let delta = material.previous == nil ? "" : " · " + material.scope.summary
                self.contextStatus = material.context + delta
            }
            return try await perform(material)
        }
    }

    func runReview(
        repo: Repo, pr: PullRequest, diff: String, provider: any AIServiceProtocol,
        prompt: (String) -> String
    ) async throws -> String {
        try await withReviewMaterial(repo: repo, pr: pr, diff: diff, provider: provider) { material in
            try await material.generate(provider: provider, prompt: prompt)
        }
    }
}

extension PromptBuilder.PRReviewInput {
    func replacingDiff(_ part: String) -> Self {
        Self(prTitle: prTitle, prBody: prBody, prAuthor: prAuthor, baseBranch: baseBranch,
             headBranch: headBranch, diff: part, customPrompt: customPrompt)
    }
}
