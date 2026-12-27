import AppKit
import CryptoKit
import Foundation
import Security

/// Looks for new releases on GitHub, and replaces the app with one when asked to.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle, checking, upToDate, installing
        case failed(String)
    }

    struct Release: Equatable {
        let version: String
        let page: URL
        let download: URL
        let sha256: String
    }

    @Published private(set) var available: Release?
    @Published private(set) var state: State = .idle

    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    private static let latest = URL(string: "https://api.github.com/repos/AdamSzakal/matchday/releases/latest")!
    private static let assetName = "Matchday-app.zip"
    private static let notifiedKey = "notifiedUpdate"

    private var loop: Task<Void, Never>?
    private var lastCheck = Date.distantPast

    /// Checks every hour. Looks at the clock more often than that, as sleeping
    /// tasks stand still while the Mac sleeps. A failed check is retried in five minutes.
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                if let self = self, Date().timeIntervalSince(self.lastCheck) >= 3600 {
                    await self.check(quietly: true)
                }
                try? await Task.sleep(nanoseconds: 300_000_000_000)
            }
        }
    }

    /// `quietly` is for checks nobody asked for: they don't report being up to date or offline.
    func check(quietly: Bool = false) async {
        guard state != .checking, state != .installing else { return }
        let before = state
        if !quietly { state = .checking }
        do {
            let release = try await Self.latestRelease()
            lastCheck = Date()
            guard state != .installing else { return }
            available = release.flatMap { Self.isNewer($0.version, than: currentVersion) ? $0 : nil }
            state = quietly ? before : (available == nil ? .upToDate : .idle)
            notify()
        } catch {
            if !quietly { state = .failed("Couldn't check for updates") }
        }
    }

    /// Downloads the release, puts it in this app's place and restarts.
    func install() async {
        guard let release = available, state != .installing else { return }
        state = .installing
        do {
            let app = try Self.replaceableApp()
            // On the app's own disk, so that the swap is a rename.
            let folder = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true
            )
            defer { try? FileManager.default.removeItem(at: folder) }
            let update = try await Self.download(release, to: folder)
            _ = try FileManager.default.replaceItemAt(app, withItemAt: update)
            try Self.reopenAfterQuit(app)
            NSApp.terminate(nil)
        } catch let error as UpdateError {
            state = .failed(error.message)
        } catch {
            state = .failed("Couldn't install the update")
        }
    }

    /// One notification per release. The notice in the app stays until it is installed.
    private func notify() {
        guard let version = available?.version,
              UserDefaults.standard.string(forKey: Self.notifiedKey) != version else { return }
        UserDefaults.standard.set(version, forKey: Self.notifiedKey)
        Notifier.send(
            id: Notifier.updatePrefix + version, title: "Update available",
            body: "Matchday \(version) is ready to install.", image: nil
        )
    }

    // MARK: Steps

    private struct UpdateError: Error {
        let message: String
    }

    private struct ReleaseDTO: Decodable {
        struct Asset: Decodable {
            let name: String
            let digest: String?
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let assets: [Asset]
    }

    /// Nil while a release has no app attached. Drafts and pre-releases are never returned.
    private static func latestRelease() async throws -> Release? {
        let dto = try JSONDecoder().decode(ReleaseDTO.self, from: try await fetch(latest))
        let prefix = "sha256:"
        guard let asset = dto.assets.first(where: { $0.name == assetName }),
              let digest = asset.digest, digest.hasPrefix(prefix) else { return nil }
        return Release(
            version: dto.tag_name.hasPrefix("v") ? String(dto.tag_name.dropFirst()) : dto.tag_name,
            page: dto.html_url,
            download: asset.browser_download_url,
            sha256: String(digest.dropFirst(prefix.count))
        )
    }

    private static func fetch(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    /// Where the running app is installed.
    private static func replaceableApp() throws -> URL {
        let app = originalLocation(of: Bundle.main.bundleURL)
        let files = FileManager.default
        guard !isHiddenCopy(app), files.isWritableFile(atPath: app.path),
              files.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError(message: "Can't replace the app. Download it from GitHub")
        }
        return app
    }

    /// macOS can run a downloaded app from a hidden read-only copy, even one that is in Applications.
    private static func isHiddenCopy(_ app: URL) -> Bool { app.path.contains("/AppTranslocation/") }

    /// The app that a hidden copy was made from. Security has a function for this, but no header for it.
    private static func originalLocation(of app: URL) -> URL {
        typealias Lookup = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard isHiddenCopy(app),
              let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL"),
              let original = unsafeBitCast(symbol, to: Lookup.self)(app as CFURL, nil) else { return app }
        return original.takeRetainedValue() as URL
    }

    /// Returns the unpacked app, once it is known to be intact, the right one and able to run here.
    private static func download(_ release: Release, to folder: URL) async throws -> URL {
        guard let data = try? await fetch(release.download) else {
            throw UpdateError(message: "Couldn't download the update")
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard digest == release.sha256 else { throw UpdateError(message: "The download was damaged") }

        let zip = folder.appendingPathComponent(assetName)
        try data.write(to: zip)
        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path])

        let app = folder.appendingPathComponent("Matchday.app")
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info["CFBundleShortVersionString"] as? String == release.version,
              hasValidSignature(app) else {
            throw UpdateError(message: "The update isn't valid")
        }
        let system = ProcessInfo.processInfo.operatingSystemVersion
        let needed = info["LSMinimumSystemVersion"] as? String ?? "0"
        guard !isNewer(needed, than: "\(system.majorVersion).\(system.minorVersion)") else {
            throw UpdateError(message: "The update needs macOS \(needed)")
        }
        return app
    }

    /// The app is signed without a developer account, so this shows that it is whole, not who made it.
    private static func hasValidSignature(_ app: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code = code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status == 0 else { throw UpdateError(message: "Couldn't unpack the update") }
    }

    /// Leaves a small script behind, as an app can't start itself again.
    private static func reopenAfterQuit(_ app: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path
        ]
        try process.run()
    }
}
