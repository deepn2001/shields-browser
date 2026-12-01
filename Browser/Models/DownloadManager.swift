import UIKit
import WebKit

/// Saves downloads from web pages, then opens the share sheet so the file can be
/// saved to Photos or Files, or sent to another app.
@MainActor
final class DownloadManager: NSObject, WKDownloadDelegate {
    static let shared = DownloadManager()

    private var destinations: [ObjectIdentifier: URL] = [:]

    private var folder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Downloads", isDirectory: true)
    }

    func track(_ download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload,
                  decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = suggestedFilename.isEmpty ? "download" : suggestedFilename
        var destination = folder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: destination.path) {
            // Keep each download in its own folder so the original file name is kept.
            let unique = folder.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try? FileManager.default.createDirectory(at: unique, withIntermediateDirectories: true)
            destination = unique.appendingPathComponent(name)
        }
        destinations[ObjectIdentifier(download)] = destination
        return destination
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = destinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        Self.share([file])
    }

    /// Opens the share sheet (Save Image, Save to Files, other apps…).
    static func share(_ items: [Any]) {
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = sheet.popoverPresentationController,
           let view = UIApplication.shared.connectedScenes
               .compactMap({ $0 as? UIWindowScene })
               .flatMap({ $0.windows })
               .first(where: { $0.isKeyWindow }) {
            popover.sourceView = view
            popover.sourceRect = CGRect(x: view.bounds.midX, y: view.bounds.maxY - 80, width: 1, height: 1)
        }
        _ = JavaScriptDialogs.present(sheet)
    }

    /// Writes data to a temporary file with a readable name, for sharing.
    static func temporaryFile(named name: String, data: Data) -> URL? {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Shared", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let file = folder.appendingPathComponent(safe.isEmpty ? "Page" : safe)
            try data.write(to: file)
            return file
        } catch {
            return nil
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        destinations.removeValue(forKey: ObjectIdentifier(download))
        let alert = UIAlertController(title: "Download Failed",
                                      message: error.localizedDescription,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        _ = JavaScriptDialogs.present(alert)
    }
}
