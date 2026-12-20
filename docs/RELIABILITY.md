# Reliability

Hidden icons must stay hidden through the things a Mac does every day. CapyBar hides an app by switching it off in macOS's own Allow in the Menu Bar list ([how it works](HOW_IT_WORKS.md#hiding)). The switches live in a file, so they outlast sleep, MenuBarAgent restarts and app updates by themselves, and nothing has to be sent again. What can change underneath is the list: MenuBarAgent adds entries for new apps and lists apps again when it starts, and you can flip a switch in System Settings. So after each event CapyBar reads the list again and writes only what differs.

The other direction matters as much: every switch CapyBar turned off must come back on when CapyBar stops hiding. Before each write CapyBar records what it is about to switch, in its own preferences, and it reconciles the list with that record at every launch.

## What CapyBar does

| Event | What happens to the switches | What CapyBar does |
|---|---|---|
| MenuBarAgent restarts (crash, `killall`, some system updates) | They stay; MenuBarAgent lists its entries again | Checks the list 1 and 3 s after noticing the new MenuBarAgent, then checks that every app it switched off left the menu bar |
| The Mac wakes from sleep | They stay | Checks the list 2 s after wake |
| Switching back from another user, unlocking | They stay | Checks the list 1 s after the session is active |
| A hidden app updates and relaunches | Its switch stays off | Nothing to do: the icon never comes back |
| A hidden app starts that MenuBarAgent hasn't listed yet | No entry to switch: the icon shows | Switches it off when the list file changes, and checks again 1, 3 and 10 s after the launch. Still unlisted after that: a note in the panel and a **Restart Menu Bar** offer |
| You switch a hidden app on in System Settings | It is on | Lets it go: the app leaves the cubby and the panel says why |
| MenuBarAgent re-creates the entry of a hidden app (allowed by default) | It is on, with System Settings not in front | Switches it off again; the app stays in the cubby |
| You switch a restored app off in System Settings | It is off | Respects the edit even if its icon has yet to appear. Both directions use the same 5-second grace period after leaving System Settings |
| A restored app or its helper starts later | Its switch is on | Checks for its place in the bar after 1.5 s. A panel scan can also confirm it, including a folded icon |
| The list file changes for any other reason | Whatever the writer did | Checks the list 0.3 s later |
| MenuBarAgent stops applying the list (rare) | The file is right, the icons stay, and MenuBarAgent may later write its stale "off" back | 1.5 s after switching apps off, checks that they left the menu bar; 1.5 s after switching apps back on, that they came back. If not, the panel offers **Restart Menu Bar**. CapyBar retries a stale "off" unless it detects a manual change in System Settings. CapyBar never restarts it by itself |
| Accessibility taken away, or **Show All Icons** | — | Switches back on everything it switched off |
| Quit, logout, restart, shutdown, `kill`, Homebrew uninstall | — | Switches back on everything it switched off before it exits. A Quit you chose says so if some stay off (no access to the list), and if icons didn't come back offers to restart the menu bar |
| Restart and login | Switched back on at logout | Switches hidden apps off again at launch: their icons show until CapyBar starts |
| A crash or force quit | They stay off | The next launch reconciles from the record. Holding Option while launching switches everything back on |
| Access to the list file lost | They stay off | The panel asks for the file again. System Settings › Menu Bar switches them on meanwhile. The first successful check after access returns respects those changes |

Several events at once (waking usually restarts MenuBarAgent too) make one check per kind of event, and a repeat replaces the checks still waiting. Nothing is checked while nothing is hidden and CapyBar has nothing to switch back. A read or write that fails leaves a record that still tells the truth, so the next check or launch finishes the job.

The logic is `MenuBarSwitches`, `SwitchLedger` and `SwitchKeeper` in `Sources/CapyBarCore`; the events are wired up in `CubbyController`.

## How it's checked

**Automated** (`swift run CapyBarTests`, runs in CI): `switchPlanTests` covers every cell of the reconcile table, `menuBarSwitchesTests` the record written before the list, failed reads and writes, an unknown format, crashes and Option-held launches, `reliabilityTests` every recheck above, and `regressionTests` whole journeys (quit and relaunch, a crash, a switch flipped in System Settings, an app listed late, lost access). All of it runs against a fake list and a test clock with the shipping delays; no test touches the real list or menu bar.

**On a real Mac** (`scripts/check-reliability.sh`), with CapyBar in /Applications and a running app hidden:

```bash
scripts/check-reliability.sh agent                       # restarts MenuBarAgent, expects a recheck and no stall
scripts/check-reliability.sh quit                        # quits CapyBar, expects every switch back on, opens it again
scripts/check-reliability.sh relaunch com.example.App    # quits and reopens a hidden app, expects no failures (exit 2: nothing in the log either way)
scripts/check-reliability.sh report 30                   # after sleep, a restart or a user switch: what happened
```

`agent` makes the whole menu bar redraw once. The script reads only the `[event=…]` markers in CapyBar's log lines (`LogEvent` in `Sources/CapyBarCore/Log.swift`), and a test checks that every marker it looks for is one the app writes, so rewording a log line can't break it.

Sleep, restart and a crash can't be scripted safely, so check them by hand:

1. Hide an app that's running. Sleep the Mac (Apple menu → Sleep), wait a minute, wake it. The icon stays hidden. `scripts/check-reliability.sh report 5` shows `reconcile.done trigger=woke`.
2. Restart with Open at Login on. After login the icons of hidden apps go once CapyBar starts. `report 5` shows `reconcile.done trigger=launch` and no `switches.failed`.
3. Update a hidden app (or quit and reopen it). Its icon stays hidden and still opens from the panel.
4. Switch to another user and back. `report 5` shows `reconcile.done trigger=sessionActivated`.
5. Force quit CapyBar in Activity Monitor. Hidden icons stay hidden. Open CapyBar while holding Option: every icon comes back, and `defaults read app.capybar.CapyBar switchedOffEntries` is empty or lists only `gone` records (entries macOS no longer lists) and `released` ones (switched back on, until their icons are seen).

For the full log, see the `log show` command in [AGENTS.md](../AGENTS.md#gotchas).
