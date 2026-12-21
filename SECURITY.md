# Security

## What CapyBar can access

CapyBar needs one permission, Accessibility, to find menu bar icons and open their menus. On macOS 27.3 and later it is called **System & App Protection Override**, and CapyBar needs it for all apps: if you allow only selected apps, it leaves every icon visible. It also needs access to one file, macOS's menu bar list, which you pick in an Open panel.

CapyBar will never use this permission to read your files, messages or what you type in other apps.

- **Accessibility.** Needed to read menu bar items (`AXExtrasMenuBar`) and press them (`AXPress`). If an app ignores the press, or you right-click a hidden icon, CapyBar sends one real click to that icon and puts the pointer back. To list icons macOS folded behind the menu bar's overflow arrow, it also reads which processes own a place in MenuBarAgent's bar. When you click a hidden icon that is folded there, CapyBar presses the overflow arrow to draw it and collapses the arrow again afterwards, or presses that one app's element in MenuBarAgent's bar; it never opens other apps' elements there. When you click an app CapyBar hides (in the panel, or the VPN row), CapyBar reads that one app's menu (titles, enabled, checked) to show a copy of it inside CapyBar; the copy is dropped when it closes, and titles are never logged or stored. Choosing an entry in the copy performs that menu item in the app (`AXPress` on the app's own menu item). CapyBar does not read window contents, keystrokes or other text in other apps.
- **One file: the menu bar list.** System Settings › Menu Bar › Allow in the Menu Bar keeps its switches in `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist`, which macOS protects. When you pick that file in the Open panel CapyBar shows (with only that file selectable) and click Allow, macOS lets CapyBar read and write that one file and nothing else in the folder. CapyBar keeps a security-scoped bookmark of it so access survives a relaunch. It changes only the on/off value (`isAllowed`) of apps you hide or show and writes every other field back as it was. Full Disk Access would also work, but CapyBar never asks for it. [Details](docs/HOW_IT_WORKS.md#the-list).
- **No event taps.** CapyBar never holds or changes a click. While its panel is open, it only notices that you clicked outside it, to close the panel.
- **Restart Menu Bar, only when you click it.** If macOS stops applying the switches, or hasn't listed a hidden app for a while, the panel offers a Restart Menu Bar button (at Quit, the alert does). Clicking it ends MenuBarAgent, the process that draws the menu bar (`SIGTERM`); macOS starts it again at once, and the whole menu bar blinks. CapyBar never does this by itself.
- **No Screen & System Audio Recording, no Input Monitoring.** The panel shows app icons, not captures of the menu bar, and the global shortcut uses Carbon `RegisterEventHotKey`, which sees only its own key combination.
- **No network by default.** No analytics or accounts. The only request CapyBar ever makes is the update check: when you choose Check for Updates or turn on automatic checks, it downloads `version.json` from the latest GitHub release over HTTPS, without cookies.
- **Network state, read locally.** To show VPN status, CapyBar reads which VPNs are set up and whether one is connected from macOS's System Configuration. Nothing from it is stored or sent.
- **Stored data.** Only the apps it has seen, which of them are hidden, their order, which way opens each app's menu, your shortcut if you set one, a few settings, the bookmark of the menu bar list, and a record of which apps it switched off there (so it can switch them back on after a crash), in `UserDefaults` (`app.capybar.CapyBar`). *Open at login* is a standard login item.

Releases are built by GitHub Actions from the tagged commit, with a build provenance attestation. To check a download: `gh attestation verify CapyBar.zip -R stepn1k/CapyBar`. From 0.6 the app is signed with a Developer ID (team `JWZV3K7K8X`) and notarized by Apple: `spctl --assess --verbose=2 /Applications/CapyBar.app`. The signing keys are GitHub secrets that only the release job on `main` can read.

From 0.11 CapyBar no longer calls the private menu bar framework (`MenuBarClientCore`). The menu bar list's format is not documented by Apple: CapyBar checks it before every write, and if it changed, hiding turns off and CapyBar switches back on what it switched off wherever the list still allows it. See [How it works](docs/HOW_IT_WORKS.md#the-list).

## Reporting a vulnerability

Please do not open a public issue. Use **[Report a vulnerability](../../security/advisories/new)** on the Security tab of this repository. I will reply as soon as I can.
