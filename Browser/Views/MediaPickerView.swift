import SwiftUI

/// Lists every picture and video on the page so they can be saved in one go.
struct MediaPickerView: View {
    @ObservedObject var tab: BrowserTab
    @Environment(\.dismiss) private var dismiss

    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case images = "Pictures"
        case videos = "Videos"
        var id: String { rawValue }
    }

    private struct Entry: Identifiable {
        let media: PageMedia
        let thumbnail: UIImage?
        var id: String { media.id }
    }

    @State private var entries: [Entry] = []
    @State private var selection = Set<String>()
    @State private var filter: Filter = .all
    @State private var isLoading = true

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    private var visible: [Entry] {
        switch filter {
        case .all: return entries
        case .images: return entries.filter { $0.media.kind == .image }
        case .videos: return entries.filter { $0.media.kind == .video }
        }
    }

    private var selectedMedia: [PageMedia] {
        entries.filter { selection.contains($0.id) }.map(\.media)
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Looking for pictures and videos\u{2026}")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if entries.isEmpty {
                    ContentUnavailableView {
                        Label("Nothing Found", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("Open the picture or play the video on the page first (in chats, scroll to it), then tap Refresh.")
                    } actions: {
                        Button("Refresh") { Task { await load() } }
                    }
                } else {
                    ScrollView {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .padding(.horizontal)
                        .padding(.top, 4)

                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(visible) { entry in
                                cell(entry)
                            }
                        }
                        .padding(6)
                    }
                    .refreshable { await load() }
                }
            }
            .navigationTitle("Pictures & Videos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if !entries.isEmpty {
                        Button(allVisibleSelected ? "Deselect All" : "Select All") {
                            let ids = Set(visible.map(\.id))
                            if allVisibleSelected {
                                selection.subtract(ids)
                            } else {
                                selection.formUnion(ids)
                            }
                        }
                    }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh")
                    Spacer()
                    Menu {
                        Button {
                            start(.files)
                        } label: {
                            Label("Save to Files", systemImage: "folder")
                        }
                        Button {
                            start(.share)
                        } label: {
                            Label("Share\u{2026}", systemImage: "square.and.arrow.up")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .disabled(selection.isEmpty)
                    Button {
                        start(.photos)
                    } label: {
                        Text(selection.isEmpty ? "Save to Photos" : "Save \(selection.count) to Photos")
                            .fontWeight(.semibold)
                    }
                    .disabled(selection.isEmpty)
                }
            }
        }
        .task { await load() }
    }

    private var allVisibleSelected: Bool {
        !visible.isEmpty && visible.allSatisfy { selection.contains($0.id) }
    }

    @ViewBuilder
    private func cell(_ entry: Entry) -> some View {
        let isSelected = selection.contains(entry.id)
        Button {
            if isSelected {
                selection.remove(entry.id)
            } else {
                selection.insert(entry.id)
            }
            Haptics.tap()
        } label: {
            Color(.secondarySystemBackground)
                .aspectRatio(1, contentMode: .fit)
                .overlay { preview(entry) }
                .clipped()
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 3) {
                        if entry.media.kind == .video {
                            Image(systemName: "play.fill")
                        }
                        if let size = entry.media.sizeLabel {
                            Text(size)
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.55), in: Capsule())
                    .padding(4)
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.3))
                        .padding(5)
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await tab.saveMedia([entry.media], to: .photos) }
            } label: {
                Label("Save to Photos", systemImage: "photo")
            }
            Button {
                Task { await tab.saveMedia([entry.media], to: .files) }
            } label: {
                Label("Save to Files", systemImage: "folder")
            }
        }
    }

    @ViewBuilder
    private func preview(_ entry: Entry) -> some View {
        if let image = entry.thumbnail {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if let url = entry.media.previewURL {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    placeholder(entry.media.kind)
                }
            }
        } else {
            placeholder(entry.media.kind)
        }
    }

    private func placeholder(_ kind: PageMedia.Kind) -> some View {
        Image(systemName: kind == .video ? "film" : "photo")
            .font(.title)
            .foregroundStyle(.secondary)
    }

    private func load() async {
        isLoading = entries.isEmpty
        let media = await tab.scanMedia()
        // Videos first: they're usually what people want from chats.
        let sorted = media.filter { $0.kind == .video } + media.filter { $0.kind == .image }
        entries = sorted.map { Entry(media: $0, thumbnail: $0.thumbnail) }
        selection = selection.intersection(Set(entries.map(\.id)))
        isLoading = false
    }

    private func start(_ destination: MediaDestination) {
        let items = selectedMedia
        dismiss()
        Task {
            // Let the sheet close before the save screen or Files picker opens.
            try? await Task.sleep(for: .milliseconds(450))
            await tab.saveMedia(items, to: destination)
        }
    }
}
