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
- If the list doesn't decode (no key, not data, not an array of pairs), hiding turns off and the list is never written. If one entry looks different (not a dictionary, no real `isAllowed`), hiding turns off too, and CapyBar still switches back on the entries it switched off, writing the odd entry back as read. What it can't switch back on, the panel points to System Settings › Menu Bar for. A missing file or key means MenuBarAgent hasn't made the list yet; opening Menu Bar settings once makes it.

### What CapyBar keeps

Before every write CapyBar records, in its own preferences (`switchedOffEntries`), each entry it is about to switch off or on (write-ahead), and after reading the list back it finalizes the record. It records only entries it found on and switched off itself, so an app you switched off in System Settings is never switched on by CapyBar, unless you show that app in CapyBar. Opening such an app's menu from the panel may switch it on for a moment; it goes back off when the menu closes (or at Quit) and is never recorded.

CapyBar flushes the record and checks that every planned change to it was saved. It reads the system list again just before writing. If the plan changes, CapyBar rolls back the pending record and tries once more with the fresh list. A second conflict leaves the list alone until the next check. Unrelated edits are kept. Another writer can still change the list in the short gap between that last read and the write.

At every launch, and after each event in [Reliability](RELIABILITY.md), CapyBar compares the list with the record and what you want:

- An entry it switched off and you still hide stays off; one you no longer hide is switched on.
- An entry it switched off that is on now was switched back on by you in System Settings. That is your choice: CapyBar lets it go and shows the app in the menu bar again. Only System Settings flips these switches, so while CapyBar runs this counts only with System Settings in front (or until 5 s after it left). Otherwise MenuBarAgent re-created the entry, which is allowed by default (seen on 27.3 when a hidden app's helper showed its item), and an app you still hide is switched off again. At launch any "on" is your choice: that is how you bring icons back while CapyBar isn't running.
- A record whose entry is gone stays, marked `gone`, since MenuBarAgent lists removed entries again. If it lists the entry again on (a new entry is allowed by default), that isn't your choice: an app you still hide is switched off again.
- An entry CapyBar switched back on stays in the record, marked `released`, until its icon is seen in the menu bar (see below). If it reads off again before that, MenuBarAgent wrote its stale copy back, not you: CapyBar switches it on again. Once the icon was seen, an "off" is yours as usual.

Quit (also logout, restart, `kill` and the like), **Show All Icons**, an Option-held launch and Uninstall switch back on everything CapyBar switched off. A crash or force quit can't be caught: the icons stay hidden until CapyBar starts again and puts the list right from its record. Without CapyBar, the same switches in System Settings › Menu Bar bring them back.

### Apps macOS hasn't listed yet

An app has an entry once MenuBarAgent lists it, usually as soon as its item first appears. Until then CapyBar has nothing to switch and the icon stays visible. CapyBar watches the list file and checks again when it changes, and 1, 3 and 10 s after a hidden app starts. An app still unlisted after that gets a note in the panel. MenuBarAgent lists apps again when it starts, but CapyBar never restarts it on its own: the whole menu bar blinks.

### When the menu bar stops following the list

MenuBarAgent can stop applying changes until it is restarted: the file has the new value and every item stays. A switched-off item has no place left in MenuBarAgent's own windows (a folded one still has), so 1.5 s after switching apps off CapyBar asks MenuBarAgent through Accessibility which processes still have one. If a switched-off app does, the panel offers **Restart Menu Bar**. Only a click on it restarts MenuBarAgent; launchd starts it again at once.

The same happens the other way: the file says "on" and the icon doesn't come back. Worse, a stalled MenuBarAgent writes its stale "off" back to the file when it next saves the list (as it starts tracking a new app), which looks like the user's own choice (seen on 27.3, December 2026). So 1.5 s after switching apps back on (showing an app, **Show All Icons**, at launch and after MenuBarAgent restarts), CapyBar checks that each app that publishes a status item has a place again. A drawn icon, or a later switch-off that MenuBarAgent applied, ends the `released` record; an app without a place gets the same panel row. A Quit you chose waits for this check and, if icons didn't come back, offers to restart the menu bar before quitting; Uninstall stops and shows everything until you restart it from the panel. After a logout or `kill` the record stays and the next launch checks.

## Permission

CapyBar needs two things: Accessibility, and access to the one list file.

**Accessibility.** CapyBar hides icons only with full Accessibility access, and switches back on what it switched off the moment access goes. On macOS 27.0–27.2 it checks `AXIsProcessTrusted()`. macOS 27.3 split the grant into "System & App Protection Override" (every app) and a grant for chosen apps, and `AXIsProcessTrusted()` is true for either. CapyBar reads and presses every app's icons, so on 27.3 it also checks the all-applications target with `AXIsProcessTrustedWithOptions`; a grant for some apps only hides nothing. 27.3 also no longer shows the system's request to an app like CapyBar, so the panel walks you through adding it to the list by hand.

CapyBar hears about changes from the `com.apple.accessibility.api` notification. macOS may post nothing when the list in System Settings changes, so while those steps are on screen CapyBar also checks once a second, and stops when access arrives, the panel closes or you switch to another app.

**The list file.** The container is protected (app data protection). Without access, reading it through CFPreferences gives an empty domain, which CapyBar takes as "needs access" when the file exists. CapyBar opens an Open panel on the file's folder with only that file enabled; picking it and clicking **Allow** lets CapyBar read and write that one file, and nothing else in the container. CapyBar keeps a security-scoped bookmark of it and renews access from it at launch. Full Disk Access also opens the file, but CapyBar never asks for it. If access goes while apps are switched off, the panel asks for the file again; until then those apps stay off (System Settings › Menu Bar switches them on).

## Opening a hidden item

A switched-off app still holds its item in its own `AXExtrasMenuBar`, with its menu under it. A left click on a hidden item first tries to open that menu without the icon coming back. CapyBar reads it at that moment, for that app only (titles, enabled, checkmark, separators, submenus; at most 4 levels and 300 entries, within 1 s). Reading it makes the app update it, as before opening. CapyBar shows its own copy at the clicked icon, over the panel. Choosing an entry presses the app's original menu item (`AXPress`), so the app does exactly what its own menu would, and its icon stays hidden. An app whose icon is not hidden (as with the VPN row) gets its real menu at its own icon.

If the app refuses the press, CapyBar opens the item as below; a press that times out counts as done (the app may be showing a dialog), so an entry never runs twice. Each click logs the way it took and why (`menu of` in the `controller` category).

An item with nothing readable (a popover or window instead of a menu, or a menu attached only on click) is pressed where it was last drawn, which opens most menus and popovers without the icon coming back. CapyBar then waits up to about a second for something to show: a window of the app hanging from the menu bar, or the app coming to the front (`MenuBarGeometry`). Windows that cover the menu bar or show nothing (invisible overlays) don't count. It presses once, never twice, since a second press would close what the first opened.

If nothing showed (a popover never drawn since its app started, or a SwiftUI window-style item that ignores `AXPress`), CapyBar switches the app on for a moment, waits for MenuBarAgent to draw the icon, presses it (`AXPress`, or a real click if the app doesn't respond), and switches it off again once its menu or window closes. Apps that needed this go that way straight away for the rest of the run. A right click always goes this way and sends a real right click, so the app's own right-click menu opens.

When the bar is full, macOS folds some icons behind an overflow arrow, and their apps publish no status item until the icon is drawn. CapyBar finds them through MenuBarAgent's own windows instead: each app with a place in the bar shows up there as an element owned by its process, and CapyBar records only that process ID. Such apps stay in the panel and can be hidden like any other. If a hidden app's icon doesn't fit when it is switched on for a moment, CapyBar says the menu bar has no room.

The panel shows app icons, not captures of the menu bar glyphs, so CapyBar never needs Screen Recording.

## VPN

CapyBar reads VPNs from the System Configuration dynamic store: configd reports every change to the network keys CapyBar reads, and each VPN service reports its own status, so nothing polls, nothing is sent anywhere and no permission is needed. A VPN that System Settings reports as connected counts first. Otherwise a tunnel counts once it carries the default route or has a real IPv4 address, since macOS keeps idle tunnels of its own (iCloud Private Relay and the like). While one is connected, the capybara shows a shield. The panel's VPN row opens the VPN app's menu like any hidden icon; the app is found from its Network Extension's bundle ID. With no VPN connected, the row shows the first one whose app is installed, as off. **VPN status** in settings turns both off.

## Shortcut and search

The shortcut you record is registered with Carbon's `RegisterEventHotKey`, which delivers only that one combination: no Input Monitoring or Accessibility permission, and no other keystroke is ever seen. While the panel is open, CapyBar reads only its own key presses.

Search matches the names in the panel, ignoring case and accents: prefix first, then word starts, then initials ("im" for iStat Menus), then anywhere. When the selected name starts with what you typed, the rest of it shows in grey after the caret, so you see what Return opens. Tab fills it in; with nothing left to fill, Tab moves on to the next part of the panel.

The search field is an ordinary macOS text field, so typing works in every language: input methods compose (Japanese, Chinese, Korean), dead keys put accents on letters, and ⌥ letters type. The panel handles the arrows, Return, Tab and Escape. Space presses the focused row or inserts a space at the caret in a nonempty search. During composition the input method gets these keys first.

## Running from /Applications

CapyBar hides nothing unless it runs from `/Applications`; a copy opened anywhere else moves itself there and starts again. One copy owns the switches and their record: while another CapyBar runs, this one hides nothing and says so, and Uninstall waits until the other copy quits. A copy that can't hide still switches back on what CapyBar switched off (at launch, on an Option-held launch and at Quit), unless the copy in `/Applications` is running: that one keeps the record.
