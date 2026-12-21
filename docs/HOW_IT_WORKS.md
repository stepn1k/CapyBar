# How CapyBar works

## Hiding

System Settings › Menu Bar › Allow in the Menu Bar has a switch for every app that has shown a menu bar item. Switching an app off removes its items and nothing else. CapyBar hides an app by switching it off there, and shows it again by switching it back on.

Up to 0.10 CapyBar held a private MenuBarAgent "assessment mode" assertion instead. macOS 27.4 beta 1 refuses it to apps without a private Apple entitlement ([#21](https://github.com/stepn1k/CapyBar/issues/21)), so from 0.11 CapyBar uses the switches on every version of macOS 27. They hide only the apps you pick: Focus, Live Activities, Now Playing and the camera and microphone indicator stay, and the clock opens Notification Center as usual.

### The list

The switches live in Control Center's group container:

```
~/Library/Group Containers/group.com.apple.controlcenter/Library/Preferences/group.com.apple.controlcenter.plist
key: trackedApplications (data: a binary property list)
```

The data is an array that alternates keys and entries. A key names the app System Settings shows (`{bundle: {_0: "<bundle ID>"}}`); its entry holds `isAllowed` and the item locations MenuBarAgent matches items by (`menuItemLocations`), with other fields.

- CapyBar writes through CFPreferences with the file's absolute path as the domain, which is what `defaults write <path>` does. That goes through cfprefsd, and MenuBarAgent applies the change within about a second. `UserDefaults(suiteName: "group.com.apple.controlcenter")` would not work: it needs Apple's app-group entitlement and reads another file.
- CFPreferences keeps what it read, and MenuBarAgent adds entries while CapyBar runs, so CapyBar synchronizes before every read. A list written back from a stale copy would drop those entries.
- MenuBarAgent creates every entry; an entry written from scratch is ignored and replaced. So CapyBar only flips `isAllowed` on entries that exist and writes everything else back as it read it, in the same format (`TrackedApplications`).
- An entry is keyed by the app System Settings shows, which is not always the process that draws the item: a helper in `Contents/Library/LoginItems` is listed only among its outer app's item locations. CapyBar finds an app's entry by its key or, with none of its own, by a bundle ID among the item locations (a helper listed under an entry CapyBar already switches for another hidden app takes no other entry). One entry can switch several processes' items, so they hide and show together: hiding one app in CapyBar hides the apps that share its switch too, and every app a switch CapyBar turned off covers joins the cubby, also one that turns out to share it later.
- Showing an app or opening its menu targets its own switch. A helper with a single owner uses that owner's switch. If several owners list the helper, clicking it can bring back switches CapyBar turned off, but leaves switches you turned off alone.
- The panel follows the order of the rows in settings. A helper and its single owner use the same position. If the order saved by 0.10 names only the helper, its owner inherits that position.
- CapyBar skips Apple's own entries, its own entry and keys it can't record (empty or longer than 255 bytes). It also skips a key listed twice with different values, unless it already has a record for that key. In that case restoring switches both on. An app listed only under skipped entries gets a note in the panel.
- If the list doesn't decode (not data, not an array of pairs), hiding turns off and the list is never written. If one entry looks different (not a dictionary, no real `isAllowed`), hiding turns off too, and CapyBar still switches back on the entries it switched off, writing the odd entry back as read. What it can't switch back on, the panel points to System Settings › Menu Bar for. A missing file or key means MenuBarAgent hasn't made the list yet; opening Menu Bar settings once makes it.

### What CapyBar keeps

Before every write CapyBar records, in its own preferences (`switchedOffEntries`), each entry it is about to switch off or on (write-ahead), and after reading the list back it finalizes the record. It records only entries it found on and switched off itself, so an app you switched off in System Settings is never switched on by CapyBar, unless you show that app in CapyBar. Opening such an app's menu from the panel may switch it on for a moment; it goes back off when the menu closes (or at Quit) and is never recorded. That loan is kept only in memory: a crash while the menu is open leaves the switch on, and if the app is also hidden in CapyBar, the next launch switches it off as CapyBar's own, so a later Quit switches it on.

CapyBar flushes the record and checks that every planned change to it was saved. It reads the system list again just before writing. If the plan changes, CapyBar rolls back the pending record and tries once more with the fresh list. A second conflict leaves the list alone until the next check. Unrelated edits are kept. Another writer can still change the list in the short gap between that last read and the write.

At every launch, and after each event in [Reliability](RELIABILITY.md), CapyBar compares the list with the record and what you want:

- An entry it switched off and you still hide stays off; one you no longer hide is switched on.
- When an entry CapyBar switched off comes back on, CapyBar accepts your choice on the first successful check at launch or after a gap in list access. During normal operation it uses a clue. If System Settings is in front or left the front within the last 5 seconds, CapyBar shows the app again. Otherwise it assumes MenuBarAgent re-created the entry with its default value and hides the app again.
- A record whose entry is gone stays, marked `gone`, since MenuBarAgent lists removed entries again. If it lists the entry again on (a new entry is allowed by default), that isn't your choice: an app you still hide is switched off again.
- After switching an entry back on, CapyBar marks it `released` until it sees the app or its helper in the bar. If the switch goes off while System Settings is active or within the same 5-second window, CapyBar respects that change. Otherwise it treats an early "off" as a stale write from MenuBarAgent and restores the switch.

When you show an app, its settings row stays put until you close the panel. If the write fails, the app stays in the cubby so you can try again.

Quit (also logout, restart, `kill` and the like), **Show All Icons**, an Option-held launch and Uninstall switch back on everything CapyBar switched off. A crash or force quit can't be caught: the icons stay hidden until CapyBar starts again and puts the list right from its record. Without CapyBar, the same switches in System Settings › Menu Bar bring them back.

### Apps macOS hasn't listed yet

An app has an entry once MenuBarAgent lists it, usually as soon as its item first appears. Until then CapyBar has nothing to switch and the icon stays visible. CapyBar checks again when the list file changes and shortly after a hidden app starts ([timings](RELIABILITY.md)). An app still unlisted after that gets a note in the panel and a **Restart Menu Bar** offer: MenuBarAgent lists apps again when it starts. CapyBar never restarts it on its own, since the whole menu bar blinks.

### When the menu bar stops following the list

MenuBarAgent can stop applying changes until it is restarted: the file has the new value and every item stays. A switched-off item has no place left in MenuBarAgent's own windows (a folded one still has), so 1.5 s after switching apps off CapyBar asks MenuBarAgent through Accessibility which processes still have one. If a switched-off app does, the panel offers **Restart Menu Bar**. Only a click on it restarts MenuBarAgent; launchd starts it again at once.

A stalled MenuBarAgent can also leave an icon hidden when its switch says "on", then write the old value back on its next save. CapyBar checks for the icon 1.5 seconds after restoring the switch. A place in the bar counts even if the icon is folded behind the overflow arrow. If the app publishes an item with no place in the bar, the panel offers **Restart Menu Bar**. If the app is closed, CapyBar checks again when it or its helper starts. Opening the panel also checks for returning icons. Hiding another app never confirms a return.

When you quit, CapyBar waits for this check if it can check any running apps. If icons are missing, it offers to restart the menu bar. Uninstall stops if icons are missing or a temporary switch change is still outstanding. After logout or `kill` the next launch checks the remaining records.

## Permission

CapyBar needs two things: Accessibility, and access to the one list file.

**Accessibility.** CapyBar hides icons only with full Accessibility access, and switches back on what it switched off the moment access goes. On macOS 27.0–27.2 it checks `AXIsProcessTrusted()`. macOS 27.3 split the grant into "System & App Protection Override" (every app) and a grant for chosen apps, and `AXIsProcessTrusted()` is true for either. CapyBar reads and presses every app's icons, so on 27.3 it also checks the all-applications target with `AXIsProcessTrustedWithOptions`; a grant for some apps only hides nothing. 27.3 also no longer shows the system's request to an app like CapyBar, so the panel walks you through adding it to the list by hand.

CapyBar hears about changes from the `com.apple.accessibility.api` notification. macOS may post nothing when the list in System Settings changes, so while those steps are on screen CapyBar also checks once a second, and stops when access arrives, the panel closes or you switch to another app.

**The list file.** The container is protected (app data protection). Without access, reading it through CFPreferences gives an empty domain, which CapyBar takes as "needs access" when the file exists. CapyBar opens an Open panel on the file's folder with only that file enabled; picking it and clicking **Allow** lets CapyBar read and write that one file, and nothing else in the container. CapyBar keeps a security-scoped bookmark of it and renews access from it at launch. Full Disk Access also opens the file, but CapyBar never asks for it. If access goes while apps are switched off, the panel asks for the file again; until then those apps stay off (System Settings › Menu Bar switches them on).

## Opening a hidden item

A switched-off app still holds its item in its own `AXExtrasMenuBar`, with its menu under it. A left click on a hidden item first tries to open that menu without the icon coming back. CapyBar reads it at that moment, for that app only (titles, enabled, checkmark, separators, submenus; at most 4 levels and 300 entries, within 1 s). Reading it makes the app update it, as before opening. CapyBar shows its own copy at the clicked icon, over the panel. Choosing an entry presses the app's original menu item (`AXPress`), so the app does exactly what its own menu would, and its icon stays hidden. An app whose icon is not hidden (as with the VPN row) gets its real menu at its own icon.

If the app refuses the press, CapyBar opens the item as below; a press that times out counts as done (the app may be showing a dialog), so an entry never runs twice. Each click logs the way it took and why (`menu of` in the `controller` category).

An item with nothing readable (a popover or window instead of a menu, or a menu attached only on click) is pressed where it was last drawn, which opens most menus and popovers without the icon coming back. CapyBar then waits up to about a second for something to show: a window of the app hanging from the menu bar, a new window of the app elsewhere that covers the menu bar or sits at the menu level (a launcher such as Claude's Quick Entry, which covers the whole screen), or the app coming to the front (`MenuBarGeometry`). Windows that were already on screen, floating panels and windows that show nothing don't count.

If nothing showed, CapyBar switches the app on for a moment and waits for MenuBarAgent to draw the icon. Before pressing again it checks the original window list and whether the app came to the front. That catches a popover or launcher that opened late. If needed, CapyBar presses the visible icon with `AXPress` or a real click and switches it off again once the menu closes. Each left click starts fresh. A right click goes straight to the visible icon and sends a real right click.

When the bar is full, macOS folds some icons behind an overflow arrow, and their apps publish no status item until the icon is drawn. CapyBar finds them through MenuBarAgent's own windows instead: each app with a place in the bar shows up there as an element owned by its process, and CapyBar records only that process ID. Such apps stay in the panel and can be hidden like any other. If a hidden app's icon is folded when it is switched on for a moment, CapyBar presses the overflow arrow (`AXPress` on MenuBarAgent's element), so the folded icons are drawn and you see which one opens, presses the icon like any other and collapses the arrow again once the menu closes. An arrow you expanded yourself is left as it is. If the icon is still not drawn, CapyBar presses the app's own element in its MenuBarAgent slot, which opens the menu where the icon is folded; a right click has no Accessibility form and skips this step. A press that was delivered is never repeated another way, so an icon that acts on a click acts once (`FoldedOpener`). Only if neither works does CapyBar say the menu bar has no room. If the icon is drawn but a window lies over it, CapyBar doesn't press it and says a window covers it.

The panel shows app icons, not captures of the menu bar glyphs, so CapyBar never needs Screen Recording.

## VPN

CapyBar reads VPNs from the System Configuration dynamic store: configd reports every change to the network keys CapyBar reads, and each VPN service reports its own status, so nothing polls, nothing is sent anywhere and no permission is needed. A VPN that System Settings reports as connected counts first. Otherwise a tunnel counts once it carries the default route or has a real IPv4 address, since macOS keeps idle tunnels of its own (iCloud Private Relay and the like). While one is connected, the capybara shows a shield. The panel's VPN row opens the VPN app's menu like any hidden icon; the app is found from its Network Extension's bundle ID. With no VPN connected, the row shows the first one whose app is installed, as off. **VPN status** in settings turns both off.

## Shortcut and search

The shortcut you record is registered with Carbon's `RegisterEventHotKey`, which delivers only that one combination: no Input Monitoring or Accessibility permission, and no other keystroke is ever seen. While the panel is open, CapyBar reads only its own key presses.

Search matches the names in the panel, ignoring case and accents: prefix first, then word starts, then initials ("im" for iStat Menus), then anywhere. When the selected name starts with what you typed, the rest of it shows in grey after the caret, so you see what Return opens. Tab fills it in; with nothing left to fill, Tab moves on to the next part of the panel.

The search field is an ordinary macOS text field, so typing works in every language: input methods compose (Japanese, Chinese, Korean), dead keys put accents on letters, and ⌥ letters type. The panel handles the arrows, Return, Tab and Escape. Space presses the focused row or inserts a space at the caret in a nonempty search. During composition the input method gets these keys first.

## Running from /Applications

CapyBar hides nothing unless it runs from `/Applications`; a copy opened anywhere else moves itself there and starts again. One copy owns the switches and their record: while another CapyBar runs, this one hides nothing and says so, and Uninstall waits until the other copy quits. A copy that can't hide still switches back on what CapyBar switched off (at launch, on an Option-held launch and at Quit), unless the copy in `/Applications` is running: that one keeps the record.
