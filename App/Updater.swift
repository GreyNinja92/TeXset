import AppKit
import TeXsurdCore

/// Asks GitHub for the latest release, from the menu or about once a day, and offers its page.
/// Nothing is downloaded or installed, and nothing about the user is sent.
@MainActor
final class Updater {
    static let shared = Updater()
    static let repository = "GreyNinja92/TeXsurd"

    private let defaults = UserDefaults.standard
    private var isChecking = false

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private var latestReleaseURL: URL {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["TEXSURD_UPDATE_URL"].flatMap(URL.init(string:)) { return test }
        #endif
        return URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest")!
    }

    /// The daily check, made when the app comes to the front so it never interrupts other work.
    func checkIfDue() {
        guard Preferences.shared.checksForUpdates else { return }
        let last = defaults.object(forKey: "LastUpdateCheck") as? Date ?? .distantPast
        // A date in the future means the clock was changed.
        guard !(0..<86_400).contains(Date().timeIntervalSince(last)) else { return }
        Task { await check(userInitiated: false) }
    }

    func check(userInitiated: Bool) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let release = try await latestRelease()
            defaults.set(Date(), forKey: "LastUpdateCheck")
            if release.isNewer(than: currentVersion) {
                if userInitiated || (NSApp.isActive && defaults.string(forKey: "SkippedVersion") != release.version) { offer(release) }
            } else if userInitiated {
                show("TeXsurd is up to date", "Version \(currentVersion) is the latest version.")
            }
        } catch {
            if userInitiated { show("TeXsurd couldn’t check for updates", error.localizedDescription) }
        }
    }

    private struct UnexpectedAnswer: LocalizedError {
        var errorDescription: String? { "GitHub didn’t return the latest version. Try again later." }
    }

    private func latestRelease() async throws -> ReleaseInfo {
        var request = URLRequest(url: latestReleaseURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: request)
        if let status = (response as? HTTPURLResponse)?.statusCode, status != 200 { throw UnexpectedAnswer() }
        guard let release = ReleaseInfo(json: data, repository: Self.repository) else { throw UnexpectedAnswer() }
        return release
    }

    private func offer(_ release: ReleaseInfo) {
        let alert = NSAlert()
        alert.messageText = "TeXsurd \(release.version) is available"
        alert.informativeText = "You have version \(currentVersion). The download page opens in your browser."
        alert.addButton(withTitle: "Open Download Page")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        switch alert.runModal() {
        case .alertFirstButtonReturn: NSWorkspace.shared.open(release.page)
        case .alertThirdButtonReturn: defaults.set(release.version, forKey: "SkippedVersion")
        default: break
        }
    }

    private func show(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }
}
