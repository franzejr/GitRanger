import SwiftUI

@MainActor
struct InboxFilesView: View {
    @Bindable var browser: InboxFileBrowser
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if !browser.ready {
                ProgressView("Indexing files…")
            } else if browser.files.isEmpty {
                ContentUnavailableView("No Diff", systemImage: "doc")
            } else {
                controls
                if browser.visible.isEmpty {
                    ContentUnavailableView {
                        Label("No matching files", systemImage: "magnifyingglass")
                    } actions: {
                        Button("Clear filter") { browser.query = "" }
                    }
                } else {
                    if browser.showFiles {
                        fileList
                        Divider()
                    }
                    pathBar
                    if let lines = browser.lines {
                        DiffRows(lines: lines, presentation: browser.split ? .split : .inline,
                                 axes: .vertical)
                            .id(browser.selectedID)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        ProgressView("Preparing diff…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task(id: browser.ready ? browser.selectedID : -1) { await browser.loadSelection() }
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Button {
                browser.showFiles.toggle()
            } label: {
                Label("Files (\(browser.files.count))",
                      systemImage: browser.showFiles ? "chevron.down" : "chevron.right")
            }
            .keyboardShortcut("b", modifiers: [.command, .option])
            .help("Toggle files (⌥⌘B)")
            TextField("Filter by file or folder", text: $browser.query)
                .textFieldStyle(.roundedBorder)
                .onSubmit { listFocused = true }
            if !browser.query.isEmpty {
                Button("Clear filter", systemImage: "xmark.circle.fill") {
                    browser.query = ""
                    listFocused = true
                }.labelStyle(.iconOnly).buttonStyle(.plain)
            }
            Toggle("Split diff", isOn: $browser.split)
        }
        .controlSize(.small)
        .padding(10)
    }

    private var fileList: some View {
        let selection = Binding<Int?>(
            get: { browser.selectedID },
            set: { if let id = $0 { browser.select(id) } }
        )
        return ScrollViewReader { proxy in
            List(browser.visible, selection: selection) { file in
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                    Text(file.name).fontWeight(.medium).layoutPriority(1)
                    Text(file.directory).font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .lineLimit(1).truncationMode(.middle)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
                .help(file.path)
                .tag(file.id)
            }
            .listStyle(.inset)
            .environment(\.defaultMinListRowHeight, 24)
            .focused($listFocused)
            .accessibilityLabel("Changed files")
            .accessibilityHint("Use Up and Down to preview files.")
            .onAppear {
                if browser.query.isEmpty { listFocused = true }
                proxy.scrollTo(browser.selectedID)
            }
            .onChange(of: browser.selectedID) { _, id in proxy.scrollTo(id) }
            .onChange(of: browser.query) { _, _ in proxy.scrollTo(browser.selectedID) }
        }
        .frame(height: CGFloat(min(browser.visible.count, 5)) * 30 + 12)
    }

    private var pathBar: some View {
        HStack(spacing: 8) {
            let path = browser.files[browser.selectedID].path
            Text(path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle).help(path)
            Spacer(minLength: 0)
            if let position = browser.position {
                Text("\(position + 1) of \(browser.visible.count)").monospacedDigit().foregroundStyle(.secondary)
                Button(listFocused ? "↑ Previous" : "⌥↑ Previous") { browser.move(by: -1) }
                    .keyboardShortcut(.upArrow, modifiers: .option)
                    .accessibilityLabel("Previous file")
                    .disabled(position == 0)
                Button(listFocused ? "↓ Next" : "⌥↓ Next") { browser.move(by: 1) }
                    .keyboardShortcut(.downArrow, modifiers: .option)
                    .accessibilityLabel("Next file")
                    .disabled(position + 1 == browser.visible.count)
            }
        }
        .controlSize(.small).font(.caption)
        .padding(.horizontal, 12).padding(.vertical, 7)
    }
}
