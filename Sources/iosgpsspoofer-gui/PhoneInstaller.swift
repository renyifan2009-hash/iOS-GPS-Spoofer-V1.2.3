import AppKit
import Foundation
import Observation
import PhoneOnlyCore
import SpooferCore

/// "Set Up AnyWhere on iPhone…": gets the iPhone app, checks it is the real one, and hands it to
/// the signing tool the person already has. It never signs anything and never sees an Apple ID.
@MainActor
@Observable
final class PhoneInstaller {
    static let shared = PhoneInstaller()

    enum Step: Equatable {
        case idle
        case downloading(String)
        case ready(Downloaded)
        case failed(String)
    }

    struct Downloaded: Equatable {
        let url: URL
        let info: PhoneApp.Info
        /// True when the release's checksum file matched; false when the release had none to check against.
        let checksumVerified: Bool
    }

    /// What is on the connected iPhone.
    enum OnPhone: Equatable {
        case unknown
        case checking
        case notInstalled
        case installed(String)
        /// An older one than this Mac app expects: the guide installs the new one over it.
        case outdated(String)
        case unreadable
    }

    /// Apple's developer support on the iPhone. Without it, Start Here on the iPhone fails, and the
    /// iPhone drops it whenever it restarts, so the guide's last step loads it.
    enum Support: Equatable {
        case notYet
        case loading
        case ready
        case failed(String)
    }

    var isPresented = false
    var support: Support = .notYet
    var reinstalling = false
    var step: Step = .idle
    var onPhone: OnPhone = .unknown
    var sideloaders: [PhoneApp.Sideloader] = []

    /// Which iPhone `onPhone` is about, and whether a read is running.
    @ObservationIgnored private var checkedUDID: String?
    @ObservationIgnored private var isReading = false
    /// The iPhone developer support was last loaded on; nil once it has been unplugged, since it may
    /// have restarted.
    @ObservationIgnored private var supportUDID: String?

    private init() {}

    /// Everything the guide decides its steps from.
    func guideInputs(_ model: AppModel) -> PhoneSetupGuide.Inputs {
        var inputs = PhoneSetupGuide.Inputs()
        inputs.helperInstalled = model.pmd != nil
        if let device = model.selectedDevice {
            inputs.connected = true
            inputs.trusted = device.isTrusted
            inputs.iOS = device.productVersion
            inputs.developerMode = model.developerModeEnabled
        }
        inputs.hasSigningTool = !sideloaders.isEmpty
        if case .ready = step { inputs.hasDownload = true }
        if case .installed = onPhone { inputs.isOnPhone = true }
        inputs.reinstalling = reinstalling
        return inputs
    }

    /// While the window is open: notice a signing tool that was just installed, another iPhone, and
    /// AnyWhere arriving on it, so the steps tick themselves off.
    func watch() async {
        #if DEBUG
        if DebugSnapshot.isOn, DebugSnapshot.demo != "phone-install-live" { return }   // a posed picture
        #endif
        var round = 0
        while !Task.isCancelled {
            let found = PhoneApp.installedSideloaders()
            if found.map(\.appURL) != sideloaders.map(\.appURL) { sideloaders = found }
            let anotherPhone = AppModel.shared.selectedUDID != checkedUDID
            // The app list takes the iPhone a moment, so that is read every other time.
            if anotherPhone || (round.isMultiple(of: 2) && !guideInputs(.shared).isOnPhone) { refreshOnPhone() }
            if AppModel.shared.selectedDevice == nil {
                supportUDID = nil
            } else if supportUDID != AppModel.shared.selectedUDID, PhoneSetupGuide.current(guideInputs(.shared)) == .finish {
                loadSupport()
            }
            round += 1
            try? await Task.sleep(for: .seconds(3))
        }
    }

    func open() {
        sideloaders = PhoneApp.installedSideloaders()
        if case .failed = step { step = .idle }
        forgetMissingDownload()
        checkedUDID = nil       // read the iPhone afresh
        supportUDID = nil
        reinstalling = false
        isPresented = true
    }

    /// Which AnyWhere is on the plugged-in iPhone, if any (the same read the update banner uses).
    func refreshOnPhone() {
        let model = AppModel.shared
        guard let pmd = model.pmd, let device = model.selectedDevice, device.isTrusted else {
            checkedUDID = nil
            // Unplugged after AnyWhere landed on it: it's still there.
            if model.selectedDevice == nil, case .installed = onPhone { return }
            onPhone = .unknown
            return
        }
        if isReading { return }
        isReading = true
        let udid = device.udid
        if checkedUDID != udid { onPhone = .checking }
        checkedUDID = udid
        Task.detached(priority: .utility) {
            let result: OnPhone
            do {
                if let version = try pmd.installedSpoofRemoteVersion(udid: udid) {
                    result = version < SpoofRemote.expected ? .outdated(version.displayString) : .installed(version.displayString)
                } else {
                    result = .notInstalled
                }
            } catch {
                result = .unreadable
            }
            await MainActor.run {
                let installer = PhoneInstaller.shared
                installer.isReading = false
                // The iPhone may have been swapped while this ran.
                guard AppModel.shared.selectedUDID == udid else { return }
                if installer.onPhone != result { installer.onPhone = result }
                // Not there yet, and the window is open for just that: get the app without another click.
                let inputs = installer.guideInputs(.shared)
                if installer.isPresented, installer.step == .idle, !inputs.isOnPhone, PhoneSetupGuide.need(inputs) == nil {
                    installer.fetch()
                }
            }
        }
    }

    func loadSupport() {
        let model = AppModel.shared
        guard support != .loading, let pmd = model.pmd, let device = model.selectedDevice, device.isTrusted else { return }
        let udid = device.udid
        supportUDID = udid
        support = .loading
        Task.detached(priority: .userInitiated) {
            let result: Support
            do {
                try pmd.loadDeveloperSupport(udid: udid)
                result = .ready
            } catch {
                result = .failed(SpoofSession.firstLine(of: error))
            }
            await MainActor.run {
                PhoneInstaller.shared.support = result
                if result == .ready {
                    AppModel.shared.developerSupportReady.insert(udid)
                } else if case .failed(let message) = result {
                    AppModel.shared.appendLog("Couldn't load Apple's developer support: \(message)", level: .warning)
                }
            }
        }
    }

    /// It stopped opening after its 7 days: go back to installing it.
    func installAgain() {
        reinstalling = true
        forgetMissingDownload()
        if case .ready = step { return }
        fetch()
    }

    /// The downloaded file may have been thrown away since: then it has to be downloaded again.
    private func forgetMissingDownload() {
        if case .ready(let downloaded) = step, !FileManager.default.fileExists(atPath: downloaded.url.path) { step = .idle }
    }

    // MARK: - Getting the app

    /// Download the iPhone app from the newest release, check it, and keep it in Downloads.
    func fetch() {
        if case .downloading = step { return }
        step = .downloading("Downloading AnyWhere for the iPhone…")
        Task {
            do {
                let downloaded = try await Self.download()
                step = .ready(downloaded)
                AppModel.shared.appendLog("Downloaded \(downloaded.url.lastPathComponent) (\(downloaded.info.version), build \(downloaded.info.build)).",
                                          level: .success)
            } catch {
                let message = (error as? PhoneInstallError)?.description ?? SpoofSession.firstLine(of: error)
                step = .failed(message)
                AppModel.shared.appendLog("Couldn't get the iPhone app: \(message)", level: .warning)
            }
        }
    }

    nonisolated private static func download() async throws -> Downloaded {
        let checksums = await fetchChecksums()
        var lastError: Error = PhoneInstallError.noRelease
        for name in PhoneApp.assetNames {
            guard let url = PhoneApp.downloadURL(asset: name) else { continue }
            do {
                let (temporary, response) = try await URLSession.shared.download(from: url)
                defer { try? FileManager.default.removeItem(at: temporary) }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                    lastError = PhoneInstallError.noRelease
                    continue
                }
                var verified = false
                if let checksums, let expected = PhoneApp.expectedChecksum(for: name, inChecksumFile: checksums) {
                    let actual = try PhoneApp.sha256(ofFileAt: temporary)
                    guard actual == expected else { throw PhoneInstallError.checksumMismatch }
                    verified = true
                }
                let info = try PhoneApp.verify(ipa: temporary)
                let destination = try place(temporary, version: info.version)
                return Downloaded(url: destination, info: info, checksumVerified: verified)
            } catch let error as PhoneApp.Problem {
                throw PhoneInstallError.problem(error)
            } catch let error as PhoneInstallError {
                throw error
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    nonisolated private static func fetchChecksums() async -> String? {
        guard let url = PhoneApp.downloadURL(asset: PhoneApp.checksumsName),
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Into Downloads, where people look, under a name that says what it is.
    nonisolated private static func place(_ temporary: URL, version: String) throws -> URL {
        let fm = FileManager.default
        let folder = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let safeVersion = version.filter { $0.isNumber || $0 == "." }
        let destination = folder.appendingPathComponent("AnyWhere\(safeVersion.isEmpty ? "" : " " + safeVersion).ipa")
        try? fm.removeItem(at: destination)
        try fm.copyItem(at: temporary, to: destination)
        return destination
    }

    // MARK: - Handing it on

    func reveal(_ downloaded: Downloaded) {
        NSWorkspace.shared.activateFileViewerSelecting([downloaded.url])
    }

    /// Open the file in the signing tool, which asks the person for their Apple ID itself.
    func open(_ downloaded: Downloaded, with sideloader: PhoneApp.Sideloader) {
        let configuration = NSWorkspace.OpenConfiguration()
        let url = downloaded.url
        let name = sideloader.name
        guard sideloader.takesFiles else {
            NSWorkspace.shared.openApplication(at: sideloader.appURL, configuration: configuration)
            return
        }
        // The handler runs on a system queue, so it must not be main-actor isolated itself.
        NSWorkspace.shared.open([url], withApplicationAt: sideloader.appURL, configuration: configuration) { @Sendable _, error in
            guard error != nil else { return }
            // The tool didn't take the file: show it, so it can be dragged in.
            Task { @MainActor in
                NSWorkspace.shared.activateFileViewerSelecting([url])
                AppModel.shared.showToast(Toast(symbol: "arrow.up.doc", title: "Drag the file into \(name)",
                                                subtitle: "It's selected in Finder.", style: .info), duration: 6)
            }
        }
    }
}

enum PhoneInstallError: Error, CustomStringConvertible {
    case noRelease
    case checksumMismatch
    case problem(PhoneApp.Problem)

    var description: String {
        switch self {
        case .noRelease:
            return "There's no iPhone app on the newest release yet. Check the Releases page, or build it with Xcode (see docs/IPHONE-REMOTE.md)."
        case .checksumMismatch:
            return "The download doesn't match the release's checksum, so it was thrown away. Try again."
        case .problem(let problem):
            return problem.description
        }
    }
}
