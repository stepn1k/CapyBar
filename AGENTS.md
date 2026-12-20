# AGENTS.md

A short guide for anyone changing CapyBar's code, people and AI agents alike. Users want the [README](README.md) instead.

CapyBar is a macOS 27 menu bar app that hides other apps' menu bar icons. It switches apps off in macOS's own "Allow in the Menu Bar" list ([how it works](docs/HOW_IT_WORKS.md)). Hidden icons wait in a panel under the capybara icon. It's Swift 6 and SwiftPM, with no Xcode project and no dependencies.

## Commands

```bash
swift build                                                                  # build
swift run CapyBarTests                                                       # tests; exit 0 = all passed
swift run CapyBarTests switch                                                # only suites whose names contain "switch"
swift format lint --strict --recursive Sources Package.swift scripts/make-icon.swift   # lint, CI fails on any finding
scripts/bundle.sh --install                                                  # build CapyBar.app into /Applications
scripts/bundle.sh                                                            # build into ./build only (--zip also packs build/CapyBar.zip)
```

## Where to change what

| To change… | Look in (`Sources/…`) |
|---|---|
| Which apps are switched off | `CapyBarCore/Allowlist.swift` |
| The Allow in the Menu Bar list (format, reading, writing) | `CapyBarCore/TrackedApplications.swift`, `AllowListStore.swift` |
| Record of switches, reconcile, restore | `CapyBarCore/SwitchLedger.swift`, `MenuBarSwitches.swift`; quit, Uninstall and Option launch wired in `CapyBar/CubbyController.swift`, `AppDelegate.swift` |
| Accessibility grant and its setup steps | `CapyBarCore/AccessibilityTrust.swift`, `AccessSetup.swift`, `CapyBar/AccessSetupView.swift` |
| Access to the list file | `CapyBarCore/ListFileAccess.swift`, `CapyBar/ListFilePicker.swift`, `ListAccessView.swift` |
| Re-checking after events, the stall check and Restart Menu Bar | `CapyBarCore/SwitchKeeper.swift`, `MenuBarStall.swift`, `MenuBarAgentWatch.swift`, `ListFileWatch.swift`; events wired in `CapyBar/CubbyController.swift` |
| Finding other apps' icons (Accessibility) | `CapyBarCore/MenuBarScanner.swift` |
| Opening a hidden icon's menu (copy, press in place, reveal) | `CapyBarCore/MenuCopy.swift`, `ItemPresser.swift`, `MenuBarGeometry.swift` |
| Panel keys and search | `CapyBarCore/PanelNavigator.swift`, `PanelSearch.swift`; key monitor in `CapyBar/StatusItemController.swift`, search field in `CapyBar/SearchTextField.swift` |
| VPN status (shield on the capybara, VPN row in the panel) | `CapyBarCore/NetworkWatch.swift`, `VPNStatus.swift`; wired in `CapyBar/CubbyController.swift` (VPN section), drawn in `StatusItemController.swift`, `CapybaraIcon.swift`, `PanelView.swift` |
| Global shortcut | `CapyBar/HotkeyCenter.swift`, `CapyBarCore/KeyCombo.swift` |
| Stored settings | `CapyBarCore/Preferences.swift` |
| App state, glue between all of the above | `CapyBar/CubbyController.swift` |
| Menu bar icon, right-click menu, opening and closing the panel | `CapyBar/StatusItemController.swift`, `CapybaraIcon.swift`, `CapyBarCore/OutsideClickWatcher.swift` |
| Panel and settings UI | `CapyBar/PanelView.swift`, `SettingsView.swift` (the "?" tips are here too); notes under the icons in `CapyBarCore/PanelNotes.swift`, rows kept in place while the panel is open in `ShownRows.swift` |
| Install location, moving into /Applications | `CapyBarCore/InstallLocation.swift`, `CapyBar/AppMover.swift` |
| Updates, login item, uninstall | `CapyBarCore/UpdateCheck.swift`, `CapyBar/Updater.swift`, `LoginItem.swift`, `Uninstaller.swift` |
| Tests | `CapyBarTests/<Area>Tests.swift`. List new test functions in `suites` in `CapyBarTests/main.swift` (the full run fails if one is missing); throwaway settings via `withTestDefaults`, time via `ManualClock` |
| Build, CI, releases | `scripts/bundle.sh`, `scripts/next-version.sh`, `.github/workflows/` (the steps are explained in comments in `release.yml`) |
| App icon | `scripts/make-icon.swift` (compresses with `pngquant` if installed) |
| Website (stepn1k.github.io/CapyBar) | `site/index.html` (one static page, no build step, no trackers; `site/media` links to `docs/`), deployed by `.github/workflows/pages.yml` |

`CapyBarCore` contains no UI. Put logic there so it can be tested with fakes. `CapyBar` holds the AppKit/SwiftUI app.

## Rules that must stay true

- **Fail open, as far as a file allows.** The switches outlive CapyBar, so every switch it turns off must find its way back on:
  - Record a switch in the ledger (`switchedOffEntries`) and flush it before writing the list; finalize it only after reading the list back.
  - Quit (also logout, `kill`, Homebrew's `uninstall quit:`), **Show All Icons**, losing Accessibility, an Option-held launch and Uninstall switch back on everything CapyBar turned off. Uninstall stops if that fails.
  - Reconcile with the ledger at every launch: that is the only recovery from a crash or force quit, after which hidden icons stay hidden until CapyBar starts again. Never add another state that leaves icons hidden without CapyBar running, and no watchdog or helper process.
  - Never switch on an entry CapyBar didn't record, except for an app the user shows in CapyBar, and for a moment while its menu opens from the panel (lent: switched back off afterwards, never recorded). An entry the user switched back on in System Settings is let go and its app shown.
  - Without access to the list, switched-off apps stay off until access comes back or the user switches them on in System Settings › Menu Bar: say so in the panel.
- **The list is checked first.** Only `isAllowed` of entries MenuBarAgent made is changed, everything else is written back as read. If the key, encoding or an entry looks different, hiding turns off; CapyBar's own records are still switched back on where their entries allow it, and the panel points to System Settings for the rest.
- **Two grants.** Accessibility, and the one list file the user picks (Full Disk Access also works; never ask for it). No Screen Recording, no Input Monitoring. The global shortcut uses Carbon `RegisterEventHotKey`, which sees only its own combination.
- **No network** except the opt-in update check (`version.json` from the latest GitHub release). No analytics, no accounts.
- **Event-driven.** No repeating timers. React to app launches, wake, MenuBarAgent restarts, list-file changes and user actions. The exceptions: short polling while something the user opened is on screen (an icon's menu), one-shot rechecks after a hidden app launches, and the stall check 1.5 s after switching off. Never restart MenuBarAgent without the user's click: the whole menu bar blinks.
- **Runs only from `/Applications`.** One copy owns the switches and their record.
- **Tests never touch the real menu bar or the real list.** The list store, Accessibility and clicks are faked.
- **No default global shortcut.** It would take a combination away from every app.
- **MIT.** Never read or copy code from GPL projects (for example Ice, Thaw, Dimble). MIT or Apache-2.0 code is fine with attribution: a header comment in the file.

## Done checklist

1. Lint, tests and build pass (commands above).
2. Update the docs that your change makes untrue:
   - behaviour users see: README "Features", "Install" and "FAQ", and the "?" tips in `SettingsView.swift`
   - the website, `site/index.html`: it repeats the README's promises, features, install steps and FAQ, and its hero shows a copy of the panel. Check it whenever an app change or a README edit makes something there untrue (a feature added or removed, a limit, the permission, the download size, the macOS version, an install step, how the panel looks). Most changes don't touch it; only fix what is no longer true, in the same commit.
   - how hiding works: `docs/HOW_IT_WORKS.md`
   - re-hiding after events: `docs/RELIABILITY.md`, plus `scripts/check-reliability.sh agent` and `quit` on a real Mac
   - permissions, network or stored data: `SECURITY.md`
3. Write commit subjects for users ("Search hidden icons", not "Add PanelSearch"), one change per commit: they become the release notes ([releases](CONTRIBUTING.md#releases)).
4. Maintainer only (outside pull requests leave the version alone): for a new feature, raise `CFBundleShortVersionString` in `Resources/Info.plist` to the next minor; otherwise the push to `main` releases the next patch.

## Gotchas

- Tests are a plain executable using `check()` and `section()` from `TestKit.swift`, because the Command Line Tools ship without XCTest.
- Without the maintainer's signing certificate, builds are ad-hoc signed, so every rebuild needs Accessibility granted again, and may need the list file picked again. `bundle.sh --install` removes the stale Accessibility entry.
- Panel keys go through an AppKit key monitor, not SwiftUI focus, because a popover doesn't reliably give SwiftUI focus. `PanelKeyRoute` and `PanelNavigator` hold the logic; the views only draw the state. The search field is a real `NSTextField` that the monitor hands only the keys that may type, so typing in any language comes from AppKit.
- Log lines carrying an `[event=…]` marker (`LogEvent`) are read by `scripts/check-reliability.sh`: keep the marker when rewording them.
- Logs: `log show --info --last 30m --predicate 'subsystem == "app.capybar.CapyBar" AND process == "CapyBar"'`. Settings live in `defaults read app.capybar.CapyBar`.
- Hold Option while launching to start with every icon visible: it switches back on everything CapyBar switched off.
- CapyBar's record of switches: `defaults read app.capybar.CapyBar switchedOffEntries`. Reading the list itself from Terminal needs Full Disk Access for Terminal.
- Released builds have no symbol names. Each release carries `CapyBar-dSYM.zip` with the symbols of that exact build: unzip it and read a crash report's addresses with `atos -o CapyBar.app.dSYM -arch arm64 -l <load address> <address>`, or keep it next to the report and Console symbolicates it.
- Local testing: `CAPYBAR_SIGN_IDENTITY=-` forces an ad-hoc signature; `CAPYBAR_VERSION=0.0.1` builds an old version, so the update check offers the latest release.
