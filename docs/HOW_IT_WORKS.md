# How CapyBar works

## Hiding

System Settings › Menu Bar › Allow in the Menu Bar has a switch for every app that has shown a menu bar item. Switching an app off removes its items and nothing else. CapyBar hides an app by switching it off there, and shows it again by switching it back on.

The switches hide only the apps you pick: Focus, Live Activities, Now Playing and the camera and microphone indicator stay, and the clock opens Notification Center as usual.

### The list

The switches live in Control Center's group container:

```
~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist
key: trackedApplications (data: a binary property list)
```

The data is an array that alternates keys and entries. A key names the app System Settings shows (`{bundle: {_0: "<bundle ID>"}}`); its entry holds `isAllowed` and the item locations MenuBarAgent matches items by (`menuItemLocations`), with other fields.

- CapyBar writes through CFPreferences with the file's absolute path as the domain, which is what `defaults write <path>` does. That goes through cfprefsd, and MenuBarAgent applies the change within about a second. `UserDefaults(suiteName: "group.com.apple.controlcenter")` would not work: it needs Apple's app-group entitlement and reads another file.
- CFPreferences keeps what it read, and MenuBarAgent adds entries while CapyBar runs, so CapyBar synchronizes before every read. A list written back from a stale copy would drop those entries.
- MenuBarAgent creates every entry; an entry written from scratch is ignored and replaced. So CapyBar only flips `isAllowed` on entries that exist (except the [access indicator's](#the-access-indicator)) and writes everything else back as it read it, in the same format (`TrackedApplications`).
- One entry can switch several processes' items, and they hide and show together. An entry is keyed by the app System Settings shows; a helper in `Contents/Library/LoginItems` that draws the item is listed only among that app's item locations. So CapyBar finds an app's entry by its key, or else by a bundle ID among the item locations. Every app that a switch CapyBar turned off covers joins the cubby, also one that turns out to share it later.
- Showing an app or opening its menu targets its own switch, or for a helper its owner's. The panel follows the order of the rows in settings, where a helper and its single owner share a position.
- CapyBar skips Apple's own entries (again except the access indicator's) and its own. An app listed only under skipped entries gets a note in the panel.

Rare cases:

- A helper listed under several owners: clicking it can bring back switches CapyBar turned off, but leaves switches you turned off alone. If CapyBar already switches one of the owners for another hidden app, the helper takes no other entry.
- A key CapyBar can't record (empty or longer than 255 bytes) is skipped. So is a key listed twice with different values, unless CapyBar already has a record for it; then restoring switches both on.
- If the list doesn't decode (not data, not an array of pairs), hiding turns off and the list is never written. If one entry looks different (not a dictionary, no real `isAllowed`), hiding turns off too, and CapyBar still switches back on the entries it switched off, writing the odd entry back as read. What it can't switch back on, the panel points to System Settings › Menu Bar for. A missing file or key means MenuBarAgent hasn't made the list yet; opening Menu Bar settings once makes it.

### What CapyBar keeps

CapyBar switches back on only what it switched off itself. It keeps a record of those entries in its own preferences (`switchedOffEntries`), so an app you switched off in System Settings stays off unless you show it in CapyBar.

Each write goes in this order:

1. Record the entries about to change, flush the record and check that it was saved.
2. Read the list again. If the plan changed, roll the record back and try once more with the fresh list; after a second conflict, leave the list alone until the next check.
3. Write the list, read it back and finalize the record.

Unrelated edits are kept, except one that lands in the short gap between that last read and the write.

At every launch, and after each event in [Reliability](RELIABILITY.md), CapyBar compares the list with the record and what you want: an entry it switched off stays off while you hide the app, and is switched on once you don't.

Exceptions, when a switch isn't as CapyBar left it:

- **An entry it switched off is on again.** If System Settings is in front, or was within the last 5 seconds, that is your choice and CapyBar shows the app. Otherwise MenuBarAgent re-created the entry with its default value, and CapyBar hides the app again. On the first successful check at launch, or after a gap in list access, it can't tell and accepts the change as yours.
- **The entry is gone.** The record stays, marked `gone`, since MenuBarAgent lists removed entries again. It lists them as on, which isn't your choice: an app you still hide is switched off again.
- **An entry it switched back on is off again.** CapyBar marks such an entry `released` until it sees the app or its helper in the bar. Until then, an "off" within the same System Settings window is your choice; any other is a stale write from MenuBarAgent, and CapyBar restores the switch.
- **An app you switched off yourself, opened from the panel.** It may be switched on for a moment and goes back off when the menu closes (or at Quit). This is never recorded, so a crash while the menu is open leaves the switch on. If the app is also hidden in CapyBar, the next launch switches it off as CapyBar's own, and a later Quit switches it on.

When you show an app, its settings row stays put until you close the panel. If the write fails, the app stays in the cubby so you can try again.

Quit (also logout, restart, `kill` and the like), **Show All Icons**, an Option-held launch and Uninstall switch back on everything CapyBar switched off. A crash or force quit can't be caught: the icons stay hidden until CapyBar starts again and puts the list right from its record. Without CapyBar, the same switches in System Settings › Menu Bar bring them back.

### Apps macOS hasn't listed yet

An app has an entry once MenuBarAgent lists it, usually as soon as its item first appears. Until then CapyBar has nothing to switch and the icon stays visible. CapyBar checks again when the list file changes and shortly after a hidden app starts ([timings](RELIABILITY.md)). An app still unlisted after that gets a note in the panel and a **Restart Menu Bar** offer: MenuBarAgent lists apps again when it starts. CapyBar never restarts it on its own, since the whole menu bar blinks.

### When the menu bar stops following the list

MenuBarAgent can stop applying changes until it is restarted: the file has the new value and every item stays. A switched-off item has no place left in MenuBarAgent's own windows (a folded one still has), so 4 s after switching apps off CapyBar asks MenuBarAgent through Accessibility which processes still have one. If a switched-off app does, the panel offers **Restart Menu Bar**. The icons usually leave within a second, but can take about two when a Live Activity has just appeared. If they leave even later, the offer goes away at the next check or when you open the panel. Only a click on it restarts MenuBarAgent; launchd starts it again at once.

A stalled MenuBarAgent can also leave an icon hidden when its switch says "on", then write the old value back on its next save. CapyBar checks for the icon 1.5 seconds after restoring the switch. A place in the bar counts even if the icon is folded behind the overflow arrow. If the app publishes an item with no place in the bar, the panel offers **Restart Menu Bar**. If the app is closed, CapyBar checks again when it or its helper starts. Opening the panel also checks for returning icons. Hiding another app never confirms a return.

When you quit, CapyBar waits for this check if it can check any running apps. If icons are missing, it offers to restart the menu bar. Uninstall stops if icons are missing or a temporary switch change is still outstanding. After logout or `kill` the next launch checks the remaining records.

## The access indicator

From macOS 27.3 an indicator, "System & App Protection Override", shows while apps use Accessibility. The agent `AXVisualSupportAgent` draws it in two parts, and each needs its own way to hide. It is off by default, and its row shows only where macOS has the indicator (`IndicatorHider`).

**The blue Live Activity** has a switch per app in System Settings. CapyBar turns it off through the function System Settings uses (`_AXAPIUsageSetLiveActivityHiddenForClient` in libAccessibility) for itself and every app macOS lists as using Accessibility, and checks again when the Live Activity shows for a new one. macOS keeps this in [a file of its own](../SECURITY.md#what-capybar-can-access). An app that may not open that file still gets "success" and nothing is saved, so CapyBar asks for the file when you turn on Hide, and reads every write back through a separate `defaults` process. An app you show again in System Settings stays shown.

**The white icon** comes in its place. MenuBarAgent ignores an entry for it that is already off when the icon appears; only a change from on to off after that removes it. So the entry stays on until MenuBarAgent has the icon, and goes off right then. Only the system log tells when that is, so while hiding is on CapyBar reads a `log stream` filtered to those few messages (`IndicatorWatch`), which macOS allows only administrators. MenuBarAgent has no entry for the indicator until something makes one, and takes this one from CapyBar.

CapyBar records what it changes before writing it (`accessIndicatorClients`, `accessIndicatorEntryBefore`). Turning Hide off, **Show All Icons**, losing Accessibility, Quit, an Option-held launch and Uninstall put both parts back. After a crash or force quit the white icon shows again the next time macOS draws it, since its entry is already off; the Live Activity stays hidden until CapyBar starts again. If access to the file goes, the white icon comes back, the switch shows off and the app list says why.

## Permission

CapyBar needs two things: Accessibility, and access to the one list file. Hiding the [access indicator](#the-access-indicator) takes a second file.

**Accessibility.** CapyBar hides icons only with full Accessibility access, and switches back on what it switched off the moment access goes. On macOS 27.0–27.2 it checks `AXIsProcessTrusted()`. macOS 27.3 split the grant into "System & App Protection Override" (every app) and a grant for chosen apps, and `AXIsProcessTrusted()` is true for either. CapyBar reads and presses every app's icons, so on 27.3 it also checks the all-applications target with `AXIsProcessTrustedWithOptions`; a grant for some apps only hides nothing. 27.3 also no longer shows the system's request to an app like CapyBar, so the panel walks you through adding it to the list by hand.

CapyBar hears about changes from the `com.apple.accessibility.api` notification. macOS may post nothing when the list in System Settings changes, so while those steps are on screen CapyBar also checks once a second, and stops when access arrives, the panel closes or you switch to another app.

**The list file.** The container is protected (app data protection), so you pick the file once in an Open panel; [Security](../SECURITY.md#what-capybar-can-access) says what that lets CapyBar do. Without access, reading the file through CFPreferences gives an empty domain, which CapyBar takes as "needs access" when the file exists. CapyBar renews access from its bookmark at launch. If access goes while apps are switched off, the panel asks for the file again; until then those apps stay off (System Settings › Menu Bar switches them on).

## Opening a hidden item

A switched-off app still holds its item in its own `AXExtrasMenuBar`, with its menu under it. On a left click CapyBar tries three ways, and goes on to the next only if nothing opened:

1. **A copy of the menu.** CapyBar reads the menu at that moment, for that app only, and shows its own copy at the clicked icon, over the panel (`MenuCopy`). Choosing an entry presses the app's original menu item (`AXPress`), so the app does exactly what its own menu would. The icon stays hidden.
2. **A press in place.** An item with nothing readable (a popover or window, or a menu attached only on click), or one whose app refused the press on a menu entry, is pressed where it was last drawn. That opens most menus and popovers with the icon still hidden. CapyBar waits up to about a second for a window to open or the app to come to the front (`MenuBarGeometry` says which windows count).
3. **The icon, for a moment.** CapyBar switches the app on, waits for MenuBarAgent to draw the icon and checks that nothing opened late in the meantime. Then it presses the icon with `AXPress` or a real click, and switches it off again once the menu closes.

A right click goes straight to the visible icon and sends a real right click. An app whose icon is not hidden (as with the VPN row) gets its real menu at its own icon. A press on a menu entry that times out counts as done (the app may be showing a dialog), so an entry never runs twice. Each click logs the way it took and why (`menu of` in the `controller` category).

The panel shows app icons, not captures of the menu bar glyphs, so CapyBar never needs Screen Recording.

### Icons behind the overflow arrow

When the bar is full, macOS folds some icons behind an overflow arrow, and their apps publish no status item until the icon is drawn. CapyBar finds them through MenuBarAgent's own windows, where each app with a place in the bar has an element owned by its process; it records only that process ID. Such apps stay in the panel and can be hidden like any other.

If the icon is folded when CapyBar switches the app on for a moment (`FoldedOpener`):

1. CapyBar presses the overflow arrow, so the folded icons are drawn and you see which one opens. It presses the icon like any other and collapses the arrow once the menu closes. An arrow you expanded yourself stays expanded.
2. If the icon is still not drawn, CapyBar presses the app's own element in MenuBarAgent's window, which opens the menu where the icon is folded. A right click has no Accessibility form and skips this step.
3. If neither works, CapyBar says the menu bar has no room.

A delivered press is never repeated another way, so an icon that acts on a click acts once. If a window lies over a drawn icon, CapyBar doesn't press it and says a window covers it.

## VPN

CapyBar reads VPNs from the System Configuration dynamic store. configd reports changes to the network keys CapyBar reads, and each VPN service reports its own status. Nothing polls, nothing is sent anywhere and no permission is needed.

The panel lists connected VPNs first, then disconnected profiles, in System Settings order within each group. A row opens the app's menu when CapyBar can identify the app from its Network Extension. Cisco Secure Client can publish a live tunnel without a configured service. In that case its row appears while `com.cisco.anyconnect` reports a tunnel with a real IPv4 address and opens the Secure Client app's menu if installed.

When no service reports a connection, a tunnel carrying the default route or a real IPv4 address adds a generic VPN row. macOS keeps idle tunnels of its own, so an interface alone doesn't count. The shield appears while any VPN is on. Hover over it for the connected names. **VPN status** in settings turns off the rows and shield together.

## Shortcut and search

The shortcut you record is registered with Carbon's `RegisterEventHotKey`, which delivers only that one combination: no Input Monitoring or Accessibility permission, and no other keystroke is ever seen. While the panel is open, CapyBar reads only its own key presses.

Search matches the names in the panel, ignoring case and accents: prefix first, then word starts, then initials ("im" for iStat Menus), then anywhere. When the selected name starts with what you typed, the rest of it shows in grey after the caret, so you see what Return opens. Tab fills it in; with nothing left to fill, Tab moves on to the next part of the panel.

The search field is an ordinary macOS text field, so typing works in every language: input methods compose (Japanese, Chinese, Korean), dead keys put accents on letters, and ⌥ letters type. The panel handles the arrows, Return, Tab and Escape. Space presses the focused row or inserts a space at the caret in a nonempty search. During composition the input method gets these keys first.

## Where it runs from

CapyBar runs from `/Applications`, `~/Applications` or another folder you choose, for example with Homebrew’s `--appdir`. A downloaded copy installs itself into `/Applications` on first install, wherever it was opened from. For an update, CapyBar looks for an existing installation, including closed copies registered with macOS, and updates it in its own folder. If macOS launches a copy in `/Applications` or `~/Applications` from a temporary read-only folder (App Translocation), CapyBar reopens it from its original location; a translocated copy from any other folder counts as a download.

One copy hides icons at a time. Of two installed copies, it is the one macOS selects for CapyBar’s bundle ID; a copy in Downloads or the Trash doesn’t count. While two copies run, neither hides anything new, and only the one that was running first may write the list and the record: it returns any switches it temporarily enabled and restores the rest when it quits. Once a copy runs alone, it takes over and recovers switches from the record, also after the other crashed. Uninstall waits until the other copy quits.
