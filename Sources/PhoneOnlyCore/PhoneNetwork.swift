import Network

/// Which network this iPhone is on, as far as its developer connection cares.
///
/// While cellular data is the iPhone's only network, iOS turns away connections to its own developer
/// services that come in through LocalDevVPN: 10.7.0.1 refuses them, though LocalDevVPN says
/// Connected. A LocalDevVPN collaborator says Apple enforces this and it can't be worked around
/// (https://github.com/jkcoxson/LocalDevVPN/issues/31). It works on a joined Wi‑Fi network, and in
/// Airplane Mode when LocalDevVPN was connected before Airplane Mode went on.
public enum PhoneNetwork {
    /// True when cellular data is the only way out: no joined Wi‑Fi and no wired network.
    /// `interfaces` are the types of the current path's available interfaces.
    public static func isCellularOnly(_ interfaces: [NWInterface.InterfaceType]) -> Bool {
        interfaces.contains(.cellular) && !interfaces.contains(.wifi) && !interfaces.contains(.wiredEthernet)
    }

    /// True when a real network reaches the internet: Wi‑Fi, cellular data or a wire. False in Airplane Mode
    /// with Wi‑Fi off, even while LocalDevVPN's tunnel (`.other`) is up: that only leads back to this iPhone.
    public static func reachesInternet(_ interfaces: [NWInterface.InterfaceType]) -> Bool {
        interfaces.contains { [.wifi, .cellular, .wiredEthernet].contains($0) }
    }
}

/// Drive Route on an iPhone with no Wi‑Fi. Its two halves want opposite networks: Apple Maps plans the roads
/// over the internet, and the developer connection only opens with cellular data off (see `PhoneNetwork`).
/// A connection opened in Airplane Mode keeps going once Airplane Mode is off again, so the drive does each
/// half when its network is there and waits in between.
public enum CellularDrive {
    /// On cellular data alone: plan now, then connect in Airplane Mode.
    public static let steps = [
        "Tap Drive Route. AnyWhere plans the roads while you still have data.",
        "When it asks, turn on Airplane Mode. The drive starts by itself.",
        "Once it's driving, turn Airplane Mode off. The drive keeps going.",
    ]

    /// Already in Airplane Mode: connect now, then plan once Airplane Mode is off.
    public static let airplaneSteps = [
        "Tap Drive Route. AnyWhere connects and holds the first stop.",
        "Turn Airplane Mode off. It plans the roads and starts the drive by itself.",
    ]

    /// While a planned drive waits for cellular data to go.
    public static let waitingForAirplaneModeTitle = "Route ready. Turn on Airplane Mode"
    public static let waitingForAirplaneMode = "On cellular data, iOS blocks LocalDevVPN. Turn on Airplane Mode in "
        + "Control Center and the drive starts by itself. Then turn Airplane Mode off again: the drive keeps going."

    /// While a connected drive waits for the internet to plan its roads.
    public static let waitingForInternetTitle = "Connected. Now turn Airplane Mode off"
    public static let waitingForInternet = "Planning the roads needs the internet. Turn Airplane Mode off and the "
        + "route plans and starts by itself. The location stays where it is until then."

    /// The wait ran out.
    public static let gaveUpOnAirplaneMode = "Drive Route waited 10 minutes for Airplane Mode, so it stopped "
        + "waiting. Tap Drive Route again when you're ready."
    public static let gaveUpOnInternet = "No internet to plan the roads for 10 minutes. Turn Airplane Mode off, "
        + "then tap Drive Route again."
}
