# Security

## What CapyBar can access

CapyBar needs one permission, Accessibility, to find menu bar icons and open their menus. On macOS 27.3 and later it is called **System & App Protection Override**, and CapyBar needs it for all apps: if you allow only selected apps, it leaves every icon visible. It also needs access to one file, macOS's menu bar list, which you pick in an Open panel.

CapyBar will never use this permission to read your files, messages or what you type in other apps.

- **Accessibility: what it reads.**
  - The menu bar items of other apps (`AXExtrasMenuBar`).
  - Which processes own a place in MenuBarAgent's bar, to list icons macOS folded behind the menu bar's overflow arrow.
  - The menu of one app, when you click that app and CapyBar hides it (in the panel, or the VPN row): titles, enabled, checked. CapyBar shows a copy of the menu and drops it when it closes. Titles are never logged or stored.
  - Not window contents, keystrokes or other text in other apps.
- **Accessibility: what it presses.** Only when you open an icon from CapyBar:
  - That app's menu bar item (`AXPress`). If the app ignores the press, or you right-click, CapyBar sends one real click to the icon and puts the pointer back.
  - The entry you choose in the copy of a menu (`AXPress` on the app's own menu item).
  - For a folded icon, the overflow arrow, which it collapses again afterwards, or that one app's element in MenuBarAgent's bar. It never opens other apps' elements there.
- **One file: the menu bar list.** System Settings › Menu Bar › Allow in the Menu Bar keeps its switches in `~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist`, which macOS protects. When you pick that file in the Open panel CapyBar shows (with only that file selectable) and click Allow, macOS lets CapyBar read and write that one file and nothing else in the folder. CapyBar keeps a security-scoped bookmark of it so access survives a relaunch. It changes only the on/off value (`isAllowed`) of apps you hide or show and writes every other field back as it was. Full Disk Access would also work, but CapyBar never asks for it. [Details](docs/HOW_IT_WORKS.md#the-list).
- **A second file, only if you hide the access indicator (off by default).** From macOS 27.3 an indicator shows while apps use Accessibility. [How hiding it works](docs/HOW_IT_WORKS.md#the-access-indicator).
  - The risk: **you no longer see when an app, including a malicious one, controls your Mac.** The panel says so before you agree.
  - The file: `~/Library/Preferences/com.apple.universalaccess.plist`, macOS's accessibility settings, picked the same way. CapyBar reads from it which apps used Accessibility and which have their Live Activity hidden.
  - What changes: only which Live Activities are hidden, and the indicator's own entry in the menu bar list. Turning it off, Quit and Uninstall put both back.
  - The system log: while this is on, CapyBar reads it, filtered to messages of the two system processes that draw the icon. Nothing from it is stored or sent.
- **No event taps.** CapyBar never holds or changes a click. While its panel is open, it only notices that you clicked outside it, to close the panel.
- **Restart Menu Bar, only when you click it.** The button ends MenuBarAgent, the process that draws the menu bar (`SIGTERM`), and macOS starts it again at once. CapyBar never does this by itself. [When it is offered](docs/HOW_IT_WORKS.md#when-the-menu-bar-stops-following-the-list).
- **No Screen & System Audio Recording, no Input Monitoring.** The panel shows app icons, not captures of the menu bar, and the global shortcut uses Carbon `RegisterEventHotKey`, which sees only its own key combination.
- **No network by default.** No analytics or accounts. The only request CapyBar ever makes is the update check: when you choose Check for Updates or turn on automatic checks, it downloads `version.json` from the latest GitHub release over HTTPS, without cookies.
- **Network state, read locally.** To show VPN status, CapyBar reads VPN profiles, their connection states and tunnel interfaces and addresses from macOS's System Configuration. Nothing from it is stored or sent.
- **Stored data.** All of it is in `UserDefaults` (`app.capybar.CapyBar`):
  - the apps it has seen, which are hidden, their order, and which way opens each app's menu;
  - a few settings, and your shortcut if you set one;
  - the bookmark of the menu bar list, and which apps CapyBar switched off there, so it can switch them back on after a crash;
  - if you hide the access indicator: the bookmark of its file, and the bundle IDs or paths of the apps seen using Accessibility.
- **Open at login** is a standard login item.

Releases are built by GitHub Actions from the tagged commit, with a build provenance attestation. To check a download: `gh attestation verify CapyBar.zip -R stepn1k/CapyBar`. The app is signed with a Developer ID (team `JWZV3K7K8X`) and notarized by Apple: `spctl --assess --verbose=2 /Applications/CapyBar.app`. The signing keys are GitHub secrets that only the release job on `main` can read.

Apple doesn't document the menu bar list's format. CapyBar checks it before every write and stops hiding if it changed. [Details](docs/HOW_IT_WORKS.md#the-list).

## Reporting a vulnerability

Please do not open a public issue. Use **[Report a vulnerability](../../security/advisories/new)** on the Security tab of this repository. I will reply as soon as I can.
