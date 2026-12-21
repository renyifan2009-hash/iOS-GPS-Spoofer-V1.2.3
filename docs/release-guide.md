# Set up AnyWhere, start to end

You need a Mac with Apple silicon (M1 or newer) and macOS 14 or newer, an iPhone, and a cable that carries data. On an Intel Mac, [build it instead](https://github.com/{{REPO}}#option-2-build-it-on-your-mac-about-5-minutes).

## 1. Change your iPhone's location from the Mac

1. Download [{{DMG}}](https://github.com/{{REPO}}/releases/download/{{TAG}}/{{DMG}}), open it and drag **AnyWhere** onto **Applications**.
2. Open AnyWhere. macOS says it can't verify the app, because it isn't from the App Store. Open **System Settings ▸ Privacy & Security**, scroll down and click **Open Anyway**. You do this once.
3. In the checklist, click **Install** next to the helper tool.
4. Plug in the iPhone, unlock it and tap **Trust**.
5. On the iPhone, turn on **Settings ▸ Privacy & Security ▸ Developer Mode**. It restarts. Unlock it and tap **Turn On**.
6. Click a place on the map, then **Teleport**. **Stop** brings your real location back.

If you only use AnyWhere from the Mac, you're done.

## 2. Use it on the iPhone alone (beta, iOS 17 or newer)

In the Mac app, choose **File ▸ Set Up AnyWhere on iPhone…** and follow the four steps. It downloads the iPhone app, tells you which free tool signs it, notices when it's on the iPhone, loads the Apple developer support it needs, and shows the code that connects the two.

Opening AnyWhere.ipa on the iPhone itself does nothing. iPhones only open apps signed with an Apple ID, so a computer has to put it there.

<details>
<summary>The same steps by hand, or from Windows and Linux</summary>

1. Download [AnyWhere.ipa](https://github.com/{{REPO}}/releases/download/{{TAG}}/AnyWhere.ipa) on the computer.
2. Install the newest [iloader](https://iloader.app). On Windows, install iTunes too.
3. Plug in the iPhone, sign in to iloader with your Apple ID, click your iPhone, then **Import IPA** and choose AnyWhere.ipa.
4. On the iPhone, open **Settings ▸ General ▸ VPN & Device Management**, tap your Apple ID and tap **Trust**.
5. Turn on Developer Mode, if it isn't on yet.
6. Open AnyWhere and tap **Set Up This iPhone**. With a Mac, tap **Get from My Mac**. Without one, tap **Pair Here**, which needs iOS 27.
7. Tap **Get LocalDevVPN**, open it and tap **Connect**.
8. Load Apple's developer support, with the iPhone plugged in and unlocked. On a Mac, open **File ▸ Set Up AnyWhere on iPhone…** and it loads by itself. On Windows or Linux, run `pip install pymobiledevice3`, then `pymobiledevice3 mounter auto-mount`.
9. Back in AnyWhere, choose a place and tap **Start Here**.

</details>

**After the iPhone restarts**, plug it into the Mac and open **File ▸ Set Up AnyWhere on iPhone…** once. The iPhone drops Apple's developer support when it restarts, and this loads it again.

**After 7 days** an app signed with a free Apple ID stops opening. In the same window, click **AnyWhere stopped opening? Install it again…** and use the same Apple ID; your setup stays.

**An error on the way?** [These are the common ones and what to do](https://github.com/{{REPO}}#if-something-goes-wrong).

**Updating?** The Mac app offers the update by itself. For the iPhone, choose **File ▸ Set Up AnyWhere on iPhone…** again.
