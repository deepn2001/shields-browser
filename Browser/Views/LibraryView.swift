import SwiftUI

/// Bookmarks, reading list and history, in one sheet.
struct LibraryView: View {
    private enum Pane: String, CaseIterable, Identifiable {
        case bookmarks = "Bookmarks"
        case reading = "Reading List"
        case history = "History"

        var shortName: String { self == .reading ? "Reading" : rawValue }
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @State private var pane: Pane = .bookmarks
    @State private var searchText = ""
    @State private var confirmClear = false
    @State private var readerArticle: ReaderArticle?

    let onOpen: (URL) -> Void

    var body: some View {
        NavigationStack {
            Group {
                switch pane {
                case .bookmarks: bookmarksList
                case .reading: readingListView
                case .history: historyList
                }
            }
            .searchable(text: $searchText, prompt: "Search \(pane.rawValue)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Library", selection: $pane) {
                        ForEach(Pane.allCases) { Text($0.shortName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 290)
                }
                ToolbarItem(placement: .topBarLeading) {
                    if pane == .bookmarks {
                        EditButton().disabled(store.bookmarks.isEmpty)
                    } else if pane == .history {
                        Button("Clear") { confirmClear = true }
                            .disabled(store.history.isEmpty)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog("Clear all browsing history?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear History", role: .destructive) { store.clearHistory() }
            }
            .fullScreenCover(item: $readerArticle) { article in
                ReaderView(article: article)
            }
        }
    }

    // MARK: Reading list

    private var filteredReading: [ReadingItem] {
        guard !searchText.isEmpty else { return store.readingList }
        return store.readingList.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(searchText)
        }
    }

    @ViewBuilder
    private var readingListView: some View {
        let items = filteredReading
        if items.isEmpty {
            ContentUnavailableView(
                searchText.isEmpty ? "No Saved Pages" : "No Results",
                systemImage: "eyeglasses",
                description: Text(searchText.isEmpty ? "Tap \u{2026} \u{2192} Add to Reading List on any page. Articles are saved for offline reading." : "")
            )
        } else {
            List {
                ForEach(items) { item in
                    Button {
                        openReadingItem(item)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.article != nil ? "doc.plaintext.fill" : "link")
                                .foregroundStyle(item.isRead ? Color.secondary : Color.orange)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .fontWeight(item.isRead ? .regular : .semibold)
                                    .lineLimit(2)
                                Text(item.article != nil ? "\(item.url.displayHost) \u{00B7} Available offline" : item.url.displayHost)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .tint(.primary)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.deleteReadingItems(ids: [item.id])
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading) {
                        Button {
                            store.setRead(item, !item.isRead)
                        } label: {
                            Label(item.isRead ? "Unread" : "Read",
                                  systemImage: item.isRead ? "circlebadge.fill" : "checkmark.circle")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            onOpen(item.url)
                            dismiss()
                        } label: {
                            Label("Open Original Page", systemImage: "safari")
                        }
                    }
                }
            }
        }
    }

    private func openReadingItem(_ item: ReadingItem) {
        store.setRead(item, true)
        if let article = item.article {
            readerArticle = article
        } else {
            onOpen(item.url)
            dismiss()
        }
    }

    // MARK: Bookmarks

    private var filteredBookmarks: [Bookmark] {
        guard !searchText.isEmpty else { return store.bookmarks }
        return store.bookmarks.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(searchText)
        }
    }

    @ViewBuilder
    private var bookmarksList: some View {
        let items = filteredBookmarks
        if items.isEmpty {
            ContentUnavailableView(
                searchText.isEmpty ? "No Bookmarks" : "No Results",
                systemImage: "star",
                description: Text(searchText.isEmpty ? "Tap \u{2026} \u{2192} Add Bookmark on any page to save it here." : "")
            )
        } else {
            List {
                ForEach(items) { bookmark in
                    row(title: bookmark.title, url: bookmark.url, icon: "star.fill", iconColor: .yellow)
                }
                .onDelete { offsets in
                    store.deleteBookmarks(ids: offsets.map { items[$0].id })
                }
                .onMove(perform: moveAction)
            }
        }
    }

    /// Reordering is only allowed when the list isn't filtered.
    private var moveAction: ((IndexSet, Int) -> Void)? {
        guard searchText.isEmpty else { return nil }
        return { source, destination in
            store.moveBookmarks(from: source, to: destination)
        }
    }

    // MARK: History

    private struct DayGroup: Identifiable {
        let day: Date
        let entries: [HistoryEntry]
        var id: Date { day }
    }

    private var groupedHistory: [DayGroup] {
        let calendar = Calendar.current
        let entries = searchText.isEmpty ? store.history : store.history.filter {
            $0.title.localizedCaseInsensitiveContains(searchText)
                || $0.url.absoluteString.localizedCaseInsensitiveContains(searchText)
        }
        let groups = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.visitedAt) }
        return groups
            .map { DayGroup(day: $0.key, entries: $0.value.sorted { $0.visitedAt > $1.visitedAt }) }
            .sorted { $0.day > $1.day }
    }

    @ViewBuilder
    private var historyList: some View {
        let groups = groupedHistory
        if groups.isEmpty {
            ContentUnavailableView(
                searchText.isEmpty ? "No History" : "No Results",
                systemImage: "clock",
                description: Text(searchText.isEmpty ? "Pages you visit will appear here. Private tabs are never saved." : "")
            )
        } else {
            List {
                ForEach(groups) { group in
                    Section(dayTitle(group.day)) {
                        ForEach(group.entries) { entry in
                            row(title: entry.title, url: entry.url, icon: "clock", iconColor: .secondary)
                                .swipeActions {
                                    Button(role: .destructive) {
                                        store.deleteHistory(entry)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                        }
                    }
                }
            }
        }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(date: .complete, time: .omitted)
    }

    // MARK: Row

    private func row(title: String, url: URL, icon: String, iconColor: Color) -> some View {
        Button {
            onOpen(url)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundStyle(iconColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    Text(url.displayHost)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .tint(.primary)
        .contextMenu {
            Button {
                UIPasteboard.general.url = url
            } label: {
                Label("Copy Link", systemImage: "doc.on.doc")
            }
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}
