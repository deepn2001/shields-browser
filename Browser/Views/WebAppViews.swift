import SwiftUI
import Photos

/// A web app running full screen, without the address bar.
struct WebAppView: View {
    let app: WebApp
    @ObservedObject var tab: BrowserTab
    @EnvironmentObject private var store: BrowserStore
    @State private var showMediaPicker = false
    @State private var handleOffset: CGFloat = 0
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        WebView(webView: tab.webView)
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .top) {
                if tab.isLoading {
                    ProgressView(value: tab.progress)
                        .progressViewStyle(.linear)
                        .tint(.orange)
                }
            }
            .overlay(alignment: .leading) {
                menuHandle
                    .offset(y: handleOffset + dragOffset)
            }
            .overlay(alignment: .top) { ToastView() }
            .overlay { MediaDownloadView() }
            .sheet(isPresented: $showMediaPicker) {
                MediaPickerView(tab: tab)
            }
            .background(Color(.systemBackground))
    }

    /// A small tab on the left edge (drag it up or down) that opens the app menu.
    private var menuHandle: some View {
        Menu {
            Section(app.name) {
                Button {
                    tab.goBack()
                } label: {
                    Label("Back", systemImage: "chevron.backward")
                }
                .disabled(!tab.canGoBack)
                Button {
                    tab.goForward()
                } label: {
                    Label("Forward", systemImage: "chevron.forward")
                }
                .disabled(!tab.canGoForward)
                Button {
                    tab.reload()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                Button {
                    tab.load(app.url)
                } label: {
                    Label("Go to Start", systemImage: "house")
                }
            }
            Section {
                if let url = tab.url {
                    ShareLink(item: url) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        UIPasteboard.general.url = url
                        ToastCenter.shared.show("Link copied")
                    } label: {
                        Label("Copy Link", systemImage: "doc.on.doc")
                    }
                }
                Button {
                    showMediaPicker = true
                } label: {
                    Label("Download Pictures & Videos", systemImage: "photo.stack")
                }
            }
            Section {
                if let url = tab.url {
                    Button {
                        store.openInBrowser(url)
                    } label: {
                        Label("Open in Shields Browser", systemImage: "safari")
                    }
                }
                Button {
                    store.closeWebApp()
                } label: {
                    Label("Close \(app.name)", systemImage: "xmark")
                }
            }
        } label: {
            Image(systemName: "chevron.compact.right")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 56)
                .background(.regularMaterial, in: UnevenRoundedRectangle(
                    topLeadingRadius: 0, bottomLeadingRadius: 0,
                    bottomTrailingRadius: 12, topTrailingRadius: 12))
                .shadow(color: .black.opacity(0.15), radius: 4, x: 1)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("\(app.name) menu")
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { dragOffset = $0.translation.height }
                .onEnded { value in
                    let limit = UIScreen.main.bounds.height / 2 - 80
                    handleOffset = min(max(handleOffset + value.translation.height, -limit), limit)
                    dragOffset = 0
                }
        )
    }
}

/// "Add to Home Screen": name, icon and options for a new web app.
struct AddWebAppView: View {
    @ObservedObject var tab: BrowserTab
    @EnvironmentObject private var store: BrowserStore
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var icon: UIImage?
    @State private var separateLogin = false
    @State private var isLoading = true
    @State private var added: WebApp?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        WebAppIcon(image: icon, size: 60)
                            .overlay {
                                if isLoading { ProgressView() }
                            }
                        TextField("Name", text: $name)
                            .font(.title3)
                            .textInputAutocapitalization(.words)
                    }
                    .padding(.vertical, 4)
                    if let url = tab.url {
                        LabeledContent("Address", value: url.displayHost)
                    }
                } footer: {
                    Text("Opens full screen without the address bar, like an app, with Shields still on.")
                }

                Section {
                    Toggle("Separate Login", isOn: $separateLogin)
                } footer: {
                    Text("Keeps its own cookies, so you can sign in to a different account than in the browser. Leave off to stay signed in as you are now.")
                }
            }
            .navigationTitle("Add as App")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || tab.url == nil)
                }
            }
            .navigationDestination(item: $added) { app in
                HomeScreenGuideView(app: app, onDone: { dismiss() })
            }
        }
        .task {
            name = tab.url?.displayHost ?? ""
            let info = await WebAppIconLoader.load(from: tab.webView)
            name = info.name
            icon = info.icon
            isLoading = false
        }
    }

    private func add() {
        guard let url = tab.url else { return }
        let image = icon ?? WebAppIconLoader.letterIcon(for: name)
        let app = WebApp(
            name: name.trimmingCharacters(in: .whitespaces),
            url: url,
            icon: image.pngData(),
            separateLogin: separateLogin
        )
        store.addWebApp(app)
        Haptics.success()
        added = app
    }
}

/// Explains how to put a web app on the Home Screen with the Shortcuts app.
struct HomeScreenGuideView: View {
    let app: WebApp
    var onDone: () -> Void
    @EnvironmentObject private var store: BrowserStore
    @State private var iconSaved = false

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    WebAppIcon(image: app.iconImage, size: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name).font(.title3.weight(.semibold))
                        Text("Added to your start page and to the menu when you long-press the Shields icon.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                Button {
                    onDone()
                    store.openWebApp(id: app.id)
                } label: {
                    Label("Open \(app.name) Now", systemImage: "play.fill")
                }
            }

            Section {
                step(1, "Tap **Save Icon to Photos** below.")
                step(2, "Tap **Open Shortcuts**, then **+** at the top.")
                step(3, "Search **Shields**, choose **Open Web App**, tap **Web App** and pick **\(app.name)**.")
                step(4, "Tap the shortcut name at the top (or **Share**) and choose **Add to Home Screen**.")
                step(5, "Tap the icon, **Choose Photo**, pick the saved icon, name it **\(app.name)** and tap **Add**.")
            } header: {
                Text("Put it on your Home Screen")
            } footer: {
                Text("If Shields isn\u{2019}t listed yet, open Shortcuts again in a minute. You can also use the **Open URL** action with the copied app link.")
            }

            Section {
                Button {
                    saveIcon()
                } label: {
                    Label(iconSaved ? "Icon Saved" : "Save Icon to Photos",
                          systemImage: iconSaved ? "checkmark.circle.fill" : "photo.badge.plus")
                }
                .disabled(iconSaved)
                Button {
                    if let url = URL(string: "shortcuts://create-shortcut") {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("Open Shortcuts", systemImage: "square.2.layers.3d")
                }
                Button {
                    UIPasteboard.general.url = app.launchLink
                    ToastCenter.shared.show("App link copied")
                } label: {
                    Label("Copy App Link", systemImage: "link")
                }
            }
        }
        .navigationTitle("Add to Home Screen")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { onDone() }
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.orange, in: Circle())
            Text(text)
                .font(.subheadline)
        }
    }

    private func saveIcon() {
        guard let data = app.icon else { return }
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                ToastCenter.shared.show("Allow Photos access in Settings", systemImage: "exclamationmark.triangle.fill")
                return
            }
            do {
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
                }
                iconSaved = true
                Haptics.success()
            } catch {
                ToastCenter.shared.show("Couldn\u{2019}t save icon", systemImage: "exclamationmark.triangle.fill")
            }
        }
    }
}

struct WebAppIcon: View {
    let image: UIImage?
    var size: CGFloat = 64

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Color(.secondarySystemFill)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
    }
}

/// "Apps" row on the start page.
struct WebAppsSection: View {
    @EnvironmentObject private var store: BrowserStore
    @State private var guideApp: WebApp?
    @State private var appToRemove: WebApp?

    private let columns = [GridItem(.adaptive(minimum: 72, maximum: 96), spacing: 16)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Apps")
                .font(.title3.bold())
            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                ForEach(store.webApps) { app in
                    Button {
                        store.openWebApp(id: app.id)
                    } label: {
                        VStack(spacing: 6) {
                            WebAppIcon(image: app.iconImage, size: 64)
                                .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
                            Text(app.name)
                                .font(.caption)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .frame(maxWidth: 80)
                        }
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button {
                            guideApp = app
                        } label: {
                            Label("Add to Home Screen", systemImage: "plus.app")
                        }
                        Button(role: .destructive) {
                            appToRemove = app
                        } label: {
                            Label("Remove", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .sheet(item: $guideApp) { app in
            NavigationStack {
                HomeScreenGuideView(app: app, onDone: { guideApp = nil })
            }
            .environmentObject(store)
        }
        .confirmationDialog(
            "Remove \(appToRemove?.name ?? "")?",
            isPresented: Binding(get: { appToRemove != nil }, set: { if !$0 { appToRemove = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remove", role: .destructive) {
                if let app = appToRemove { store.removeWebApp(app) }
                appToRemove = nil
            }
        } message: {
            Text(appToRemove?.separateLogin == true
                 ? "Its separate login and data are deleted too. A Home Screen shortcut for it will stop working."
                 : "A Home Screen shortcut for it will stop working.")
        }
    }
}
