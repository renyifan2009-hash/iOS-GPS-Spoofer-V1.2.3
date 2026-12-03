import Foundation
import Observation
import PhoneOnlyCore
import UIKit

/// Tells the person when a newer version of AnyWhere is out, and gets it with
/// one tap: SideStore installs the new IPA over this copy when it installed
/// this one, keeping everything set up (`UpdatePath`); otherwise the release
/// page. Every few hours at most it asks GitHub for the newest release and
/// compares its tag with the VERSION this app was built from. (A check that
/// never got through, with no signal say, is tried again within the hour: see
/// `UpdateSchedule`.) Where it asks is `Repository.slug`.
///
/// It sends nothing about the person or the iPhone. No network, a GitHub
/// limit, or an odd answer shows nothing, never an error. The notice can be
/// dismissed, and comes back only for a release newer than the dismissed one.
@MainActor
@Observable
final class UpdateChecker {
    enum State: Equatable {
        case idle
        /// A newer release is out. The string is its version, for the notice.
        case available(String)
    }

    private(set) var state: State = .idle

    /// The VERSION this build was made from (stamped in by project.yml).
    let current = BuildVersion.version
    /// The page to open to get the newest version.
    let releaseURL = URL(string: Repository.releasesLatestURL)!

    private static let lastCheckKey = "update.lastCheck"
    private static let lastOutcomeKey = "update.lastOutcome"
    private static let lastLatestKey = "update.lastLatestTag"
    private static let dismissedKey = "update.dismissedRelease"

    var updateAvailable: Bool {
        if case .available = state { return true }
        return false
    }

    /// A check someone asked for in Settings is under way.
    private(set) var checking = false
    /// What that check found, when it found no update: for the Settings row.
    private(set) var checkNote: String?

    /// The newest release's tag, as GitHub last gave it ("v2.6.9").
    private var latestTag: String? {
        #if DEBUG
        if let pretend = UserDefaults.standard.string(forKey: "SpoofRemotePretendUpdate"), !pretend.isEmpty {
            return "v\(pretend)"
        }
        #endif
        return UserDefaults.standard.string(forKey: Self.lastLatestKey)
    }

    /// Get the newer version: SideStore installs its IPA (over this copy, when SideStore installed this one),
    /// or, without SideStore, the release page opens.
    func startUpdate() {
        switch SideStore.updatePath {
        case .sideStoreInPlace, .sideStoreNewCopy:
            if let tag = latestTag, let ipa = Repository.ipaURL(tag: tag) {
                SideStore.install(ipa: ipa, otherwise: releaseURL)
            } else {
                UIApplication.shared.open(releaseURL)
            }
        case .releasePage:
            UIApplication.shared.open(releaseURL)
        }
    }

    /// Ask GitHub now, because the person asked (Settings ▸ Check for Updates). Shows even a release
    /// they dismissed, and says when there's nothing newer.
    func checkNow() async {
        guard !checking else { return }
        checking = true
        checkNote = nil
        defer { checking = false }
        UserDefaults.standard.removeObject(forKey: Self.dismissedKey)
        applyStored()
        switch await check() {
        case .noConnection:
            checkNote = "Couldn't reach GitHub"
        case .nothing:
            checkNote = updateAvailable ? nil : "Couldn't tell"
        case .tag:
            checkNote = updateAvailable ? nil : "Up to date"
        }
    }

    /// The newer version to show, like "2.4.0".
    var latestVersion: String? {
        if case .available(let version) = state { return version }
        return nil
    }

    init() {
        #if DEBUG
        // For screenshots: `-SpoofRemotePretendUpdate 9.9.9` pretends a newer
        // release is out, so the notice shows without the network.
        if let pretend = UserDefaults.standard.string(forKey: "SpoofRemotePretendUpdate"), !pretend.isEmpty {
            state = .available(Self.display(pretend))
        }
        #endif
    }

    /// Show a notice from what we already know, then, at most once a day, ask
    /// GitHub again. Safe to call on every appearance.
    func checkIfDue() {
        #if DEBUG
        if case .available = state { return }  // keep a pretended notice
        #endif
        applyStored()
        let defaults = UserDefaults.standard
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date
        let outcome = defaults.string(forKey: Self.lastOutcomeKey).flatMap(UpdateSchedule.Outcome.init(rawValue:))
        // A day after GitHub answered, but only an hour after a check that never got through.
        guard UpdateSchedule.isDue(lastCheck: last, outcome: outcome, now: Date()) else { return }
        Task { await check() }
    }

    /// The request under way, if any: an automatic check and one asked for in Settings share it, so a slower,
    /// older answer can't land after a newer one and put back an older tag.
    private var inFlight: Task<Answer, Never>?

    /// Ask GitHub now (or wait for the request already under way) and update the notice.
    @discardableResult
    func check() async -> Answer {
        if let inFlight { return await inFlight.value }
        let request = Task { await self.askGitHub() }
        inFlight = request
        defer { inFlight = nil }
        return await request.value
    }

    private func askGitHub() async -> Answer {
        let answer = await Self.latestRelease()
        let defaults = UserDefaults.standard
        defaults.set(Date(), forKey: Self.lastCheckKey)
        switch answer {
        case .noConnection:
            // It says nothing about releases, so it must not count as a check.
            defaults.set(UpdateSchedule.Outcome.noConnection.rawValue, forKey: Self.lastOutcomeKey)
        case .nothing:
            // GitHub answered without a release: leave what we had, say nothing new.
            defaults.set(UpdateSchedule.Outcome.answered.rawValue, forKey: Self.lastOutcomeKey)
        case .tag(let latest):
            defaults.set(UpdateSchedule.Outcome.answered.rawValue, forKey: Self.lastOutcomeKey)
            defaults.set(latest, forKey: Self.lastLatestKey)
            applyStored()
        }
        return answer
    }

    /// Hide the notice and remember this release, so it only comes back for a
    /// newer one.
    func dismiss() {
        guard case .available(let version) = state else { return }
        UserDefaults.standard.set(version, forKey: Self.dismissedKey)
        state = .idle
    }

    /// Set the state from the last tag GitHub gave and what's been dismissed.
    private func applyStored() {
        let latest = UserDefaults.standard.string(forKey: Self.lastLatestKey)
        let dismissed = UserDefaults.standard.string(forKey: Self.dismissedKey)
        if ReleaseUpdate.shouldShow(latest: latest, current: current, dismissed: dismissed), let latest {
            state = .available(Self.display(latest))
        } else {
            state = .idle
        }
    }

    /// A tag as a plain version for the notice ("v2.4.0" -> "2.4.0").
    private static func display(_ tag: String) -> String {
        ReleaseVersion(tag).map(String.init(describing:)) ?? tag
    }

    enum Answer {
        /// The newest published release's tag.
        case tag(String)
        /// GitHub answered, but not with a release: none yet (404), a limit (403), or something odd.
        case nothing
        /// No answer at all: offline, or the request failed on the way.
        case noConnection
    }

    /// GitHub's newest published release. Sends only a generic User-Agent
    /// (GitHub requires one); nothing about the person.
    private static func latestRelease() async -> Answer {
        guard let url = URL(string: Repository.latestReleaseAPI) else { return .nothing }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SpoofRemote", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .noConnection
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String, !tag.isEmpty else { return .nothing }
        return .tag(tag)
    }
}
