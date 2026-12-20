import SwiftUI

struct GitHubTokenSettings: View {
    @AppStorage(GitHubToken.loginKey) private var login = ""
    @State private var input = ""
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(login.isEmpty ? "Optional · uses GitHub CLI by default" : "Keychain · @\(login)")
            HStack {
                SecureField("Personal access token", text: $input)
                Button("Verify & Save") { save() }
                    .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if !login.isEmpty {
                    Button("Remove", role: .destructive) { remove() }
                }
                if busy { ProgressView().controlSize(.small) }
            }.disabled(busy)
            Text("Choose the token per repository in Inbox or Pull Requests → GitHub Account. "
                 + "This also sets the account for that repository’s routines. Requires gh.")
                .foregroundStyle(.secondary)
            if !message.isEmpty { Text(message) }
        }
        .font(.caption)
        .onDisappear { input = "" }
    }

    private func save() {
        let token = input.trimmingCharacters(in: .whitespacesAndNewlines)
        input = ""
        message = ""
        busy = true
        Task {
            defer { busy = false }
            do {
                let user = try await GitHubService.shared.verifyToken(token)
                guard login.isEmpty || login == user else { throw GitHubToken.Failure.differentAccount }
                try await Task.detached { try GitHubToken.store(token, login: user) }.value
                login = user
                message = "Verified and saved in Keychain."
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func remove() {
        let user = login
        input = ""
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try GitHubToken.remove(login: user) }.value
                login = ""
                message = "Removed. Repositories using this token need a new account selection."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

struct GitHubAccountMenu: View {
    @AppStorage(GitHubToken.loginKey) private var login = ""
    @Bindable var repo: Repo
    let accounts: [String]

    var body: some View {
        Menu {
            Picker("GitHub Account", selection: $repo.ghAccount) {
                Text("GitHub CLI · Default").tag(String?.none)
                ForEach(accounts, id: \.self) { account in
                    Text(account).tag(Optional(account))
                }
                if !login.isEmpty {
                    Text("Personal token · @\(login)").tag(Optional(GitHubToken.prefix + login))
                }
                if let account = repo.ghAccount, !accounts.contains(account), account != GitHubToken.prefix + login {
                    Text(account).tag(Optional(account)).disabled(true)
                }
            }
        } label: {
            Label("GitHub Account", systemImage: "person.crop.circle")
        }
        .help(repo.ghAccount ?? "Default GitHub CLI account")
    }
}
