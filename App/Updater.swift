import AppKit
import ReviewCore

/// Updates from GitHub Releases. The app checks for a newer release now and then; installing
/// one downloads its zip, swaps the app bundle once we've quit, and opens the new version.
enum Updater {
    struct Release: Equatable {
        let version: String
        let page: URL
        /// The API URL of ReviewQueue.zip, which works for private repositories too.
        let asset: URL
    }

    enum UpdateError: Error { case download, notAnApp, cantReplace }

    static let repository = "bbereti/ReviewQueue"

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// The latest release when it's newer than this app. Nil when up to date, offline, or the
    /// token can't see the repository.
    static func newerRelease(token: String?) async -> Release? {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let page = (json["html_url"] as? String).flatMap(URL.init(string:)),
              let assets = json["assets"] as? [[String: Any]],
              let asset = (assets.first { $0["name"] as? String == "ReviewQueue.zip" }?["url"] as? String)
                .flatMap(URL.init(string:)),
              AppVersion.isNewer(tag, than: currentVersion) else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page, asset: asset)
    }

    /// Downloads and unpacks the release, then quits; a small script swaps the bundle and
    /// relaunches. If the swap fails, the old app is put back and opened.
    @MainActor static func install(_ release: Release, token: String?) async throws {
        let app = Bundle.main.bundleURL
        // E.g. still running from Downloads, where macOS runs apps from a read-only copy.
        guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError.cantReplace
        }

        var request = URLRequest(url: release.asset)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (zip, response) = try await URLSession.shared.download(for: request, delegate: DropAuthOnRedirect())
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError.download }

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ReviewQueue-\(release.version)")
        try? FileManager.default.removeItem(at: folder)
        let unzip = try Process.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments: ["-x", "-k", zip.path, folder.path])
        unzip.waitUntilExit()
        let new = folder.appendingPathComponent("ReviewQueue.app")
        guard unzip.terminationStatus == 0, Bundle(url: new)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw UpdateError.notAnApp
        }

        let swap = """
            while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
            mv "$2" "$2.old" && { mv "$3" "$2" || mv "$2.old" "$2"; }
            rm -rf "$2.old" "$4"
            open "$2"
            """
        _ = try Process.run(URL(fileURLWithPath: "/bin/sh"), arguments: [
            "-c", swap, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path, new.path, folder.path,
        ])
        NSApp.terminate(nil)
    }
}

/// GitHub redirects asset downloads to storage that rejects our GitHub token, so it's dropped there.
private final class DropAuthOnRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        var request = request
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        return request
    }
}

extension ReviewStore {
    /// At most every 6 hours, after a refresh. Not in debug builds, whose version is a placeholder.
    func checkForUpdate() async {
        #if !DEBUG
        guard !isDemo, Date.now.timeIntervalSince(lastUpdateCheck ?? .distantPast) > 6 * 3600 else { return }
        lastUpdateCheck = .now
        update = await Updater.newerRelease(token: await TokenProvider.resolve().token)
        #endif
    }

    /// Falls back to the release page when it can't update in place.
    func installUpdate() async {
        guard let update, !isUpdating else { return }
        isUpdating = true
        defer { isUpdating = false }
        do {
            try await Updater.install(update, token: await TokenProvider.resolve().token)
        } catch {
            NSWorkspace.shared.open(update.page)
        }
    }
}
