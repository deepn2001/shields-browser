import SwiftUI

/// Suggestions shown while typing in the address bar: a search row, optional
/// search-engine suggestions, then matching bookmarks and history.
struct SuggestionsView: View {
    @EnvironmentObject private var store: BrowserStore
    let query: String
    let searchEngine: SearchEngine
    let allowsRemoteSuggestions: Bool
    let onSearchTyped: () -> Void
    let onSearchTerm: (String) -> Void
    let onSelect: (URL) -> Void

    @State private var remoteSuggestions: [String] = []

    var body: some View {
        List {
            Section {
                Button(action: onSearchTyped) {
                    Label {
                        Text("Search \(searchEngine.name) for \u{201C}\(query)\u{201D}")
                            .lineLimit(1)
                    } icon: {
                        Image(systemName: "magnifyingglass")
                    }
                }
                .tint(.primary)

                ForEach(remoteSuggestions, id: \.self) { term in
                    Button {
                        onSearchTerm(term)
                    } label: {
                        Label(term, systemImage: "magnifyingglass")
                            .lineLimit(1)
                    }
                    .tint(.primary)
                }
            }

            let matches = store.suggestions(for: query)
            if !matches.isEmpty {
                Section("Bookmarks and History") {
                    ForEach(matches) { suggestion in
                        Button {
                            onSelect(suggestion.url)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(suggestion.title).lineLimit(1)
                                    Text(suggestion.url.absoluteString)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            } icon: {
                                Image(systemName: suggestion.isBookmark ? "star.fill" : "clock")
                                    .foregroundStyle(suggestion.isBookmark ? Color.yellow : Color.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollDismissesKeyboard(.interactively)
        .task(id: query) {
            guard allowsRemoteSuggestions else {
                remoteSuggestions = []
                return
            }
            // Debounce typing.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let results = await SearchSuggestionService.fetch(query, engine: searchEngine)
            guard !Task.isCancelled else { return }
            remoteSuggestions = results
        }
    }
}
