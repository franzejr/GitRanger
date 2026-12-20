import Foundation

struct PRListDTO: Codable {
    let number: Int
    let title: String
    let author: AuthorDTO
    let state: String
    let headRefName: String
    let headRefOid: String
    let baseRefName: String
    let createdAt: String
    let updatedAt: String
    let additions: Int
    let deletions: Int
    let changedFiles: Int
    let url: String
    let isDraft: Bool
    let reviewDecision: String?
    let latestReviews: [ReviewDTO]?
    let reviewRequests: [ReviewRequestDTO]?

    struct AuthorDTO: Codable {
        let login: String
    }

    struct ReviewDTO: Codable {
        let author: AuthorDTO
        let state: String
    }

    struct ReviewRequestDTO: Codable {
        let login: String?
        let name: String?
    }

    func toPullRequest() -> PullRequest {
        let reviews = (latestReviews ?? []).map {
            PRReviewStatus(login: $0.author.login, state: $0.state)
        }
        let requests = (reviewRequests ?? []).compactMap {
            $0.login
        }

        return PullRequest(
            number: number,
            title: title,
            authorLogin: author.login,
            state: state,
            headRefName: headRefName,
            headRefOid: headRefOid,
            baseRefName: baseRefName,
            createdAt: GitProviderDateParser.parse(createdAt) ?? .distantPast,
            updatedAt: GitProviderDateParser.parse(updatedAt) ?? .distantPast,
            additions: additions,
            deletions: deletions,
            changedFiles: changedFiles,
            url: url,
            isDraft: isDraft,
            reviewDecision: reviewDecision ?? "",
            reviewRequests: requests,
            latestReviews: reviews
        )
    }
}
