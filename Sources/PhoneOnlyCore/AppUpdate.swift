import Foundation

/// Updating the iPhone app. A sideloaded app can't install itself, and SideStore only installs new versions
/// when asked (its background refresh only renews the 7-day signing). So when a release is out, AnyWhere hands
/// SideStore the new IPA with one tap. SideStore signs it and installs it over the copy it installed before,
/// which keeps that copy's data: the pairing file, the developer image, settings and saved places.
extension Repository {
    /// The iPhone app's file in every release (the release job in .github/workflows/ci.yml uploads it).
    public static let ipaName = "AnyWhere.ipa"

    /// The iPhone app of one release, like tag "v2.6.9". Nil without a tag.
    public static func ipaURL(tag: String) -> URL? {
        let tag = tag.trimmingCharacters(in: .whitespaces)
        guard !tag.isEmpty, let escaped = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        return URL(string: "https://github.com/\(slug)/releases/download/\(escaped)/\(ipaName)")
    }
}

/// Links SideStore answers (SideStore/SideStore, SideStore/DeepLinks/URLHandler.swift, in 0.6.4 and later).
public enum SideStoreLink {
    /// `sidestore://install?url=…`: SideStore downloads the IPA, signs it and installs it.
    public static func install(ipa: URL) -> URL? { link("install", url: ipa) }

    /// `sidestore://source?url=…`: SideStore adds the source, so new versions show up in it too.
    public static func addSource(_ source: URL) -> URL? { link("source", url: source) }

    private static func link(_ host: String, url: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "sidestore"
        components.host = host
        components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
        return components.url
    }

    /// SideStore (and AltStore, which it came from) writes this into the Info.plist of every app it signs:
    /// the app's original bundle ID. Its copy of an app has a bundle ID of its own (the original plus the
    /// Apple ID's team), so only a copy that has this key is one SideStore can update in place.
    public static let signedByKey = "ALTBundleIdentifier"
}

/// How a new version gets onto this iPhone.
public enum UpdatePath: Equatable, Sendable {
    /// SideStore installed this copy: it installs the new version over it, and everything set up stays. (That
    /// needs SideStore to still sign with the Apple ID it used then; with another one its copy gets another
    /// bundle ID. AnyWhere can't see SideStore's account, and changing it means reinstalling every app anyway.)
    case sideStoreInPlace
    /// SideStore is on the iPhone but this copy came another way: SideStore installs a second copy, set up once.
    case sideStoreNewCopy
    /// No SideStore: download it from the release page and sideload it again.
    case releasePage

    public static func choose(sideStoreInstalled: Bool, installedBySideStore: Bool) -> UpdatePath {
        guard sideStoreInstalled else { return .releasePage }
        return installedBySideStore ? .sideStoreInPlace : .sideStoreNewCopy
    }

    /// The update notice's words for `version`, like "2.6.9".
    public func notice(version: String) -> String {
        switch self {
        case .sideStoreInPlace:
            "Tap Update and SideStore installs \(version) over this one. Your pairing file and settings stay."
        case .sideStoreNewCopy:
            "SideStore can install \(version). This copy didn't come from SideStore, so you'll set the new one up "
                + "once. After that, every update is one tap."
        case .releasePage:
            "Reinstall AnyWhere \(version) from the release page. Install it with SideStore once and later "
                + "updates are one tap."
        }
    }

    public var button: String {
        switch self {
        case .sideStoreInPlace: "Update"
        case .sideStoreNewCopy: "Install with SideStore"
        case .releasePage: "Get"
        }
    }
}
