# CapyBar backlog

Open issues from the switch to macOS’s [Allow in the Menu Bar list](HOW_IT_WORKS.md#hiding) in 0.11. Use a fake list, Accessibility responses and clicks for regression tests.

## High priority

### 1. Keep an icon in the panel when a reveal fails

If CapyBar fails to switch a Dock app back on, its icon can be missing from both the menu bar and the scan. An unanswered query already counts as "not found", and only an unlisted Dock app with no slot is saved in `iconlessBundleIDs`.

- [ ] Confirm the switch is on and Accessibility is still available before treating the icon as missing. Keep the app in the panel and offer a retry when the result is uncertain.

See [CubbyController](../Sources/CapyBar/CubbyController.swift) and [MenuBarScanner](../Sources/CapyBarCore/MenuBarScanner.swift).

## Medium priority

### 2. Explain how to restore icons before Homebrew removes settings

After a crash there may be no running copy for Homebrew to quit. Running `brew uninstall --cask --zap capybar` can then delete `switchedOffEntries` while the system switches remain off.

- [ ] Update the [README](../README.md), [website](../site/index.html) and [cask caveats](../Casks/capybar.rb). Before using `--zap`, reopen CapyBar while holding Option or choose **Show All Icons**, confirm the icons are back, then quit.
- [ ] Include the recovery path if CapyBar cannot open the list or has already been removed. Switch the affected apps back on in **System Settings › Menu Bar**.

### 3. Open an icon when the menu bar is full

Some menus need the icon to be drawn. If macOS folds it behind the overflow arrow, CapyBar reports that there is no room. Version 0.10 briefly hid other apps to make space. Doing that with the current mechanism would change persistent system settings for unrelated apps.

- [ ] Investigate a way to open the requested item without changing unrelated switches. If drawing it is unavoidable, give the user a concrete way to free space and retry.
- [ ] Cover a folded icon with no readable menu. Keep the icon in the panel, leave unrelated switches untouched and avoid duplicate presses.

See [ItemPresser](../Sources/CapyBarCore/ItemPresser.swift) and [CubbyController](../Sources/CapyBar/CubbyController.swift).

## Architectural limitation

### 4. Limit lost updates after the final list read

CapyBar already rechecks the plan before writing and retries one conflict. Another writer can still add an entry or change a switch between the last read and the write. CFPreferences replaces the entire `trackedApplications` value, so that edit can be lost even when CapyBar’s own changes read back correctly.

- [ ] Extend the `beforeWrite` cases in [MenuBarSwitchesTests](../Sources/CapyBarTests/MenuBarSwitchesTests.swift) (a new entry is covered) to a user changing an unrelated switch. Record which conflicts the read-back can detect.
- [ ] Investigate whether the remaining window can be narrowed safely. Preserve the write-ahead record and bounded retry. Document any remaining cases in [Reliability](RELIABILITY.md).
