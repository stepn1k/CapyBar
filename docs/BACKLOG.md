# CapyBar backlog

Open issues from the switch to macOS’s [Allow in the Menu Bar list](HOW_IT_WORKS.md#hiding) in 0.11. Use a fake list, Accessibility responses and clicks for regression tests.

## High priority

### 1. Keep an icon in the panel when a reveal fails

If CapyBar fails to switch a Dock app back on, its icon can be missing from both the menu bar and the scan. A timeout from MenuBarAgent also looks like a missing slot. In either case, `missedIcon` can save the app in `iconlessBundleIDs`, hiding it from the panel across launches.

- [ ] Confirm the switch is on and Accessibility is still available. Distinguish a missing slot from an unanswered query. Keep the app in the panel and offer a retry when the result is uncertain.
- [ ] Cover a refused write, lost access and a timeout. None should save `iconless`. A confirmed Dock app without an icon should still leave the panel.

See [CubbyController](../Sources/CapyBar/CubbyController.swift) and [MenuBarScanner](../Sources/CapyBarCore/MenuBarScanner.swift).

## Medium priority

### 2. Restore switches borrowed to open a menu

CapyBar can briefly turn on an app the user had switched off. If switching it back off fails during Quit or Uninstall, `restoreAll` can report success because the ownership ledger is empty. The controller then clears `lentKeys`, losing the chance to retry.

- [ ] Include `stillLent` in the restore result. Keep unresolved keys in memory, report the failure accurately and stop Uninstall until restoration succeeds.
- [ ] Simulate a failed write followed by a successful retry. The switch should end up off and never enter CapyBar’s ownership ledger.
- [ ] Document the separate crash limitation. A crash during a loan loses the in-memory record. The next launch can mistake the enabled switch for one CapyBar may take ownership of.

See [MenuBarSwitches](../Sources/CapyBarCore/MenuBarSwitches.swift) and [CubbyController](../Sources/CapyBar/CubbyController.swift).

### 3. Explain how to restore icons before Homebrew removes settings

After a crash there may be no running copy for Homebrew to quit. Running `brew uninstall --cask --zap capybar` can then delete `switchedOffEntries` while the system switches remain off.

- [ ] Update the [README](../README.md), [website](../site/index.html) and [cask caveats](../Casks/capybar.rb). Before using `--zap`, reopen CapyBar while holding Option or choose **Show All Icons**, confirm the icons are back, then quit.
- [ ] Include the recovery path if CapyBar cannot open the list or has already been removed. Switch the affected apps back on in **System Settings › Menu Bar**.

### 4. Open an icon when the menu bar is full

Some menus need the icon to be drawn. If macOS folds it behind the overflow arrow, CapyBar reports that there is no room. Version 0.10 briefly hid other apps to make space. Doing that with the current mechanism would change persistent system settings for unrelated apps.

- [ ] Investigate a way to open the requested item without changing unrelated switches. If drawing it is unavoidable, give the user a concrete way to free space and retry.
- [ ] Cover a folded icon with no readable menu. Keep the icon in the panel, leave unrelated switches untouched and avoid duplicate presses.

See [ItemPresser](../Sources/CapyBarCore/ItemPresser.swift) and [CubbyController](../Sources/CapyBar/CubbyController.swift).

## Architectural limitation

### 5. Limit lost updates after the final list read

CapyBar already rechecks the plan before writing and retries one conflict. Another writer can still add an entry or change a switch between the last read and the write. CFPreferences replaces the entire `trackedApplications` value, so that edit can be lost even when CapyBar’s own changes read back correctly.

- [ ] Extend the `beforeWrite` cases in [MenuBarSwitchesTests](../Sources/CapyBarTests/MenuBarSwitchesTests.swift) to cover a new entry and a user changing an unrelated switch. Record which conflicts the read-back can detect.
- [ ] Investigate whether the remaining window can be narrowed safely. Preserve the write-ahead record and bounded retry. Document any remaining cases in [Reliability](RELIABILITY.md).
