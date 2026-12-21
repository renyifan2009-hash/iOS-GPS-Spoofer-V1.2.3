# iPhone-only GPS control (beta)

The iPhone app can execute teleport, joystick and routes locally with the Mac powered off after setup. This implementation targets iOS 17+, but **has not been verified across physical devices or all iOS versions**. iOS 17.0–17.3 only attempts Remote Pairing; its local tunnel is unverified. iOS 17.4+ also has a lockdown/CoreDeviceProxy fallback when that service is reachable.

These standalone additions shipped in 2.6.0, with the iPhone app 1.3 (build 6). The IPA on the release page still needs signing: on the Mac, **File ▸ Set Up AnyWhere on iPhone…** goes through all of it, and the [README](../README.md#put-anywhere-on-your-iphone) has the same steps by hand. With SideStore, add the AnyWhere source from Settings ▸ Updates & 7-day signing.

## Set up once

1. Install/sign the iPhone app, enable Developer Mode and allow Local Network access.
2. On the Mac, plug in and trust this iPhone. Then either:
   - on the iPhone, in **This iPhone ▸ Set Up**, tap **Get from My Mac** (AnyWhere 2.6.7 or later on the Mac, with **Settings ▸ iPhone Remote** on; the first time, pair with the Mac's code). The Mac asks **Don't Allow** / **Allow** and shows a 6-digit code, which the iPhone shows too; allow only if they match. The code is made from one-time keys and nonces from both sides, with the iPhone committing to its own first, so someone in the middle of the Wi‑Fi can't make the two screens agree. On Allow, the Mac makes the file for the iPhone that is plugged in and sends it sealed to the iPhone's one-time key (X25519, HKDF-SHA256, ChaCha20-Poly1305). An iPhone that was turned down waits 30 seconds before it can ask again. `iosgpsspoof serve` asks in Terminal, where you type the code to allow it; run as a LaunchAgent, with no one to ask, it doesn't send files;
   - or choose **File ▸ Pairing File for the iPhone App…** on the Mac and import the file on that iPhone (AirDrop, or Choose File).

   Remote Pairing requires the file's Remote Pairing identity; a lockdown-only file cannot use that path. Export eligibility on iOS 17 does not guarantee that Remote Pairing export succeeds there.
3. Install [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044), open it and tap Connect. It routes the phone's developer traffic back to itself; no runtime Mac server is involved in **This iPhone** mode.
4. Allow location permission for AnyWhere's background activity session.
5. Start Here needs Apple's developer support, which the iPhone drops when it restarts. **File ▸ Set Up AnyWhere on iPhone…** on the Mac loads it whenever the iPhone is plugged in. To do without a computer after a restart, copy a matching **extracted Apple developer-image folder** to Files on the iPhone. In **This iPhone ▸ Set Up ▸ Choose Developer Image Folder**, select the directory containing `BuildManifest.plist` and its payloads. See [the device test guide](PHONE-STANDALONE-TESTING.md) for personalized and Cryptex bundles.

Pairing material stays in the device-only Keychain. Developer images are retained locally and excluded from backup. The app validates payload digests, then uses idevice and Apple's signing service to personalize/mount support if Instruments is absent. Apple may reject an image that is wrong for the device/build. Internet may be needed for personalization. After mounting, a fresh tunnel refreshes the advertised developer services.

## Use it with the computer off

Select **This iPhone** in the bottom card:

- **Teleport:** choose a position, Start Here, Move Here or Stop.
- **Joystick:** choose a starting position, Start Joystick, select a pace and hold the pad. Releasing the pad, losing input for 1.5 seconds or leaving the active app stops movement. The location remains held until Stop.
- **Route:** add two or more stops, set speed/waits and choose once, loop or ping-pong. With Follow roads, this iPhone requests MapKit directions. A failed directions request reports an error; it does not silently substitute a straight line. Without Follow roads, travel is direct. Driving with Follow roads and realistic movement on, it drives each road at about its speed limit (OpenStreetMap, or Apple Maps' typical speed for the leg where none is known), eases off for corners and before stops, and now and then waits at a corner for a red light (12–50 s) or a stop sign (`NaturalDrive`). The Mac's engine instead places lights and signs at their real OpenStreetMap positions along the route.
- **Pause/Resume:** pauses route time as well as movement.
- **Automatic stop:** the phone checks a deadline while executing. iOS suspension/termination can delay or prevent the timer; verify the actual position in Maps.

A static hold is re-applied every 5 seconds to notice a lost connection. If the connection drops while a location is held (the screen locked, LocalDevVPN blinked, the network changed), the session is **kept** and the app reconnects every few seconds for up to 30 minutes, instead of ending and putting the real location back. The pill says "Reconnecting". Motion uses monotonic time and caps a stalled update's advance instead of jumping to catch up. Stop cancels pending planning/motion. If restoring the real position is not confirmed, the app says so and recommends a phone restart.

## Staying on with the screen locked

The simulated location lasts only while AnyWhere's developer connection is open, and iOS closes it when it suspends the app. Before 1.3 the app kept itself awake with `CLLocationUpdate.liveUpdates`, which pauses when the device is stationary, and a held (teleported) location always looks stationary, so iOS suspended the app soon after the lock. Now, the way StikDebug does it:

- classic `CLLocationManager` updates with automatic pausing off, coarse accuracy (cheap on battery) and background updates allowed, plus a `CLBackgroundActivitySession`;
- "Always" location permission, asked once after When In Use;
- silent audio mixed with other sound (Settings ▸ Stay on when locked), health-checked every 2 seconds;
- a notification if the connection drops while the screen is off.

**Pairing without a computer (iOS 27 and later).** This iPhone ▸ Set Up ▸ Pair Here makes a pairing file on the iPhone itself. AnyWhere makes a fresh Remote Pairing identity (idevice's `pairable_host_prepare`), advertises `_remotepairing-pairable-host._tcp` with Bonjour and listens on a free port. In Settings ▸ Privacy & Security ▸ Developer Mode, **Pair with AnyWhere** connects to it, and the code AnyWhere shows (also as a notification) finishes pair-setup (`pairable_host_accept_fd`). This also replaces a pairing file the iPhone no longer accepts ("Connection reset by peer" on port 49152).

**Lockdown** is only tried on iOS 17.4 to 26.3. From iOS 26.4 the iPhone closes lockdown connections through LocalDevVPN at once ("Broken pipe"), so Remote Pairing is the only way in.

LocalDevVPN opens by itself when AnyWhere opens and the developer port doesn't answer, and when Start finds it off (`localdevvpn://enable?scheme=anywhere`; it comes straight back, and Start waits a few seconds for it to connect). Stop turns it off again (`localdevvpn://disable?scheme=anywhere`). Each can be turned off in Settings. AnyWhere can't turn it off when it's closed: iOS doesn't let an app open another app from the background, and a held location needs LocalDevVPN while other apps are in use.

## The 7-day signing

A free Apple ID signs an app for 7 days. Install AnyWhere through [SideStore](https://sidestore.io) and it is refreshed on the iPhone with no computer: in the background, and by a daily Shortcuts automation running SideStore's "Refresh All Apps". Each release publishes a SideStore source at `releases/latest/download/source.json` (made by `scripts/make-sidestore-source.py`); **Settings ▸ Add AnyWhere to SideStore** adds it, so updates show up in SideStore too.

**Updates in one tap.** AnyWhere asks GitHub for the newest release every few hours (and when you tap **Settings ▸ Check for Updates**). When one is out, its notice has an **Update** button that hands the new IPA to SideStore (`sidestore://install?url=…`). SideStore signs it and installs it over the copy it installed before, so the pairing file, developer image, settings and saved places all stay (as long as SideStore still uses the Apple ID it installed AnyWhere with; another Apple ID gives its copy another bundle ID). iOS doesn't let a sideloaded app replace itself, and SideStore's background refresh only renews the signing, so that one tap is as automatic as it gets. AnyWhere can tell whether SideStore installed it (SideStore writes `ALTBundleIdentifier` into the apps it signs). If it didn't, SideStore's copy has another bundle ID, so the first SideStore install is a second copy that you set up once; the button says so. Without SideStore, the button opens the release page. AnyWhere reads its own provisioning profile, shows when the signing ends, and reminds you a day before.

Keep LocalDevVPN on. Local commands do not need a Mac, but they do need Wi‑Fi or Airplane Mode: on cellular data alone, iOS doesn't let LocalDevVPN reach the developer services ([jkcoxson/LocalDevVPN#31](https://github.com/jkcoxson/LocalDevVPN/issues/31)). With no Wi‑Fi around: turn on Airplane Mode, check that LocalDevVPN still says Connected (connect it before Airplane Mode if it's off), tap Start Here, and once it's running turn Airplane Mode off again; the location keeps going. AnyWhere shows these steps on its main screen whenever the iPhone is on cellular data alone.

Drive Route needs both networks: Apple Maps plans its roads over the internet, and the developer connection only opens with cellular data off. So it does each half when its network is there, and waits in between. On cellular data, tap Drive Route: it plans the roads, then asks for Airplane Mode and starts by itself once it's on. Already in Airplane Mode, tap Drive Route: it connects and holds the first stop, then plans and starts once Airplane Mode is off. A planned drive needs no internet, so it can also run all the way in Airplane Mode. A drive waits up to 10 minutes for Airplane Mode to change, and Stop ends the wait. Image personalization may also need the internet.

## When something fails

Copy the small print: it identifies pairing, reachability, tunnel, developer-image loading, Instruments, simulation, set or clear. Include the exact iOS version/build and app build. Do not share the pairing file or an unredacted device log publicly.

| Symptom | Next step |
|---|---|
| No developer port answers | Connect LocalDevVPN and allow Local Network access. |
| Pairing identity rejected/missing | Export a new file for this iPhone from the current Mac app. |
| Ports answer, then "Connection reset by peer" on Remote Pairing (port 49152) | The iPhone no longer knows the file's Remote Pairing key. This happens when the Mac paired with the iPhone again after the file was saved. Export a new file with the iPhone plugged in by cable. ([StikDebug#474](https://github.com/StikDebug/StikDebug/issues/474) saw the same reset, fixed by a new file.) |
| Developer support cannot load | Import the matching extracted Apple DDI folder, enable Developer Mode and check internet for Apple's signing service. |
| Location service fails to open | Check the detailed service/protocol error; a different OS build may need a library update. |
| Stop is not confirmed | Check Maps; restart the phone if it still reports the simulated position. |
| App stops opening | Its 7-day signing ended. Refresh it in SideStore (see above), or with your sideloading tool. |

## Verification

[PHONE-STANDALONE-TESTING.md](PHONE-STANDALONE-TESTING.md) gives the full computer-off, reboot, cellular, background, stop-race and version-matrix checklist. Unit/simulator tests use fake device operations and do not prove RSD/DVT works on real hardware.

The source is in `Sources/PhoneOnlyCore` (protocol rules, image validation, route timeline), `iPhoneRemote/SpoofRemote/OnDevice` (tunnel, mounting, controller, local motion), and `iPhoneRemote/Tests` (hosted control tests). The library is [idevice](https://github.com/jkcoxson/idevice) at master commit [2dca9a58](https://github.com/jkcoxson/idevice/commit/2dca9a58), built by idevice's own CI and pinned by checksum in `fetch-idevice.sh`. No release has its iOS 27 fixes yet: every RSD handshake presents the same host UUID (since iOS 27.2 a new one makes the iPhone close every developer service it advertised, which cut the location after any reconnect), and the tunnel's TCP stack is fixed for iOS 27. None of the functions the app calls changed signature or ownership from 0.1.68.

Apple can change developer protocols or stop a background app. The project cannot promise every iOS 17+ minor/future build or perpetual operation after force quit/reboot. One-time installation/pairing and signing refresh remain separate prerequisites.
