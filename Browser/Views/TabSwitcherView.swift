import SwiftUI

/// Grid of open tabs, with a toggle between normal and private tabs.
struct TabSwitcherView: View {
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var showPrivate: Bool

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 16)]

    init(startInPrivate: Bool) {
        _showPrivate = State(initialValue: startInPrivate)
    }

    var body: some View {
        let tabs = store.visibleTabs(isPrivate: showPrivate)

        NavigationStack {
            ScrollView {
                if tabs.isEmpty {
                    emptyState
                        .padding(.top, 120)
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(tabs) { tab in
                            TabCard(
                                tab: tab,
                                isSelected: tab.id == store.selectedTabID,
                                onSelect: {
                                    store.select(tab)
                                    dismiss()
                                },
                                onClose: {
                                    withAnimation(.snappy) { store.closeTab(tab) }
                                }
                            )
                        }
                    }
                    .padding(16)
                }
            }
            .background(showPrivate ? Color(white: 0.08) : Color(.systemGroupedBackground))
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("Tab Type", selection: $showPrivate) {
                        Text("Tabs").tag(false)
                        Text("Private").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 220)
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Menu {
                        Button(role: .destructive) {
                            withAnimation(.snappy) { store.closeAllTabs(isPrivate: showPrivate) }
                        } label: {
                            Label("Close All \(tabs.count) Tabs", systemImage: "xmark")
                        }
                        .disabled(tabs.isEmpty)
                        if !store.recentlyClosed.isEmpty {
                            Section("Recently Closed") {
                                ForEach(store.recentlyClosed.prefix(8)) { record in
                                    Button {
                                        store.reopenClosedTab(record)
                                        dismiss()
                                    } label: {
                                        Label(record.title, systemImage: "arrow.uturn.backward")
                                    }
                                }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuOrder(.fixed)
                    Spacer()
                    Button {
                        store.newTab(isPrivate: showPrivate)
                        dismiss()
                    } label: {
                        Image(systemName: "plus")
                            .font(.title3.weight(.semibold))
                    }
                    .accessibilityLabel(showPrivate ? "New Private Tab" : "New Tab")
                    Spacer()
                    Button("Done", action: done)
                        .fontWeight(.semibold)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar, .bottomBar)
        }
        .environment(\.colorScheme, showPrivate ? .dark : systemColorScheme)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(showPrivate ? "Private Browsing" : "No Open Tabs",
                  systemImage: showPrivate ? "hand.raised.fill" : "square.on.square")
        } description: {
            Text(showPrivate
                 ? "Private tabs don't save history, and their cookies are erased when you close them."
                 : "Tap + to open a new tab.")
        }
    }

    private func done() {
        if let selected = store.selectedTab, selected.isPrivate == showPrivate {
            // Already showing a tab from this group.
        } else if let last = store.visibleTabs(isPrivate: showPrivate).last {
            store.select(last)
        } else {
            store.newTab(isPrivate: showPrivate)
        }
        dismiss()
    }
}

struct TabCard: View {
    @ObservedObject var tab: BrowserTab
    let isSelected: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if tab.isPrivate {
                    Image(systemName: "hand.raised.fill").font(.caption2)
                }
                Text(tab.displayTitle)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.bold))
                        .padding(8)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close \(tab.displayTitle)")
            }
            .padding(.leading, 10)
            .background(.thinMaterial)

            ZStack {
                Color(.secondarySystemBackground)
                if let image = tab.snapshot {
                    GeometryReader { geo in
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                            .clipped()
                    }
                } else {
                    Image(systemName: tab.isPrivate ? "hand.raised" : "globe")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: 200)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(isSelected ? Color.accentColor : Color.clear, lineWidth: 3)
        )
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
    }
}
