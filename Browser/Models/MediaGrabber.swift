import SwiftUI
import WebKit
import Photos
import UniformTypeIdentifiers

/// A picture or video found on a web page.
struct PageMedia: Identifiable, Decodable {
    enum Kind: String, Decodable {
        case image
        case video
    }

    let kind: Kind
    let src: String
    let width: Int
    let height: Int
    let poster: String?
    let thumb: String?

    var id: String { kind.rawValue + "|" + src }

    init(kind: Kind, src: String) {
        self.kind = kind
        self.src = src
        self.width = 0
        self.height = 0
        self.poster = nil
        self.thumb = nil
    }

    /// Small preview made inside the page (for blob: pictures and loaded videos).
    var thumbnail: UIImage? {
        guard let thumb, let comma = thumb.firstIndex(of: ",") else { return nil }
        guard let data = Data(base64Encoded: String(thumb[thumb.index(after: comma)...])) else { return nil }
        return UIImage(data: data)
    }

    /// A web address the app can load a preview from by itself.
    var previewURL: URL? {
        let candidate = kind == .video ? poster : src
        guard let candidate, let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    var sizeLabel: String? {
        guard width > 0, height > 0 else { return nil }
        return "\(width)×\(height)"
    }
}

enum MediaDestination {
    case photos
    case files
    case share
}

/// Progress of the current media download, shown above the page.
@MainActor
final class MediaDownloadCenter: ObservableObject {
    static let shared = MediaDownloadCenter()

    @Published private(set) var title: String?
    /// nil while the size is unknown.
    @Published private(set) var fraction: Double?
    private(set) var isCancelled = false
    private var cancelHandler: (() -> Void)?

    var isBusy: Bool { title != nil }

    func begin(_ title: String) {
        isCancelled = false
        self.title = title
        fraction = nil
    }

    func update(_ title: String? = nil, fraction: Double?) {
        if let title { self.title = title }
        self.fraction = fraction.map { min(max($0, 0), 1) }
    }

    func setCancelHandler(_ handler: (() -> Void)?) {
        cancelHandler = handler
    }

    func cancel() {
        isCancelled = true
        cancelHandler?()
        cancelHandler = nil
    }

    func finish() {
        title = nil
        fraction = nil
        cancelHandler = nil
    }
}

struct MediaDownloadView: View {
    @ObservedObject var center = MediaDownloadCenter.shared

    var body: some View {
        VStack {
            Spacer()
            if let title = center.title {
                HStack(spacing: 12) {
                    if let fraction = center.fraction {
                        ZStack {
                            Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 3)
                            Circle()
                                .trim(from: 0, to: fraction)
                                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Text("\(Int(fraction * 100))")
                                .font(.system(size: 8, weight: .bold))
                                .monospacedDigit()
                        }
                        .frame(width: 24, height: 24)
                        .animation(.linear(duration: 0.2), value: fraction)
                    } else {
                        ProgressView()
                    }
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Button {
                        center.cancel()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Cancel Download")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 90)
        .animation(.snappy, value: center.title)
    }
}

enum MediaGrabberError: LocalizedError {
    case notMedia
    case streamedVideo
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notMedia: return "This isn\u{2019}t a picture or video file."
        case .streamedVideo: return "This video is streamed in pieces and can\u{2019}t be saved."
        case .cancelled: return "Cancelled"
        }
    }
}

/// Downloads pictures and videos from a page, including blob: files used by
/// web apps such as Telegram and WhatsApp, then saves or shares them.
@MainActor
enum MediaGrabber {
    private static let chunkSize = 2_000_000

    // MARK: Saving

    static func save(_ items: [PageMedia],
                     from webView: WKWebView,
                     frame: WKFrameInfo? = nil,
                     to destination: MediaDestination) async {
        let center = MediaDownloadCenter.shared
        guard !items.isEmpty, !center.isBusy else { return }
        let total = items.count
        center.begin(total == 1 ? "Downloading\u{2026}" : "Downloading 1 of \(total)")

        var files: [URL] = []
        var lastError: Error?
        for (index, item) in items.enumerated() {
            if center.isCancelled { break }
            if total > 1 {
                center.update("Downloading \(index + 1) of \(total)", fraction: nil)
            }
            do {
                let file = try await download(item, from: webView, frame: frame) { fraction in
                    center.update(fraction: fraction)
                }
                files.append(file)
            } catch {
                lastError = error
            }
        }
        let cancelled = center.isCancelled
        center.finish()

        if cancelled {
            ToastCenter.shared.show("Download cancelled", systemImage: "xmark.circle.fill")
            return
        }
        guard !files.isEmpty else {
            Haptics.warning()
            let message = (lastError as? LocalizedError)?.errorDescription ?? "Couldn\u{2019}t download"
            ToastCenter.shared.show(message, systemImage: "exclamationmark.triangle.fill")
            return
        }

        switch destination {
        case .photos:
            var unsupported: [URL] = []
            var saved = 0
            for file in files {
                if await saveToPhotos(file) {
                    saved += 1
                } else {
                    unsupported.append(file)
                }
            }
            if saved > 0 {
                Haptics.success()
                let failedPart = files.count < total ? " (\(total - files.count) failed)" : ""
                ToastCenter.shared.show(saved == 1 ? "Saved to Photos\(failedPart)" : "Saved \(saved) to Photos\(failedPart)")
            }
            if !unsupported.isEmpty {
                // Photos can't take some formats (e.g. WebM, SVG) or access was denied: offer Files instead.
                if saved == 0 {
                    ToastCenter.shared.show("Photos can\u{2019}t keep this file \u{2014} save it to Files",
                                            systemImage: "folder")
                }
                exportToFiles(unsupported)
            }
        case .files:
            exportToFiles(files)
        case .share:
            DownloadManager.share(files)
        }
    }

    // MARK: Downloading

    static func download(_ item: PageMedia,
                         from webView: WKWebView,
                         frame: WKFrameInfo?,
                         progress: @escaping @MainActor (Double?) -> Void) async throws -> URL {
        let scheme = URL(string: item.src)?.scheme?.lowercased() ?? ""
        if scheme == "http" || scheme == "https" {
            // Download directly (fast, works for large files), with the page's sign-in cookies.
            if let file = try? await downloadDirectly(item, from: webView, progress: progress) {
                return file
            }
            if MediaDownloadCenter.shared.isCancelled { throw MediaGrabberError.cancelled }
        }
        // blob: and data: files, and files only the page itself can reach.
        do {
            return try await downloadThroughPage(item, from: webView, frame: frame, world: .page, progress: progress)
        } catch MediaGrabberError.cancelled {
            throw MediaGrabberError.cancelled
        } catch {
            do {
                return try await downloadThroughPage(item, from: webView, frame: frame, world: .defaultClient, progress: progress)
            } catch MediaGrabberError.cancelled {
                throw MediaGrabberError.cancelled
            } catch {
                if item.kind == .video && scheme == "blob" { throw MediaGrabberError.streamedVideo }
                throw error
            }
        }
    }

    private static func downloadDirectly(_ item: PageMedia,
                                         from webView: WKWebView,
                                         progress: @escaping @MainActor (Double?) -> Void) async throws -> URL {
        guard let url = URL(string: item.src) else { throw URLError(.badURL) }
        let cookies = await withCheckedContinuation { (continuation: CheckedContinuation<[HTTPCookie], Never>) in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        let configuration = URLSessionConfiguration.ephemeral
        if let storage = configuration.httpCookieStorage {
            cookies.forEach { storage.setCookie($0) }
        }
        configuration.timeoutIntervalForRequest = 60

        var request = URLRequest(url: url)
        if let agent = try? await webView.evaluateJavaScript("navigator.userAgent") as? String {
            request.setValue(agent, forHTTPHeaderField: "User-Agent")
        }
        if let page = webView.url {
            request.setValue(page.absoluteString, forHTTPHeaderField: "Referer")
        }

        let fetcher = FileFetcher { written, expected in
            Task { @MainActor in
                progress(expected > 0 ? Double(written) / Double(expected) : nil)
            }
        }
        MediaDownloadCenter.shared.setCancelHandler { fetcher.cancel() }
        defer { MediaDownloadCenter.shared.setCancelHandler(nil) }

        let (temporary, response) = try await fetcher.run(request, configuration: configuration)
        let http = response as? HTTPURLResponse
        let mime = (response.mimeType ?? "").lowercased()
        guard let http, (200...299).contains(http.statusCode),
              !mime.hasPrefix("text/"), !mime.contains("json"), !mime.contains("xml") || mime.contains("svg") else {
            try? FileManager.default.removeItem(at: temporary)
            throw MediaGrabberError.notMedia
        }
        return try finalize(temporary, item: item, mime: mime, suggestedName: response.suggestedFilename)
    }

    private static func downloadThroughPage(_ item: PageMedia,
                                            from webView: WKWebView,
                                            frame: WKFrameInfo?,
                                            world: WKContentWorld,
                                            progress: @escaping @MainActor (Double?) -> Void) async throws -> URL {
        progress(nil)
        let prepared = try await webView.callAsyncJavaScript(
            MediaScripts.prepareSource,
            arguments: ["src": item.src, "kind": item.kind.rawValue],
            in: frame,
            contentWorld: world
        )
        guard let info = prepared as? [String: Any],
              let id = info["id"] as? String,
              let size = (info["size"] as? NSNumber)?.intValue, size > 0 else {
            throw MediaGrabberError.notMedia
        }
        let mime = (info["type"] as? String ?? "").lowercased()
        defer {
            Task {
                _ = try? await webView.callAsyncJavaScript(MediaScripts.releaseSource,
                                                           arguments: ["id": id],
                                                           in: frame,
                                                           contentWorld: world)
            }
        }

        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: temporary.path, contents: nil)
        let handle = try FileHandle(forWritingTo: temporary)
        do {
            var offset = 0
            while offset < size {
                if MediaDownloadCenter.shared.isCancelled { throw MediaGrabberError.cancelled }
                let length = min(chunkSize, size - offset)
                let result = try await webView.callAsyncJavaScript(
                    MediaScripts.chunkSource,
                    arguments: ["id": id, "offset": offset, "length": length],
                    in: frame,
                    contentWorld: world
                )
                guard let base64 = result as? String, let data = Data(base64Encoded: base64), !data.isEmpty else {
                    throw MediaGrabberError.notMedia
                }
                try handle.write(contentsOf: data)
                offset += data.count
                progress(Double(offset) / Double(size))
            }
            try handle.close()
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
        return try finalize(temporary, item: item, mime: mime, suggestedName: nil)
    }

    // MARK: Files

    /// Moves a downloaded file to a folder of its own with a readable name and extension.
    private static func finalize(_ temporary: URL, item: PageMedia, mime: String, suggestedName: String?) throws -> URL {
        let ext = fileExtension(mime: mime, file: temporary, src: item.src, kind: item.kind)
        var base = ""
        if let suggestedName, !suggestedName.isEmpty {
            base = (suggestedName as NSString).deletingPathExtension
        } else if let url = URL(string: item.src), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            base = (url.lastPathComponent as NSString).deletingPathExtension
        }
        base = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if base.isEmpty || base.count > 80 || base == "/" {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            base = "\(item.kind == .video ? "Video" : "Image")-\(formatter.string(from: Date()))"
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Media", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let destination = folder.appendingPathComponent(base).appendingPathExtension(ext)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func fileExtension(mime: String, file: URL, src: String, kind: PageMedia.Kind) -> String {
        // The first bytes tell the real format, whatever the server says.
        if let handle = try? FileHandle(forReadingFrom: file) {
            let head = (try? handle.read(upToCount: 16)) ?? Data()
            try? handle.close()
            let bytes = [UInt8](head)
            func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
                bytes.count >= offset + prefix.count && Array(bytes[offset..<(offset + prefix.count)]) == prefix
            }
            if starts([0xFF, 0xD8, 0xFF]) { return "jpg" }
            if starts([0x89, 0x50, 0x4E, 0x47]) { return "png" }
            if starts([0x47, 0x49, 0x46, 0x38]) { return "gif" }
            if starts([0x52, 0x49, 0x46, 0x46]) && starts([0x57, 0x45, 0x42, 0x50], at: 8) { return "webp" }
            if starts([0x1A, 0x45, 0xDF, 0xA3]) { return "webm" }
            if starts([0x66, 0x74, 0x79, 0x70], at: 4) {
                let brand = String(bytes: bytes.count >= 12 ? Array(bytes[8..<12]) : [], encoding: .ascii) ?? ""
                if brand.hasPrefix("heic") || brand.hasPrefix("heix") || brand.hasPrefix("mif1") { return "heic" }
                if brand.hasPrefix("avif") { return "avif" }
                if brand.hasPrefix("qt") { return "mov" }
                return "mp4"
            }
        }
        if let type = UTType(mimeType: mime), let ext = type.preferredFilenameExtension {
            return ext == "jpeg" ? "jpg" : ext
        }
        let pathExt = (URL(string: src)?.pathExtension ?? "").lowercased()
        if !pathExt.isEmpty, pathExt.count <= 5 { return pathExt }
        return kind == .video ? "mp4" : "jpg"
    }

    private static func saveToPhotos(_ file: URL) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        let type = UTType(filenameExtension: file.pathExtension)
        let isVideo = type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true
        if !isVideo, type?.conforms(to: .image) != true { return false }
        if file.pathExtension.lowercased() == "svg" || file.pathExtension.lowercased() == "webm" { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: isVideo ? .video : .photo, fileURL: file, options: nil)
            }
            return true
        } catch {
            return false
        }
    }

    private static func exportToFiles(_ files: [URL]) {
        let picker = UIDocumentPickerViewController(forExporting: files, asCopy: true)
        _ = JavaScriptDialogs.present(picker)
    }

    // MARK: Long press

    /// Menu shown after long-pressing a picture or video on a page.
    static func showActions(for item: PageMedia, webView: WKWebView, frame: WKFrameInfo?) {
        let isVideo = item.kind == .video
        let sheet = UIAlertController(title: isVideo ? "Video" : "Picture", message: nil, preferredStyle: .actionSheet)
        sheet.addAction(UIAlertAction(title: isVideo ? "Save Video to Photos" : "Save to Photos", style: .default) { _ in
            Task { await save([item], from: webView, frame: frame, to: .photos) }
        })
        sheet.addAction(UIAlertAction(title: "Save to Files", style: .default) { _ in
            Task { await save([item], from: webView, frame: frame, to: .files) }
        })
        sheet.addAction(UIAlertAction(title: "Share\u{2026}", style: .default) { _ in
            Task { await save([item], from: webView, frame: frame, to: .share) }
        })
        if let url = URL(string: item.src), ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            sheet.addAction(UIAlertAction(title: "Copy Address", style: .default) { _ in
                UIPasteboard.general.url = url
                ToastCenter.shared.show("Address copied")
            })
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        if let popover = sheet.popoverPresentationController {
            popover.sourceView = webView
            popover.sourceRect = CGRect(x: webView.bounds.midX, y: webView.bounds.midY, width: 1, height: 1)
        }
        Haptics.tap()
        _ = JavaScriptDialogs.present(sheet)
    }
}

/// Downloads one file to disk with progress updates.
final class FileFetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var savedFile: URL?
    private var session: URLSession?
    private let lock = NSLock()

    init(onProgress: @escaping (Int64, Int64) -> Void) {
        self.onProgress = onProgress
    }

    func run(_ request: URLRequest, configuration: URLSessionConfiguration) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            self.continuation = continuation
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            lock.unlock()
            session.downloadTask(with: request).resume()
        }
    }

    func cancel() {
        lock.lock()
        let session = self.session
        lock.unlock()
        session?.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // The file is deleted when this method returns, so move it now.
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("media-\(UUID().uuidString)")
        if (try? FileManager.default.moveItem(at: location, to: destination)) != nil {
            lock.lock()
            savedFile = destination
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        let file = savedFile
        lock.unlock()
        session.finishTasksAndInvalidate()
        if let error {
            continuation?.resume(throwing: error)
        } else if let file, let response = task.response {
            continuation?.resume(returning: (file, response))
        } else {
            continuation?.resume(throwing: URLError(.cannotCreateFile))
        }
    }
}
