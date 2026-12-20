import Foundation
import SwiftData

@MainActor
@Observable
final class PRReviewViewModel {
    // Legacy single review
    var review: String?
    var secondReview: String?
    var isLoading = false
    var isLoadingSecondReview = false
    var error: String?
    var previousReview: PriorReview?
    var contextStatus: String?
    var includeGenerated = false
    var files = InboxFileBrowser()
    var diff: String? { didSet { files = InboxFileBrowser() } }
    var prDetail: PRDetail?
    var selectedPR: PullRequest?
    var isCached = false
    var isContentCached = false
    var reviewMetadata: ReviewRunMetadata?

    // Sub-agent reviews (built-in)
    var agentReviews: [ReviewAgent: String] = [:]
    var agentErrors: [ReviewAgent: String] = [:]
    var agentLoading: Set<ReviewAgent> = []
    var agentQueued: Set<ReviewAgent> = []
    var agentCached: Set<ReviewAgent> = []
    var agentVerdicts: [ReviewAgent: Bool] = [:]
    var agentMetadata: [ReviewAgent: ReviewRunMetadata] = [:]

    // Custom agent reviews (keyed by custom agent ID)
    var customAgentReviews: [String: String] = [:]
    var customAgentErrors: [String: String] = [:]
    var customAgentLoading: Set<String> = []
    var customAgentQueued: Set<String> = []
    var customAgentCached: Set<String> = []
    var customAgentVerdicts: [String: Bool] = [:]
    var customAgentMetadata: [String: ReviewRunMetadata] = [:]

    // Deep verify (second pass per agent)
    var agentDeepReviews: [ReviewAgent: String] = [:]
    var agentDeepErrors: [ReviewAgent: String] = [:]
    var agentDeepLoading: Set<ReviewAgent> = []
    var agentDeepVerdicts: [ReviewAgent: Bool] = [:]
    var agentDeepMetadata: [ReviewAgent: ReviewRunMetadata] = [:]

    var launchedAgentCount: Int = 0

    var isAnyAgentLoading: Bool {
        !agentLoading.isEmpty || !agentQueued.isEmpty
            || !customAgentLoading.isEmpty || !customAgentQueued.isEmpty
    }

    var activity: PRReviewActivity? {
        if isAnyAgentLoading || isLoadingSecondReview
            || !agentDeepLoading.isEmpty {
            return .reviewing
        }
        if isLoading {
            return diff == nil ? .loading : .reviewing
        }
        return nil
    }
    var completedAgentCount: Int {
        agentReviews.count + customAgentReviews.count
    }
    var totalAgentCount: Int {
        launchedAgentCount > 0
            ? launchedAgentCount : ReviewAgent.allCases.count
    }
    var hasSubAgentResults: Bool {
        !agentReviews.isEmpty || isAnyAgentLoading
            || !customAgentReviews.isEmpty
    }

    // PR actions (approve/comment)
    var isSubmittingAction = false
    var actionError: String?
    var actionSuccess: String?

    let githubService = GitHubService.shared
    let gitlabService = GitLabService.shared
    var modelContext: ModelContext?

    enum AgentTaskResult: Sendable {
        case builtIn(ReviewAgent, Result<String, Error>)
        case custom(String, Result<String, Error>)
    }

    enum ReviewJob: Sendable {
        case builtIn(ReviewAgent)
        case custom(CustomReviewAgent)
    }

    func setModelContext(_ context: ModelContext) {
        modelContext = context
    }

    func prepareToLoad(_ pr: PullRequest) {
        selectedPR = pr
        contextStatus = nil
        previousReview = nil
        isLoading = true
        error = nil
        review = nil
        secondReview = nil
        diff = nil
        prDetail = nil
        isCached = false
        isContentCached = false
        reviewMetadata = nil
        agentReviews = [:]
        agentErrors = [:]
        agentLoading = []
        agentQueued = []
        agentCached = []
        agentVerdicts = [:]
        agentMetadata = [:]
        customAgentReviews = [:]
        customAgentErrors = [:]
        customAgentLoading = []
        customAgentQueued = []
        customAgentCached = []
        customAgentVerdicts = [:]
        customAgentMetadata = [:]
        agentDeepReviews = [:]
        agentDeepErrors = [:]
        agentDeepLoading = []
        agentDeepVerdicts = [:]
        agentDeepMetadata = [:]
        launchedAgentCount = 0
    }

    func loadPR(_ pr: PullRequest, repo: Repo) async {
        if selectedPR?.number == pr.number
            && selectedPR?.headRefOid == pr.headRefOid {
            isLoading = true
            error = nil
        } else {
            prepareToLoad(pr)
        }

        do {
            if let cached = findCachedReview(
                repoUrl: repo.url,
                prNumber: pr.number,
                headSha: pr.headRefOid
            ) {
                review = cached.reviewText
                secondReview = cached.secondReviewText
                isCached = true
                reviewMetadata = ReviewRunMetadata(
                    reviewerName: "General review",
                    providerName: cached.providerName,
                    modelName: cached.modelName ?? "Unknown model",
                    reasoningEffort: cached.reasoningEffort ?? "not recorded",
                    reviewedAt: cached.reviewedAt
                )
            }

            previousReview = findPriorReview(repoURL: repo.url, pr: pr)
            loadCachedSubAgentReviews(
                repoUrl: repo.url,
                prNumber: pr.number,
                headSha: pr.headRefOid
            )

            try await loadRemoteContent(for: pr, repo: repo)
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    private func loadRemoteContent(
        for pr: PullRequest, repo: Repo
    ) async throws {
        let request = PRContentRequest(
            repoURL: repo.url,
            prNumber: pr.number,
            headSHA: pr.headRefOid,
            githubAccount: repo.ghAccount,
            gitlabHost: repo.glHost
        )
        let result = try await PRContentLoader.shared.load(request)
        diff = result.content.diff
        prDetail = result.content.detail
        isContentCached = result.isCached
    }

    // MARK: - Legacy Single Review

    func generateReview(repo: Repo) async {
        guard let pr = selectedPR, let diff else { return }
        isLoading = true
        error = nil
        review = nil
        secondReview = nil
        isCached = false

        do {
            let input = try await buildPRInput(
                pr: pr, repo: repo, diff: diff
            )
            let customPrompt = repo.reviewPrompt
                ?? UserDefaults.standard.string(forKey: "prReviewPrompt")

            let provider = AIServiceFactory.activeProvider()
            let result = try await runReview(repo: repo, pr: pr, diff: diff, provider: provider) { part in
                PromptBuilder.buildPRReviewPrompt(.init(
                    prTitle: input.prTitle,
                    prBody: input.prBody,
                    prAuthor: input.prAuthor,
                    baseBranch: input.baseBranch,
                    headBranch: input.headBranch,
                    diff: part,
                    customPrompt: customPrompt
                ))
            }

            review = result
            reviewMetadata = ReviewRunMetadata(
                reviewerName: "General review",
                providerName: provider.displayName,
                modelName: provider.modelName,
                reasoningEffort: provider.reasoningEffort,
                reviewedAt: Date()
            )
            saveReview(.init(
                repoUrl: repo.url,
                prNumber: pr.number,
                headSha: pr.headRefOid,
                reviewText: result,
                providerName: provider.displayName,
                modelName: provider.modelName,
                reasoningEffort: provider.reasoningEffort
            ))
        } catch {
            self.error = error.localizedDescription
        }

        isLoading = false
    }

    func generateSecondReview(repo: Repo) async {
        guard let pr = selectedPR,
              let diff,
              let firstReview = review else { return }
        isLoadingSecondReview = true
        secondReview = nil

        do {
            let provider = AIServiceFactory.activeProvider()
            let result = try await runReview(repo: repo, pr: pr, diff: diff, provider: provider) { part in
                PromptBuilder.buildSecondReviewPrompt(.init(
                    firstReview: firstReview,
                    prTitle: pr.title,
                    prAuthor: pr.authorLogin,
                    baseBranch: pr.baseRefName,
                    headBranch: pr.headRefName,
                    diff: part
                ))
            }

            secondReview = result
            updateCachedSecondReview(
                repoUrl: repo.url,
                prNumber: pr.number,
                headSha: pr.headRefOid,
                secondReviewText: result
            )
        } catch {
            self.error = error.localizedDescription
        }

        isLoadingSecondReview = false
    }

    func dismiss() {
        review = nil
        secondReview = nil
        error = nil
        isLoading = false
        isLoadingSecondReview = false
        diff = nil
        prDetail = nil
        selectedPR = nil
        isCached = false
        isContentCached = false
        reviewMetadata = nil
        actionError = nil
        actionSuccess = nil
        isSubmittingAction = false
        agentReviews = [:]
        agentErrors = [:]
        agentLoading = []
        agentQueued = []
        agentCached = []
        agentVerdicts = [:]
        agentMetadata = [:]
        customAgentReviews = [:]
        customAgentErrors = [:]
        customAgentLoading = []
        customAgentQueued = []
        customAgentCached = []
        customAgentVerdicts = [:]
        customAgentMetadata = [:]
        agentDeepReviews = [:]
        agentDeepErrors = [:]
        agentDeepLoading = []
        agentDeepVerdicts = [:]
        agentDeepMetadata = [:]
        launchedAgentCount = 0
    }

}

extension PRReviewViewModel {
    // MARK: - Verdict Parsing

    nonisolated static func parseVerdict(_ text: String) -> Bool? {
        guard let firstLine = text
            .components(separatedBy: "\n")
            .first?
            .trimmingCharacters(in: .whitespaces) else {
            return nil
        }
        let upper = firstLine.uppercased()
        if upper.hasPrefix("VERDICT: PASS") { return true }
        if upper.hasPrefix("VERDICT: FAIL") { return false }
        return nil
    }

    nonisolated static func stripVerdictLine(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        guard let first = lines
            .first?
            .trimmingCharacters(in: .whitespaces),
              first.uppercased().hasPrefix("VERDICT:") else {
            return text
        }
        return lines.dropFirst()
            .drop(while: {
                $0.trimmingCharacters(in: .whitespaces).isEmpty
            })
            .joined(separator: "\n")
    }
}
