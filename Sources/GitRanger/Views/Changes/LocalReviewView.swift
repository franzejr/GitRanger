import SwiftUI

/// A read-only view of the current checkout, independent of imported repositories.
struct LocalReviewView: View {
    @State private var model = ChangesViewModel()
    @State private var selectedID: String?
    @State private var repo: Repo = {
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        return Repo(name: path.lastPathComponent, url: path.path, localPath: path.path)
    }()

    var body: some View {
        NavigationSplitView {
            List(model.changedFiles, selection: $selectedID) { file in
                VStack(alignment: .leading) {
                    Text(file.path).lineLimit(2)
                    Text(file.isStaged ? "Staged" : file.status.label).font(.caption).foregroundStyle(.secondary)
                }
            }
            .overlay {
                if model.isLoading {
                    ProgressView()
                } else if model.changedFiles.isEmpty {
                    Text(model.error ?? "No local changes").padding()
                }
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 340)
        } detail: {
            ChangesDetailView(viewModel: model, repo: repo)
        }
        .navigationTitle("\(repo.name) · Local Changes")
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await model.loadChanges(repo: repo) }
            }.keyboardShortcut("r")
        }
        .task { await model.loadChanges(repo: repo) }
        .task(id: selectedID) {
            await model.selectFile(model.changedFiles.first { $0.id == selectedID }, repo: repo)
        }
    }
}
