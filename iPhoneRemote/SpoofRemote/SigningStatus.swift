import Foundation
import UIKit
import PhoneOnlyCore

/// A sideloaded app signed with a free Apple ID stops opening after 7 days. This reads the app's own
/// provisioning profile to know when, so AnyWhere can warn a day ahead and send the person to SideStore,
/// which refreshes it on the iPhone (no computer), by itself in the background or from a Shortcuts
/// automation.
enum SigningStatus {
    /// When this install's signing runs out. Nil for App Store / TestFlight builds, the Simulator, or a
    /// profile that can't be read.
    static let expiry: Date? = readExpiry()

    static var daysLeft: Int? {
        guard let expiry else { return nil }
        return Calendar.current.dateComponents([.day], from: Date(), to: expiry).day
    }

    /// Two days or less: worth a notice on the main card.
    static var isEndingSoon: Bool {
        guard let expiry else { return false }
        return expiry.timeIntervalSinceNow < 2 * 24 * 3600
    }

    /// "Signed until Fri 14 Nov, 9:41 · 3 days left".
    static var summary: String? {
        guard let expiry else { return nil }
        let date = expiry.formatted(date: .abbreviated, time: .shortened)
        guard let days = daysLeft else { return "Signed until \(date)" }
        if expiry < Date() { return "Signing ended \(date)" }
        let left = days < 1 ? "less than a day left" : days == 1 ? "1 day left" : "\(days) days left"
        return "Signed until \(date) · \(left)"
    }

    private static func readExpiry() -> Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        // The profile is a signed (CMS) envelope with a plain XML plist inside.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let xml = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let plist = try? PropertyListSerialization.propertyList(from: xml, format: nil) as? [String: Any] else {
            return nil
        }
        return plist["ExpirationDate"] as? Date
    }
}

/// SideStore installs and refreshes sideloaded apps on the iPhone itself, with the same pairing file and
/// LocalDevVPN that AnyWhere's iPhone-only mode uses. Links from its URL handler
/// (SideStore/SideStore, SideStore/DeepLinks/URLHandler.swift).
@MainActor
enum SideStore {
    /// AnyWhere's source: SideStore checks it for updates and installs them. Each release publishes it.
    static let sourceURL = "https://github.com/renyifan2009-hash/iOS-GPS-Spoofer-V1.2.3/releases/latest/download/source.json"
    static let website = URL(string: "https://sidestore.io")!

    static var isInstalled: Bool {
        #if DEBUG
        if pretend != nil { return true }
        #endif
        return UIApplication.shared.canOpenURL(URL(string: "sidestore://")!)
    }

    /// SideStore (or AltStore) signed and installed this copy of AnyWhere, so it can install a new version over it.
    static var installedThisApp: Bool {
        #if DEBUG
        if let pretend { return pretend == "inPlace" }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: SideStoreLink.signedByKey) != nil
    }

    /// How a new version of AnyWhere gets onto this iPhone.
    static var updatePath: UpdatePath {
        UpdatePath.choose(sideStoreInstalled: isInstalled, installedBySideStore: installedThisApp)
    }

    #if DEBUG
    /// For screenshots in the Simulator, which has no SideStore: `-SpoofRemotePretendSideStore inPlace|newCopy`.
    private static var pretend: String? {
        UserDefaults.standard.string(forKey: "SpoofRemotePretendSideStore").flatMap { $0.isEmpty ? nil : $0 }
    }
    #endif

    /// Add AnyWhere's source to SideStore, so new versions show up there.
    static func addSource() {
        guard let source = URL(string: sourceURL), let url = SideStoreLink.addSource(source) else { return }
        UIApplication.shared.open(url) { opened in
            if !opened { UIApplication.shared.open(website) }
        }
    }

    /// Have SideStore download, sign and install this IPA (over the copy it installed, when it did).
    /// If SideStore doesn't open, `otherwise` does: the release page.
    static func install(ipa: URL, otherwise: URL) {
        guard let url = SideStoreLink.install(ipa: ipa) else {
            UIApplication.shared.open(otherwise)
            return
        }
        UIApplication.shared.open(url) { opened in
            if !opened { UIApplication.shared.open(otherwise) }
        }
    }

    /// Open SideStore (to tap Refresh All).
    static func open() {
        UIApplication.shared.open(URL(string: "sidestore://")!) { opened in
            if !opened { UIApplication.shared.open(website) }
        }
    }

    /// Ask SideStore for this iPhone's pairing file. SideStore answers with
    /// `anywhere://pairingFile?data=<base64>` (a newer SideStore feature; older ones ignore it).
    static func requestPairingFile() {
        UIApplication.shared.open(URL(string: "sidestore://pairing?urlname=anywhere")!) { opened in
            if !opened { UIApplication.shared.open(website) }
        }
    }
}
