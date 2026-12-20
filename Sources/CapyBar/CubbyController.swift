import AppKit
import CapyBarCore
import Observation
import os

private let logger = Log.logger("controller")

/// Reacts to app launches, quits and user actions. No polling while idle.
@MainActor
@Observable
final class CubbyController {

    struct AppEntry: Identifiable {
        let bundleID: String
        let name: String
        let icon: NSImage?
        /// False for a hidden app that is not running: it is listed so the user still
        /// sees everything in the cubby and can take it out.
        var isRunning = true
        var id: String { bundleID }
    }

    struct PanelEntry: Identifiable {
        let bundleID: String
        /// Nil for a hidden app that is not running: it has no menu bar icon to open,
        /// so clicking it launches the app instead.
        let item: MenuBarItem?
        /// Set for a hidden app that runs but whose icons the scan did not find (see
        /// `Allowlist.needsUnscannedEntry`). Clicking it reveals the app first and looks
        /// for its icon then.
        var pid: pid_t? = nil
        let title: String
        let icon: NSImage?
        var isRunning: Bool { item != nil || pid != nil }
        var id: String {
            if let item { return item.id }
            return pid != nil ? "unscanned:\(bundleID)" : "notRunning:\(bundleID)"
        }
    }

    /// Delays of the one-shot checks for a status item after a never-seen app launches.
    static let newAppChecks: [Duration] = [.seconds(3), .seconds(10)]
    /// Candidates are dropped right after the last check.
    static let candidateLifetime: Duration = .seconds(11)
    static let launchDebounce: Duration = .milliseconds(500)
    /// How long a revealed app that was never laid out may take to publish its icons:
    /// MenuBarAgent applies the switched-on entry within about a second first.
    static let revealTimeout: TimeInterval = 2.5
    /// A click on an icon that fails this soon brings the panel back with the reason.
    /// Later, the user has likely moved on, and the reason waits for the next opening.
    static let failureReopenWindow: Duration = .seconds(5)

    // Derived lists are rebuilt only when their inputs change, never per SwiftUI render.
    private(set) var appEntries: [AppEntry] = []
    private(set) var panelEntries: [PanelEntry] = []
    private(set) var hidden: Set<String>
    private(set) var appOrder: [String]
    private(set) var isScanning = false
    private(set) var isBusy = false

    struct MenuCopySession {
        enum Phase { case reading, slow, open }

        // A second click on the same icon must not reuse a pending read.
        let request = UUID()
        let itemID: String
        let fromPanel: Bool
        var phase = Phase.reading
    }

    private(set) var menuCopySession: MenuCopySession?
    // Avoid flashing the spinner for fast reads.
    static let slowMenuRead: Duration = .milliseconds(300)
    @ObservationIgnored private var isPanelOpen = false
    var acceptsOpen: Bool { !isBusy && menuCopySession == nil }
    /// A move to /Applications started from the panel is under way.
    private(set) var isMoving = false
    /// The last thing that happened, until the panel has shown it (see `PanelNotes`).
    private(set) var notes = PanelNotes()
    /// Why hiding doesn't work right now. Unlike a note it stays while it holds, and
    /// goes once hiding works again or nothing needs hiding.
    private(set) var hidingProblem: String?
    private(set) var accessSetup = AccessSetup(
        manual: AccessibilityTrust.isAddedByHand, grant: AccessibilityTrust.grant
    ) {
        didSet {
            if oldValue.isPinned != accessSetup.isPinned { addingAccessChanged(accessSetup.isPinned) }
        }
    }
    var isTrusted: Bool { accessSetup.grant == .allApps }
    var isAddingAccess: Bool { accessSetup.isPinned }
    /// On while registered, also when macOS still waits for the user's approval.
    private(set) var opensAtLogin = false
    private(set) var loginItemNeedsApproval = false

    /// Nothing was remembered before this launch.
    let isFirstRun: Bool
    /// Called once Accessibility is granted while CapyBar runs.
    @ObservationIgnored var onTrustGranted: (() -> Void)?
    /// Tells the status item to keep the panel open while the user adds CapyBar.
    @ObservationIgnored var onAddingAccessChange: ((Bool) -> Void)?
    /// Makes the panel take keystrokes (set by the status item, which owns the panel).
    @ObservationIgnored var takeKeyboard: (() -> Void)?
    /// Opens the panel (set by the status item), to show why a click on an icon failed.
    @ObservationIgnored var showPanel: (() -> Void)?
    @ObservationIgnored var showMenuCopy:
        ((_ entries: [MenuCopyEntry], _ request: UUID, _ choose: @escaping @MainActor (Int) -> Void) -> Void)?
    @ObservationIgnored var closePanel: (() -> Void)?
    /// Opens the panel where the user left off (set by the status item), after the Open
    /// panel for the menu bar list closes.
    @ObservationIgnored var reopenPanel: (() -> Void)?
    /// Called when the shortcut changes, so the status item's tooltip can show it.
    @ObservationIgnored var onHotkeyChange: (() -> Void)?

    var hideNewApps: Bool {
        didSet { prefs.hideNewApps = hideNewApps }
    }

    /// Hidden apps that are not running also appear in the cubby, greyed out.
    var showsNotRunningApps: Bool {
        didSet {
            guard showsNotRunningApps != oldValue else { return }
            prefs.showsNotRunningApps = showsNotRunningApps
            rebuildEntries()
        }
    }

    /// A shield on the capybara while a VPN is connected, and the VPN's row in the panel.
    var showsVPNStatus: Bool {
        didSet {
            guard showsVPNStatus != oldValue else { return }
            prefs.showsVPNStatus = showsVPNStatus
            if showsVPNStatus {
                networkWatch.start()
            } else {
                networkWatch.stop()
                setVPN(nil)
            }
        }
    }

    /// The VPN to show; nil when none is set up or showing it is off.
    private(set) var vpn: VPNStatus?
    /// Called when `vpn` changes, so the status item can redraw the capybara.
    @ObservationIgnored var onVPNChange: (() -> Void)?

    /// Reset when the panel closes.
    var showsSettings = false

    /// The settings' own switches and links, in the order drawn under the apps, for the
    /// keyboard.
    enum OptionRow: String, CaseIterable {
        /// The tiles, left to right, then the card's rows.
        case hideNewApps, vpnStatus, checksForUpdates, shortcut, showsNotRunningApps, openAtLogin
        /// The link to Login Items, only while macOS waits for the user's approval.
        case loginApproval
        /// The buttons to System Settings under the card, left to right.
        case menuBarSettings, loginItemsSettings

        /// The tiles, which `allCases` lists first. Three fit the panel's width.
        static let tiles: [OptionRow] = [.hideNewApps, .vpnStatus, .checksForUpdates]
        /// The buttons to System Settings, which `allCases` lists last, side by side like
        /// the tiles.
        static let systemSettings: [OptionRow] = [.menuBarSettings, .loginItemsSettings]

        /// The row's ID among the settings rows. A bundle ID holds only letters, digits,
        /// "-" and ".", so the "#" keeps an app named like an option from sharing its ID.
        var rowID: String { "#" + rawValue }

        init?(rowID: String) {
            guard rowID.hasPrefix("#") else { return nil }
            self.init(rawValue: String(rowID.dropFirst()))
        }
    }

    /// The zone Tab or an arrow chose, while the panel still shows it. The navigator hears of a zone
    /// going only at the next key, so the views ask here.
    var panelFocus: PanelNavigator.Zone? {
        navigator.focus.flatMap { panelZones.contains($0) ? $0 : nil }
    }

    /// The settings row the keyboard chose (a bundle ID or an `OptionRow.rowID`), while the
    /// focus is on the rows.
    var focusedSettingsRowID: String? {
        panelFocus == .settingsRows ? navigator.rowID : nil
    }

    func isFocused(_ option: OptionRow) -> Bool {
        focusedSettingsRowID == option.rowID
    }

    func isFocused(_ entry: AppEntry) -> Bool {
        focusedSettingsRowID == entry.bundleID
    }

    /// Nothing is hidden yet: the panel offers Choose Apps… where the icons would be.
    var showsChooseApps: Bool {
        isReady && !isPaused && panelEntries.isEmpty && !isScanning && hidden.isEmpty && !showsSettings
    }

    /// The panel's keyboard state: search query, matches, selection, search field.
    private(set) var navigator = PanelNavigator(columns: PanelMetrics.columns)

    /// What the panel shows: the icons that match the search, best first.
    var visibleEntries: [PanelEntry] {
        navigator.results.compactMap { panelEntries.indices.contains($0) ? panelEntries[$0] : nil }
    }

    /// Searching and opening an icon only mean something while there are icons.
    private var hasIconKeys: Bool { isTrusted && !isPaused && !panelEntries.isEmpty }

    /// What Tab and the arrows move between, in panel order: what the panel shows and
    /// can press now.
    private var panelZones: [PanelNavigator.Zone] {
        var shown = PanelNavigator.Shown()
        shown.icons = hasIconKeys
        shown.resume = isPaused
        shown.chooseApps = showsChooseApps
        shown.restartMenuBar = menuBarProblem != nil
        shown.vpn = vpn != nil && canOpenVPNApp && !isBusy
        shown.update = Updater.shared.available != nil
        shown.moveToApplications = canMoveToApplications
        shown.settings = showsSettings
        return PanelNavigator.zones(for: shown)
    }

    /// The settings' rows, by ID, in the order drawn: the apps (bundle IDs), then the
    /// tiles and the card under them (`OptionRow.rowID`).
    private var settingsRows: [String] {
        appEntries.map(\.bundleID)
            + OptionRow.allCases.filter { $0 != .loginApproval || loginItemNeedsApproval }.map(\.rowID)
    }

    /// Where in `settingsRows` rows sit side by side: the tiles right after the apps, and
    /// the buttons to System Settings at the end.
    private func settingsTiles(in rows: [String]) -> [Range<Int>] {
        assert(OptionRow.allCases.starts(with: OptionRow.tiles), "The tiles come first in OptionRow")
        assert(
            OptionRow.allCases.reversed().starts(with: OptionRow.systemSettings.reversed()),
            "The System Settings buttons come last in OptionRow")
        return [
            appEntries.count..<(appEntries.count + OptionRow.tiles.count),
            (rows.count - OptionRow.systemSettings.count)..<rows.count,
        ]
    }

    /// A key-down while the panel is open, already translated (`PanelKeyRoute`). Returns
    /// what the panel must do; `.ignored` lets the event go on to the system. Escape
    /// always closes.
    /// `isRepeat`: the key is held down (`PanelNavigator.handle`).
    func handlePanelKey(_ route: PanelKeyRoute, isRepeat: Bool = false) -> PanelNavigator.Effect {
        guard isReady else { return route == .key(.escape) ? .close : .ignored }
        updateNavigatorZones()
        if !hasIconKeys {
            // Without icons there is no search: only Tab, Escape, the arrows (which start
            // at the top) and the keys that work where Tab or the arrows went.
            switch route {
            case .key(.tab), .key(.backTab), .key(.escape), .key(.left), .key(.right), .key(.up), .key(.down): break
            case .key(.returnKey), .key(.space), .key(.moveItemUp), .key(.moveItemDown):
                if navigator.isOnIcons { return .ignored }
            default: return .ignored
            }
        }
        switch route {
        case .passThrough, .textInput:
            return .ignored
        case .openSearch:
            navigator.openSearch()
            return .handled
        case .key(let key):
            let effect = navigator.handle(key, isRepeat: isRepeat)
            switch effect {
            case .activate(.settings):
                showsSettings.toggle()
            case .activate(.resume):
                isPaused = false
            case .activate(.chooseApps):
                showsSettings = true
            case .activate(.moveToApplications):
                moveToApplications()
            case .activate(.restartMenuBar):
                restartMenuBar()
            case .activate(.settingsRows):
                if let id = navigator.rowID { pressSettingsRow(id) }
            case .moveRow(let row, let step):
                moveSettingsRow(row, by: step)
            default:
                return effect
            }
            return .handled
        }
    }

    /// Return or Space on a settings row: flips its switch, records the shortcut, or opens
    /// System Settings.
    private func pressSettingsRow(_ id: String) {
        switch OptionRow(rowID: id) {
        case .hideNewApps: hideNewApps.toggle()
        case .showsNotRunningApps: showsNotRunningApps.toggle()
        case .shortcut: isRecordingHotkey = true
        case .vpnStatus: showsVPNStatus.toggle()
        case .openAtLogin: if canHide { setOpensAtLogin(!opensAtLogin) }
        case .checksForUpdates: Updater.shared.checksAutomatically.toggle()
        case .loginApproval, .loginItemsSettings: LoginItem.openSystemSettings()
        case .menuBarSettings: openMenuBarSettings()
        case nil:
            guard appEntries.contains(where: { $0.bundleID == id }) else { return }
            setHidden(!hidden.contains(id), for: id)
        }
    }

    /// System Settings at Menu Bar, where macOS shows or hides its own items and where the
    /// apps CapyBar hides are switched off. Opening it makes no request.
    func openMenuBarSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// ⌥↑ ⌥↓ on an app: the same reordering as dragging. The apps come first in
    /// `settingsRows`, so `row` is also their index; the switches under them stay put.
    private func moveSettingsRow(_ row: Int, by step: Int) {
        let target = row + step
        guard appEntries.indices.contains(row), appEntries.indices.contains(target) else { return }
        // `moveApps` takes List's destination: the index before the move.
        // The choice is kept by bundle ID, so it moves with the row.
        moveApps(from: IndexSet(integer: row), to: step > 0 ? target + 1 : target)
    }

    private func updateNavigatorZones() {
        let rows = settingsRows
        navigator.setZones(panelZones, rows: rows, tiles: settingsTiles(in: rows))
    }

    var acceptsTyping: Bool { isReady && hasIconKeys }

    /// What the field should show instead of `text`, if anything (`PanelNavigator.edit`).
    func editSearch(_ text: String, isComposing: Bool) -> String? {
        guard acceptsTyping else { return nil }
        updateNavigatorZones()
        return navigator.edit(text, isComposing: isComposing)
    }

    /// Drops what an input method is composing, so it never comes back into a search
    /// that was cleared.
    @ObservationIgnored var discardComposition: (() -> Void)?

    /// The field's clear button.
    func clearSearch() {
        discardComposition?()
        navigator.clearSearch()
    }

    /// The panel opened: from the shortcut, the search field shows and the first icon is
    /// selected, so typing and Return both work at once.
    func panelOpened(fromKeyboard: Bool) {
        if fromKeyboard { navigator.openSearch() }
        isPanelOpen = true
        if isAddingAccess { watchGrantWhileAdding() }
        // Before Accessibility is granted the panel shows the request instead of notes.
        notes.panelOpened(showsNotes: isReady)
    }

    /// Which setup screen the panel shows, `.ready` once it can show the icons. A copy that
    /// can't hide (see `canHide`) never reads the list, so it needs Accessibility only.
    var setupStep: SetupStep {
        guard canHide else { return isTrusted ? .ready : .accessibility }
        return SetupStep.next(trusted: isTrusted, list: listStatus)
    }

    /// The panel can show the icons and the notes under them.
    var isReady: Bool { setupStep == .ready }

    /// The panel closed: what it showed has been seen. Safe to call more than once.
    func panelClosed() {
        isPanelOpen = false
        // Closing the panel ends this try at adding CapyBar: no spinner left waiting, and
        // the next open reads the grant afresh. A grant made later still takes effect.
        if accessSetup.phase != .idle { accessSetup.stop() }
        // A copy asked for from the panel would open over nothing, or over a panel opened since.
        if menuCopySession?.fromPanel == true { menuCopySession = nil }
        navigator.reset()
        notes.panelClosed()
        refusedHotkey = nil
    }

    /// Temporarily shows every icon. Not remembered across launches.
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            if isPaused {
                switchKeeper.cancel()
                cancelStallCheck()
                if !isNotShown { menuBarProblem = nil }
                notes.everythingShown()
            }
            apply()
        }
    }

    /// The global shortcut that opens the panel, nil when none is set.
    private(set) var hotkey: KeyCombo?
    /// A new shortcut macOS just refused. It was an attempt, so it is said until the
    /// panel closes.
    private var refusedHotkey: KeyCombo?
    /// The saved shortcut isn't registered: macOS or another app holds it. Said for as
    /// long as that holds.
    private var isSavedHotkeyTaken = false
    /// Why the shortcut doesn't work; shown under the shortcut setting.
    var hotkeyProblem: String? {
        (refusedHotkey ?? (isSavedHotkeyTaken ? hotkey : nil)).map(Self.shortcutTaken)
    }

    /// Registers the saved shortcut again and remembers whether macOS took it.
    private func registerSavedHotkey() {
        isSavedHotkeyTaken = !HotkeyCenter.shared.register(hotkey)
    }
    /// While the settings record a new shortcut the current one is off, so pressing it
    /// again records it instead of closing the panel.
    var isRecordingHotkey = false {
        didSet {
            guard isRecordingHotkey != oldValue else { return }
            if isRecordingHotkey {
                refusedHotkey = nil
                isSavedHotkeyTaken = false
                HotkeyCenter.shared.unregister()
            } else {
                registerSavedHotkey()
            }
        }
    }

    let ownID: String
    /// Why this copy cannot hide, if it cannot (see `InstallLocation`).
    let installProblem: InstallLocation.Problem?
    /// Only the copy in /Applications that LaunchServices knows hides icons: one copy owns
    /// the switches and their record (a second one sharing the settings would fight it),
    /// and a copy run from elsewhere may lose its grants.
    var canHide: Bool { installProblem == nil }

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let presser = ItemPresser()
    @ObservationIgnored private let scanQueue = DispatchQueue(label: "app.capybar.scan", qos: .userInitiated)
    @ObservationIgnored private var items: [MenuBarItem] = []
    /// Apps with an icon in the bar that the item scan did not find, typically folded
    /// behind macOS's overflow arrow.
    @ObservationIgnored private var unscannedOwners: Set<String> = []
    /// Pause hiding for the group, but only the clicked app can borrow a user's switch.
    @ObservationIgnored private var revealSession: (target: String, group: Set<String>)?
    private var revealed: Set<String> { revealSession?.group ?? [] }
    /// Apps the user just showed in CapyBar: their switches go on even if CapyBar didn't
    /// turn them off (`MenuBarSwitches.apply`'s `forceOn`).
    @ObservationIgnored private var pendingShow: Set<String> = []
    /// Hidden apps MenuBarAgent hasn't listed yet: their icons still show until it does.
    @ObservationIgnored private var unlisted: Set<String> = []
    /// Entry keys the user had switched off that a reveal switched on: switched back off,
    /// unrecorded, once the reveal ends (they stay the user's, never CapyBar's).
    @ObservationIgnored private var lentKeys: Set<String> = []
    /// Apps whose item showed nothing when pressed where it is: their next click reveals
    /// them at once. For this run only.
    @ObservationIgnored private var opensInBar: Set<String> = []
    @ObservationIgnored private var runningObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastRunning: Set<String> = []
    /// Never-seen apps waiting for their status-item check, with the time after which
    /// they are dropped.
    @ObservationIgnored private var autoHideCandidates: [String: ContinuousClock.Instant] = [:]
    /// In-memory copy of `prefs.known`, for telling new apps apart (`considerNewApps`).
    @ObservationIgnored private var known: Set<String> = []
    /// In-memory copy of `prefs.iconless`.
    @ObservationIgnored private var iconless: Set<String>
    /// Waits for a revealed app's icons; separate from `scanQueue` so a scan opened
    /// meanwhile does not queue behind it.
    @ObservationIgnored private let revealQueue = DispatchQueue(label: "app.capybar.reveal", qos: .userInitiated)
    @ObservationIgnored private var runningCheckScheduled = false
    /// When the user last clicked an icon in the panel.
    @ObservationIgnored private var lastClick = ContinuousClock.Instant.now
    @ObservationIgnored private var trustObserver: NSObjectProtocol?
    @ObservationIgnored private var grantWatch: Task<Void, Never>?
    @ObservationIgnored private var addingObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var agentWatch = MenuBarAgentWatch(currentPID: nil)
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    /// Switches CapyBar's apps in macOS's "Allow in the Menu Bar" list and keeps the record
    /// of what it switched off (see `MenuBarSwitches`).
    @ObservationIgnored private lazy var switches = MenuBarSwitches(
        store: ControlCenterListStore(), prefs: prefs, ownBundleID: ownID)
    /// The list's state as last read: whether CapyBar can hide, or which setup step is next.
    private(set) var listStatus: MenuBarSwitches.Status = .noList {
        // Apps sharing a switch fold into one row only while the list can be read.
        didSet { if (oldValue == .ready) != (listStatus == .ready) { rebuildEntries() } }
    }
    /// The user picked a file in the Open panel, and CapyBar still can't open the list.
    private(set) var listChoiceFailed = false
    /// The panel steps aside while the Open panel for the list is on screen.
    private(set) var isChoosingListFile = false
    /// CapyBar had switched apps off when it lost access to the list: the setup step says so.
    var listAccessLost: Bool { listStatus == .needsAccess && !switches.ledger.isEmpty }
    /// Checks the list again after MenuBarAgent restarts, the Mac wakes, the session comes
    /// back, the list file changes or a hidden app waits for its entry (see `SwitchKeeper`).
    @ObservationIgnored private lazy var switchKeeper = SwitchKeeper(
        isWanted: { [weak self] in self?.wantsReconcile ?? false },
        hasUnlisted: { [weak self] in !(self?.unlistedRunning.isEmpty ?? true) },
        reconcile: { [weak self] trigger, isLast in self?.reconcile(trigger, isLast: isLast) })
    @ObservationIgnored private lazy var listWatch = ListFileWatch { [weak self] in
        self?.switchKeeper.trigger(.listChanged)
    }

    /// Why the menu bar doesn't follow the switches, with the "Restart Menu Bar" row.
    enum MenuBarProblem: Equatable {
        /// Switched-off items stayed: MenuBarAgent stopped applying changes.
        case stalled
        /// Hidden apps still drawn that MenuBarAgent hasn't listed, by bundle ID.
        case unlisted(Set<String>)
        /// Apps CapyBar switched back on whose icons didn't come back, by bundle ID:
        /// MenuBarAgent stopped applying changes. Said also while nothing is hidden.
        case notShown(Set<String>)
    }

    private(set) var menuBarProblem: MenuBarProblem?
    /// The user's restart of the menu bar is under way: the row's button waits.
    private(set) var isRestartingMenuBar = false
    /// Checks about 1.5 s after a switch-off that the items left the menu bar.
    @ObservationIgnored private lazy var stallChecks = StallCheckSchedule { [weak self] keys, generation in
        self?.runStallCheck(keys, generation: generation)
    }
    /// About 1.5 s after switching entries back on: did their items come back?
    @ObservationIgnored private lazy var shownChecks = StallCheckSchedule { [weak self] keys, generation in
        self?.runShownCheck(keys, generation: generation)
    }
    /// Entries CapyBar had switched back on when the waiting stall check was scheduled. If
    /// MenuBarAgent applies that later switch-off, it applied these too.
    @ObservationIgnored private var releasedBeforeStallCheck: Set<String> = []
    /// The next stall check also looks for hidden apps still waiting for their entry.
    @ObservationIgnored private var checksUnlisted = false
    /// Quit, logout or Uninstall is under way: nothing hides any more, only the restore runs.
    @ObservationIgnored private(set) var isShuttingDown = false
    /// macOS logs out, restarts or shuts down: a failed restore is logged, not asked about.
    @ObservationIgnored private(set) var isPoweringOff = false
    @ObservationIgnored private lazy var networkWatch = NetworkWatch { [weak self] snapshot in
        self?.networkChanged(snapshot)
    }
    /// With nothing chosen yet the cubby is empty, so the panel opens on the app list.
    var wantsSettingsOnOpen: Bool {
        isReady && !isPaused && hidden.isEmpty
    }

    init(prefs: Preferences = Preferences()) {
        self.prefs = prefs
        isFirstRun = prefs.known.isEmpty
        hidden = prefs.hidden
        iconless = prefs.iconless
        appOrder = prefs.appOrder
        hideNewApps = prefs.hideNewApps
        showsNotRunningApps = prefs.showsNotRunningApps
        showsVPNStatus = prefs.showsVPNStatus
        hotkey = prefs.hotkey
        ownID = Bundle.main.bundleIdentifier ?? ""
        installProblem = Self.findInstallProblem(bundleID: ownID)
    }

    private static func findInstallProblem(bundleID: String) -> InstallLocation.Problem? {
        let own = Bundle.main.bundleURL
        func resolved() -> String? {
            guard !bundleID.isEmpty else { return nil }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map(AppIdentity.canonicalPath)
        }
        var problem = InstallLocation.problem(bundlePath: AppIdentity.canonicalPath(own), resolvedPath: resolved())
        // Right after a move, LaunchServices may still point at the download's
        // translocated view or at the trashed copy: register this copy and look again.
        if case .otherCopy(let path) = problem, path.map(InstallLocation.isLeftover) ?? true {
            LSRegisterURL(own as CFURL, true)
            problem = InstallLocation.problem(bundlePath: AppIdentity.canonicalPath(own), resolvedPath: resolved())
        }
        return problem
    }

    /// Why hiding is off because of where CapyBar runs. Kept apart from `notes`, which
    /// go once seen, so it never goes away while it holds.
    var installMessage: String? {
        switch installProblem {
        case .outsideApplications:
            return "To hide icons, CapyBar must run from the Applications folder."
        case .otherCopy(let path?):
            let folder = FileManager.default.displayName(atPath: (path as NSString).deletingLastPathComponent)
            return "Another copy of CapyBar, in \(folder), stops this one from hiding icons. "
                + "Move it to the Trash and open CapyBar again."
        case .otherCopy(nil):
            return "macOS doesn’t know this copy of CapyBar yet. Quit it and open it again."
        case nil:
            return nil
        }
    }

    /// The panel offers the move a downloaded copy makes by itself at launch.
    var canMoveToApplications: Bool {
        installProblem == .outsideApplications && AppMover.canMove(bundleID: ownID) && !isMoving
    }

    // MARK: - Lifecycle

    func start() {
        // First: the Option check below already reads and writes the list.
        renewListAccess()
        // Safe mode: hold Option while launching to start with everything visible. Every
        // switch CapyBar turned off goes back on.
        if NSEvent.modifierFlags.contains(.option) { isPaused = true }
        // A copy outside /Applications is a build being tried out: don't make it a
        // login item.
        if canHide, !prefs.loginItemOffered {
            prefs.loginItemOffered = true
            setOpensAtLogin(true)
        } else {
            refreshLoginItem()
        }
        // Also while trusted: hiding must stop the moment the grant goes.
        watchForTrust()

        let running = runningBundleIDs
        // First launch: everything that runs now is "known" and stays visible.
        if prefs.known.isEmpty { prefs.known = running }
        known = prefs.known
        lastRunning = running
        agentWatch = MenuBarAgentWatch(currentPID: MenuBarAgentWatch.currentPID())

        // KVO on runningApplications, not didLaunchApplicationNotification: the
        // notification is not posted for LSUIElement apps, which most menu bar apps are.
        runningObservation = NSWorkspace.shared.observe(\.runningApplications, options: []) {
            @Sendable [weak self] _, _ in
            DispatchQueue.main.async { self?.scheduleRunningAppsCheck() }
        }
        watchSleepAndSessions()
        if showsVPNStatus { networkWatch.start() }
        // A shortcut another app took meanwhile is kept, so it works again once freed.
        if hotkey != nil { registerSavedHotkey() }
        // Apps launched at login before CapyBar and never seen: check them like new ones.
        considerNewApps(running.subtracting(known))
        // The launch reconcile: after a crash this is what puts the switches right again.
        switchKeeper.reconcileNow(.launch)
        launchReconciled = true
    }

    /// Renews access to the list file from the bookmark saved when the user picked it. Also
    /// in a copy that can't hide: it still switches back on what CapyBar switched off.
    private func renewListAccess() {
        guard let bookmark = prefs.listBookmark else { return }
        switch ListFileAccess.renew(from: bookmark) {
        case .ok, .failed: break
        case .refreshed(let fresh): prefs.listBookmark = fresh
        }
    }

    /// The switches live in a file and outlast sleep and a switch to another user, but the
    /// user or MenuBarAgent may have changed the list meanwhile, so it is checked again.
    private func watchSleepAndSessions() {
        let center = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, SwitchKeeper.Trigger)] = [
            (NSWorkspace.didWakeNotification, .woke),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionActivated),
        ]
        workspaceObservers = events.map { name, trigger in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.switchKeeper.trigger(trigger) }
            }
        }
        lastFrontmostID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated { self?.frontmostChanged(to: id) }
            })
        workspaceObservers.append(
            center.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.isPoweringOff = true }
            })
    }

    // MARK: - Who flipped a switch

    private static let systemSettingsID = "com.apple.systempreferences"
    /// How long after System Settings leaves the front a switched-on entry still counts as
    /// the user's.
    private static let settingsGrace: Duration = .seconds(5)
    @ObservationIgnored private var lastFrontmostID: String?
    @ObservationIgnored private var settingsLeftAt: ContinuousClock.Instant?
    /// The launch reconcile ran: from now on, an "on" nobody could have flipped is
    /// MenuBarAgent's.
    @ObservationIgnored private var launchReconciled = false

    private func frontmostChanged(to id: String?) {
        if lastFrontmostID == Self.systemSettingsID, id != Self.systemSettingsID { settingsLeftAt = .now }
        lastFrontmostID = id
    }

    /// Whether an entry CapyBar switched off that reads on can be the user's doing. Only
    /// System Settings flips these switches, and it is in front while the user does. While
    /// CapyBar wasn't running anything goes: that is how the user brings icons back then.
    /// Otherwise MenuBarAgent re-created the entry, allowed by default (seen on 27.3 after
    /// a hidden app's helper showed up), and CapyBar switches it off again.
    private var userCanSwitch: Bool {
        guard launchReconciled else { return true }
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.systemSettingsID { return true }
        guard let left = settingsLeftAt else { return false }
        return ContinuousClock.now - left < Self.settingsGrace
    }

    /// The panel's button for a copy outside /Applications that did not move itself at
    /// launch. On success CapyBar quits and the moved copy starts.
    func moveToApplications() {
        guard canMoveToApplications else { return }
        isMoving = true
        if let failure = AppMover.moveAndRelaunch(bundleID: ownID) {
            isMoving = false
            notes.post(.general(failure.message))
        } else {
            NSApp.terminate(nil)
        }
    }

    /// Shown when the automatic move at launch did not work.
    func reportMoveFailure(_ text: String) {
        notes.post(.general(text))
    }

    /// Quitting: every switch CapyBar turned off goes back on. Returns false when some
    /// stay off (no access to the list any more); then the next launch, an Option-held
    /// launch or System Settings brings them back. Safe to call more than once.
    @discardableResult
    func prepareToQuit() -> Bool {
        beginShutdown()
        return restoreSwitches()
    }

    func stop() {
        prepareToQuit()
        runningObservation?.invalidate()
        runningObservation = nil
        workspaceObservers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        workspaceObservers = []
        networkWatch.stop()
        HotkeyCenter.shared.unregister()
        ListFileAccess.stopAccessing()
    }

    /// Whether `iconsNotBack` has anything to look at: entries CapyBar just switched back
    /// on whose apps run, with Accessibility to see them.
    var canCheckIconsBack: Bool {
        let keys = switches.releasedKeys
        return isTrusted && !keys.isEmpty && runningProcesses(ofKeys: keys).values.contains { !$0.isEmpty }
    }

    /// After a restore at Quit or Uninstall: waits for MenuBarAgent, then returns the
    /// running apps whose icons didn't come back (empty when all did, or nothing could be
    /// checked). MenuBarAgent can stop applying the list while the file says "on"; only a
    /// restart of it brings them back.
    func iconsNotBack() async -> Set<String> {
        guard canCheckIconsBack else { return [] }
        let keys = switches.releasedKeys
        let running = runningProcesses(ofKeys: keys)
        try? await Task.sleep(for: MenuBarStall.checkDelay)
        let queue = scanQueue
        let verdict = await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: Self.checkShown(running)) }
        }
        guard case .checked(let shown, let missing) = verdict else { return [] }
        switches.confirmShown(missing.isEmpty ? keys : shown)
        guard !missing.isEmpty else { return [] }
        logger.error(
            "switched-on icons didn’t come back \(LogEvent.menuBarNotShown.tag("n=\(missing.count)"), privacy: .public)"
        )
        let ids = switches.itemBundleIDs(ofKeys: missing).intersection(runningBundleIDs)
        return ids.isEmpty ? missing : ids
    }

    /// At Quit, from the alert's button: the user chose to restart the menu bar.
    func restartMenuBarBeforeQuitting() {
        guard let pid = MenuBarAgentWatch.currentPID(), pid > 0 else { return }
        let ok = kill(pid, SIGTERM) == 0
        logger.info("menu bar restarted at quit \(LogEvent.menuBarRestart.tag("ok=\(ok)"), privacy: .public)")
    }

    /// From here on nothing hides any more: no rechecks, no stall checks, no file watch, and
    /// `apply` does nothing. Only `restoreSwitches` still writes.
    private func beginShutdown() {
        isShuttingDown = true
        switchKeeper.cancel()
        cancelStallCheck()
        shownChecks.cancel()
        listWatch.stop()
    }

    // MARK: - VPN

    private func networkChanged(_ snapshot: NetworkSnapshot) {
        guard showsVPNStatus else { return }
        setVPN(
            VPNStatus.evaluate(snapshot) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
    }

    private func setVPN(_ status: VPNStatus?) {
        guard status != vpn else { return }
        if status?.isConnected != vpn?.isConnected {
            let state = status?.isConnected == true ? "connected" : "not connected"
            logger.info("VPN \(state, privacy: .public)")
        }
        vpn = status
        onVPNChange?()
    }

    /// The VPN's row in the panel can open the VPN app's menu.
    var canOpenVPNApp: Bool { vpn?.appBundleID != nil }

    /// Opens the VPN app's menu bar icon like any hidden one, whether CapyBar hides it or
    /// not; starts the app when it isn't running.
    func openVPNApp() {
        guard let bundleID = vpn?.appBundleID else { return }
        lastClick = .now
        if let entry = panelEntries.first(where: { $0.bundleID == bundleID && $0.isRunning }) {
            open(entry)
        } else if let item = items.first(where: { $0.bundleID == bundleID }),
            AppIdentity.isRunning(bundleID, pid: item.pid)
        {
            open(item)
        } else if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            launch(bundleID)
        } else {
            reportFailure(
                .app(bundleID: bundleID, text: "Couldn’t find the menu bar icon of \(Self.appName(bundleID))."))
        }
    }

    // MARK: - Shortcut

    /// Saves and registers a new shortcut; nil removes it. A combination macOS refuses
    /// is not saved, and the previous one stays.
    func setHotkey(_ combo: KeyCombo?) {
        isRecordingHotkey = false
        guard combo != hotkey else { return }
        if let combo, !HotkeyCenter.shared.register(combo) {
            refusedHotkey = combo
            registerSavedHotkey()
            return
        }
        if combo == nil { HotkeyCenter.shared.unregister() }
        refusedHotkey = nil
        isSavedHotkeyTaken = false
        hotkey = combo
        prefs.hotkey = combo
        onHotkeyChange?()
    }

    // MARK: - Running apps

    /// Launches come in bursts (a login, System Settings starting its helpers), so
    /// changes are coalesced before acting on them. Exception: a hidden app that just
    /// launched is handled at once, so the wait for its entry starts right away.
    private func scheduleRunningAppsCheck() {
        noticeAgentRestart()
        if !hidden.isEmpty, !runningBundleIDs.subtracting(lastRunning).isDisjoint(with: hidden) {
            runningAppsChanged()
            return
        }
        guard !runningCheckScheduled else { return }
        runningCheckScheduled = true
        Task { [weak self] in
            try? await Task.sleep(for: Self.launchDebounce)
            guard let self else { return }
            runningCheckScheduled = false
            runningAppsChanged()
        }
    }

    private func runningAppsChanged() {
        let running = runningBundleIDs
        let launched = running.subtracting(lastRunning)
        let quit = lastRunning.subtracting(running)
        lastRunning = running
        if !quit.isEmpty { notes.appsQuit(quit) }
        guard !launched.isEmpty else { return }
        considerNewApps(launched)
        apply()
        // A hidden app MenuBarAgent hasn't listed yet: its entry comes once its item shows.
        if !launched.isDisjoint(with: unlisted) { switchKeeper.trigger(.appLaunched) }
    }

    /// A new MenuBarAgent lists its entries again as it starts: check the list after it.
    private func noticeAgentRestart() {
        guard agentWatch.observe(MenuBarAgentWatch.currentPID()) else { return }
        logger.info("MenuBarAgent restarted \(LogEvent.agentRestarted.tag(), privacy: .public)")
        switchKeeper.trigger(.agentRestarted)
    }

    // MARK: - Permissions

    func askForAccessibility() {
        // Done can be followed by Set Up Again before the next notification or poll.
        trustMayHaveChanged()
        // Advancing pins the manual steps before System Settings can take focus.
        switch accessSetup.advance() {
        case .none:
            return
        case .prompt:
            AccessibilityTrust.request()
            return
        case .registerAndOpenSettings:
            AccessibilityTrust.request()
        case .openSettings:
            break
        }

        guard AccessibilityTrust.openSettings() else {
            accessSetup.openingFailed()
            let pane = accessSetup.manual ? "System & App Protection Override" : "Device Control and Data Access"
            Self.announce("Couldn’t open System Settings. Go to Privacy & Security, then \(pane).")
            return
        }
        if isAddingAccess {
            Self.announce(accessSetup.showsCleanup ? "Clear the list of apps under CapyBar." : "Waiting for access")
            watchGrantWhileAdding()
        }
    }

    /// Listen even when the panel is closed. Some changes arrive just before AX updates.
    private func watchForTrust() {
        guard trustObserver == nil else { return }
        trustObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.recheckTrust()
            }
        }
    }

    /// Settings can quit before the next poll and AX can lag behind the event.
    private func recheckTrust() {
        trustMayHaveChanged()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            self?.trustMayHaveChanged()
        }
    }

    /// Apps that may come to the front while the user adds CapyBar, without ending it:
    /// System Settings and the password or Touch ID prompts it brings up.
    nonisolated private static let addingAccessApps: Set<String> = [
        "com.apple.systempreferences", "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent",
        "com.apple.accessibility.universalAccessAuthWarn",
    ]

    /// The panel stays pinned only while the user is plausibly still on the steps: going to
    /// any other app, or quitting System Settings, ends it, so it can never be left open.
    private func addingAccessChanged(_ isOn: Bool) {
        onAddingAccessChange?(isOn)
        for observer in addingObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        addingObservers = []
        guard isOn else {
            grantWatch?.cancel()
            grantWatch = nil
            return
        }
        let center = NSWorkspace.shared.notificationCenter
        let own = ownID
        addingObservers = [
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard let id = app?.bundleIdentifier, id != own, !Self.addingAccessApps.contains(id) else { return }
                Task { @MainActor [weak self] in self?.cancelAddingAccess() }
            },
            center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) {
                [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == "com.apple.systempreferences" else { return }
                // Back to the button: the steps stay, nothing waits any more.
                Task { @MainActor [weak self] in
                    guard let self, isAddingAccess else { return }
                    accessSetup.stop()
                    recheckTrust()
                }
            },
        ]
    }

    /// The user gave up adding CapyBar (Cancel, or went to another app): stop waiting and
    /// close the panel. A grant made later still takes effect.
    func cancelAddingAccess() {
        guard isAddingAccess else { return }
        accessSetup.stop()
        closePanel?()
        recheckTrust()
    }

    /// Spoken by VoiceOver, which would otherwise miss a change the user didn't cause here.
    private static func announce(_ text: String) {
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The one poll, and short: macOS may post nothing when the list in System Settings
    /// changes, and the steps are on screen meanwhile. It runs only while the panel shows
    /// them, and stops once access arrives or the panel closes.
    private func watchGrantWhileAdding() {
        grantWatch?.cancel()
        grantWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, isAddingAccess, isPanelOpen else { return }
                trustMayHaveChanged()
            }
        }
    }

    private func trustMayHaveChanged() {
        let grant = AccessibilityTrust.grant
        guard grant != accessSetup.grant else { return }
        let wasTrusted = isTrusted
        accessSetup.update(grant)
        guard isTrusted != wasTrusted else {
            if accessSetup.phase == .clearing && grant == .someApps {
                Self.announce("Clear the list of apps under CapyBar.")
            }
            return
        }
        if isTrusted { Self.announce("CapyBar can hide icons now") }
        // Hiding follows access both ways: icons come back the moment it goes.
        apply()
        if isTrusted { onTrustGranted?() }
    }

    // MARK: - Open at Login

    func setOpensAtLogin(_ isOn: Bool) {
        if let error = LoginItem.set(isOn) {
            notes.post(.general("Couldn’t change Open at Login: \(error)"))
        }
        refreshLoginItem()
    }

    /// The user can change it in System Settings too, so it is re-read when the panel opens.
    func refreshLoginItem() {
        let status = LoginItem.status
        let isOn = status == .enabled || status == .requiresApproval
        if opensAtLogin != isOn { opensAtLogin = isOn }
        if loginItemNeedsApproval != (status == .requiresApproval) {
            loginItemNeedsApproval = status == .requiresApproval
        }
    }

    /// Every switch CapyBar turned off goes back on first: removing the settings drops
    /// CapyBar's record of them, and resetting permissions may drop the list's grant.
    /// Returns why it failed; on success CapyBar quits.
    func uninstall() async -> String? {
        // The other copy shares the settings, the record of switches and the permissions
        // that Uninstall removes.
        guard !otherCopyRunning else {
            return "Another copy of CapyBar is running. Quit it first, then uninstall."
        }
        beginShutdown()
        guard restoreSwitches() else {
            isShuttingDown = false
            apply()
            return "Couldn’t turn your icons back on. Choose the menu bar list again, or switch them on "
                + "in System Settings › Menu Bar, then uninstall."
        }
        let notBack = await iconsNotBack()
        guard notBack.isEmpty else {
            // Uninstall would drop the record of them: everything stays shown until the
            // user restarts the menu bar from the panel and uninstalls again.
            isShuttingDown = false
            isPaused = true
            menuBarProblem = .notShown(notBack)
            return "Your icons didn’t come back: the menu bar stopped updating. Restart it from the panel, "
                + "then uninstall."
        }
        if let failure = await Uninstaller.uninstall(bundleID: ownID, bundleURL: Bundle.main.bundleURL) {
            isShuttingDown = false
            refreshLoginItem()
            apply()
            return failure.message
        }
        NSApp.terminate(nil)
        return nil
    }

    // MARK: - Hiding

    /// Running apps that can own a status item. Background-only (`.prohibited`) apps
    /// cannot, and they come and go constantly, so they are left out entirely.
    var runningBundleIDs: Set<String> {
        Set(Self.statusCapableApps().compactMap(\.bundleIdentifier))
    }

    static func statusCapableApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
    }

    /// Other CapyBar processes running now (a second copy, a build being tried out).
    private var otherCopies: [NSRunningApplication] {
        let own = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: ownID).filter {
            $0.processIdentifier != own && !$0.isTerminated
        }
    }

    /// While another copy runs, this one neither hides nor restores during work: the two
    /// would fight over the list and the record.
    private var otherCopyRunning: Bool { !otherCopies.isEmpty }

    /// Whether another running copy is the one that can hide (in /Applications, where
    /// LaunchServices finds CapyBar): it keeps the record and restores it itself.
    private var otherOwnerRunning: Bool {
        guard
            let resolved = NSWorkspace.shared.urlForApplication(withBundleIdentifier: ownID)
                .map(AppIdentity.canonicalPath)
        else { return false }
        return otherCopies.contains { copy in
            guard let url = copy.bundleURL else { return false }
            let path = AppIdentity.canonicalPath(url)
            return path == resolved && InstallLocation.problem(bundlePath: path, resolvedPath: resolved) == nil
        }
    }

    /// Only with full access: without it a hidden icon couldn't be opened from the panel,
    /// so after a revoke, or a grant for some apps only, every icon shows again.
    private var wantsHiding: Bool { canHide && isTrusted && !isPaused && !isShuttingDown }

    /// Whether a recheck could change anything: something is to be hidden, or CapyBar has
    /// switches to put back (also in a copy that can't hide).
    private var wantsReconcile: Bool {
        guard !isShuttingDown else { return false }
        return (wantsHiding && !hidden.isEmpty) || !switches.ledger.isEmpty || !lentKeys.isEmpty
    }

    /// An update from a version that hid icons another way: the list isn't open yet and
    /// the user has hidden apps, so the panel opens at launch to ask for it.
    var needsListSetup: Bool { canHide && listStatus == .needsAccess && !hidden.isEmpty }

    /// CapyBar has switches off it couldn't turn back on (the list's format changed).
    var hasSwitchesLeftOff: Bool { switches.hasSwitchesOff }

    /// Hidden, running apps still waiting for MenuBarAgent to list them.
    private var unlistedRunning: Set<String> { unlisted.intersection(runningBundleIDs) }

    /// Brings the list in line with what CapyBar wants now, with at most one
    /// write (see `MenuBarSwitches.apply`). Level-triggered: it works from the current
    /// state (hidden, revealed, paused, trust), so calling it again is always safe.
    func apply() {
        guard !isShuttingDown else { return }
        guard !otherCopyRunning else {
            // Read only, so the panel shows the real reason, not a setup step.
            listStatus = switches.refreshStatus()
            if canHide { hidingProblem = "Another copy of CapyBar is running, so this one doesn’t hide icons." }
            return
        }
        // A copy that can't hide still switches back on what CapyBar switched off.
        let wanted =
            wantsHiding ? Allowlist.switchedOff(hidden: hidden, revealed: revealed, ownBundleID: ownID) : []
        // A revealed app is switched on even when the user, not CapyBar, had turned it off;
        // such a switch is lent and goes back off when the reveal ends, never recorded.
        let outcome = switches.apply(
            hide: wanted, intent: hidden, forceOn: pendingShow, lend: revealSession.map { [$0.target] } ?? [],
            relock: lentKeys, userCanSwitch: userCanSwitch)
        pendingShow = []
        lentKeys = outcome.stillLent.union(outcome.lent)
        listStatus = switches.status
        if listStatus != .needsAccess { listChoiceFailed = false }
        if !outcome.letGo.isEmpty { letGo(outcome.letGo) }
        coverSharedSwitches(outcome)
        let newlyUnlisted = outcome.unlisted.subtracting(unlisted)
        unlisted = outcome.unlisted
        hidingProblem = describe(outcome)
        if case .unlisted(let ids) = menuBarProblem {
            let still = ids.intersection(unlistedRunning)
            menuBarProblem = still.isEmpty ? nil : .unlisted(still)
        }
        if listStatus != .ready {
            menuBarProblem = nil
        } else if !wantsHiding, !isNotShown {
            menuBarProblem = nil
        }
        if !outcome.switchedOff.isEmpty { scheduleStallCheck(outcome.switchedOff) }
        if !outcome.released.isEmpty { shownChecks.schedule(outcome.released) }
        updateListWatch()
        // A hidden app that runs but isn't listed (at launch, or just hidden) gets the same
        // rechecks as one that just started, so a long wait is reported too.
        if wantsHiding, !newlyUnlisted.isEmpty, !newlyUnlisted.isDisjoint(with: runningBundleIDs) {
            switchKeeper.trigger(.appLaunched)
        }
    }

    /// Everything a hidden app's switch turns off belongs in the cubby: an app hidden before
    /// MenuBarAgent listed it, or a helper hidden by an older version, may turn out to share
    /// its switch with other apps, whose icons would otherwise vanish out of reach.
    private func coverSharedSwitches(_ outcome: MenuBarSwitches.Outcome) {
        let extra = outcome.covered.subtracting(hidden).subtracting(outcome.letGo).filter {
            $0 != ownID && !Allowlist.isAppleProcess($0) && Preferences.isValidBundleID($0)
        }
        guard !extra.isEmpty else { return }
        hidden.formUnion(extra)
        prefs.hidden = hidden
        logger.info("hidden with a shared switch: \(extra.sorted(), privacy: .public)")
        rebuildEntries()
    }

    /// Switches back on everything CapyBar turned off: Quit, Uninstall. Apps the user
    /// switched back on in System Settings meanwhile leave the cubby, or the next launch
    /// would hide them again. True when nothing CapyBar turned off is left off.
    /// Runs in any copy, also one that can't hide: restoring never fights another copy,
    /// except the one that can hide, which keeps the record and restores it itself.
    @discardableResult
    private func restoreSwitches() -> Bool {
        guard !otherOwnerRunning else { return true }
        let (complete, letGo) = switches.restoreAll(intent: hidden, relock: lentKeys, userCanSwitch: userCanSwitch)
        lentKeys = []
        if !letGo.isEmpty { self.letGo(letGo) }
        listStatus = switches.status
        return complete
    }

    /// The user switched these apps back on in System Settings: that is their choice, so
    /// CapyBar shows them too.
    private func letGo(_ bundleIDs: Set<String>) {
        let shown = hidden.intersection(bundleIDs)
        guard !shown.isEmpty else { return }
        hidden.subtract(shown)
        prefs.hidden = hidden
        let names = ListFormatter.localizedString(byJoining: shown.map(Self.appName).sorted())
        let pronoun = shown.count == 1 ? "it" : "them"
        notes.post(.general("\(names) turned on in System Settings, so CapyBar shows \(pronoun) again."))
        rebuildEntries()
    }

    /// One switch turns off every app its entry lists, so hiding or showing one app takes
    /// those with it. Never CapyBar itself or Apple's own processes.
    private func group(_ bundleID: String) -> Set<String> {
        let sharing = switches.sharing(bundleID).filter {
            $0 != ownID && !Allowlist.isAppleProcess($0) && Preferences.isValidBundleID($0)
        }
        return sharing.union([bundleID])
    }

    /// The list file is watched while CapyBar can read it. A moment without the file (an
    /// atomic replace) leaves the watch, and its reopen attempts, as they are.
    private func updateListWatch() {
        guard canHide, !isShuttingDown else { return listWatch.stop() }
        switch listStatus {
        case .ready: listWatch.ensureAttached()
        case .noList: break
        case .needsAccess, .unsupported: listWatch.stop()
        }
    }

    /// A recheck by `switchKeeper`. After MenuBarAgent restarts, the last recheck also looks
    /// at every app CapyBar switched off; after a hidden app launched, at whether it is still
    /// waiting for its entry.
    private func reconcile(_ trigger: SwitchKeeper.Trigger, isLast: Bool) {
        apply()
        // Entries switched back on before this launch or this MenuBarAgent: did they come back?
        if isLast, trigger == .launch || trigger == .agentRestarted, listStatus == .ready {
            let released = switches.releasedKeys
            if !released.isEmpty { shownChecks.schedule(released) }
        }
        guard isLast, wantsHiding, listStatus == .ready else { return }
        switch trigger {
        case .agentRestarted:
            scheduleStallCheck(switches.switchedOffKeys)
        case .appLaunched where !unlistedRunning.isEmpty:
            checksUnlisted = true
            scheduleStallCheck([])
        default:
            break
        }
    }

    private func describe(_ outcome: MenuBarSwitches.Outcome) -> String? {
        if !outcome.overflow.isEmpty { return "CapyBar can’t switch off any more apps, so some icons still show." }
        if !outcome.unswitchable.isEmpty, listStatus == .ready {
            let names = ListFormatter.localizedString(byJoining: outcome.unswitchable.map(Self.appName).sorted())
            let still = outcome.unswitchable.count == 1 ? "its icon still shows" : "their icons still show"
            return "macOS doesn’t let CapyBar switch off \(names), so \(still)."
        }
        // Not ready: the setup step says why.
        guard outcome.failed, listStatus == .ready else { return nil }
        return "Couldn’t change macOS’s menu bar list. Some icons may still show."
    }

    func setHidden(_ isHidden: Bool, for bundleID: String) {
        guard bundleID != ownID, Preferences.isValidBundleID(bundleID) else { return }
        let apps = group(bundleID)
        if isHidden {
            hidden.formUnion(apps)
            pendingShow.subtract(apps)
        } else {
            hidden.subtract(apps)
            pendingShow.insert(bundleID)
        }
        prefs.hidden = hidden
        // Hiding it again gives an app marked iconless another chance in the cubby.
        if !iconless.isDisjoint(with: apps) {
            iconless.subtract(apps)
            prefs.iconless = iconless
        }
        notes.appToggled(bundleID)
        rebuildEntries()
        apply()
    }

    /// Records never-seen apps as known and, if the setting is on, schedules two one-shot
    /// checks: only an app that actually owns a status item goes into the cubby. A
    /// browser or editor without a menu bar icon is never hidden.
    private func considerNewApps(_ bundleIDs: Set<String>) {
        let fresh = bundleIDs.subtracting(known)
        guard !fresh.isEmpty else { return }
        let candidates = fresh.filter {
            Allowlist.shouldAutoHide(bundleID: $0, known: known, hideNewApps: hideNewApps, ownBundleID: ownID)
        }
        known.formUnion(fresh)
        prefs.known = known
        guard isTrusted || MenuBarScanner.isTrusted, !candidates.isEmpty else { return }
        let expiry = ContinuousClock.now + Self.candidateLifetime
        for id in candidates { autoHideCandidates[id] = expiry }
        for delay in Self.newAppChecks {
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                self?.checkAutoHideCandidates()
            }
        }
    }

    private func checkAutoHideCandidates() {
        let now = ContinuousClock.now
        autoHideCandidates = autoHideCandidates.filter { $0.value > now && !hidden.contains($0.key) }
        let candidates = Set(autoHideCandidates.keys)
        guard hideNewApps, !candidates.isEmpty else {
            autoHideCandidates.removeAll()
            return
        }
        let apps = Self.statusCapableApps().compactMap { app -> (pid: pid_t, bundleID: String)? in
            guard let id = app.bundleIdentifier, candidates.contains(id) else { return nil }
            return (app.processIdentifier, id)
        }
        scanQueue.async { [weak self] in
            let scan = MenuBarScanner.scan(apps)
            let owners = Set((scan?.items ?? []).map(\.bundleID)).union(scan?.folded ?? [])
            Task { @MainActor in self?.autoHide(owners) }
        }
    }

    private func autoHide(_ owners: Set<String>) {
        let toHide = owners.intersection(autoHideCandidates.keys).subtracting(hidden)
        for id in owners { autoHideCandidates[id] = nil }
        guard hideNewApps, !toHide.isEmpty else { return }
        hidden.formUnion(toHide.flatMap(group))
        prefs.hidden = hidden
        notes.postNewlyHidden(Dictionary(uniqueKeysWithValues: toHide.map { ($0, Self.appName($0)) }))
        rebuildEntries()
        apply()
    }

    /// Reorders the settings list; the cubby follows the same order.
    func moveApps(from source: IndexSet, to destination: Int) {
        var listed = appEntries.map(\.bundleID)
        listed.move(fromOffsets: source, toOffset: destination)
        let listedSet = Set(listed)
        appOrder = listed + appOrder.filter { !listedSet.contains($0) }
        prefs.appOrder = appOrder
        rebuildEntries()
    }

    // MARK: - The menu bar list

    /// The setup step's button: the user picks the list file in an Open panel, which lets
    /// CapyBar open that one file. The panel steps aside meanwhile and comes back after.
    func chooseListFile() {
        guard canHide, !isChoosingListFile else { return }
        isChoosingListFile = true
        closePanel?()
        ListFilePicker.choose { [weak self] url in
            guard let self else { return }
            isChoosingListFile = false
            if let url {
                if let bookmark = ListFileAccess.bookmark(for: url) { prefs.listBookmark = bookmark }
                apply()
                listChoiceFailed = listStatus == .needsAccess
            }
            reopenPanel?()
        }
    }

    /// About 1.5 s after a switch-off: did the items leave the menu bar? Asks MenuBarAgent
    /// which processes still have a place in it, off the main thread.
    private func runStallCheck(_ keys: Set<String>, generation: Int) {
        let reportsUnlisted = checksUnlisted
        checksUnlisted = false
        guard isTrusted, wantsHiding, listStatus == .ready else { return }
        // Only what is still switched off: an app shown again meanwhile isn't a stall.
        let keys = keys.intersection(switches.switchedOffKeys)
        let expectedIDs = switches.itemBundleIDs(ofKeys: keys).subtracting(revealed)
        let unlistedIDs = reportsUnlisted ? unlistedRunning : []
        var expectedGone: [pid_t: String] = [:]
        var unlistedPIDs: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let id = app.bundleIdentifier else { continue }
            if expectedIDs.contains(id) {
                expectedGone[app.processIdentifier] = id
            } else if unlistedIDs.contains(id) {
                unlistedPIDs[app.processIdentifier] = id
            }
        }
        let proven = releasedBeforeStallCheck
        releasedBeforeStallCheck = []
        guard !expectedGone.isEmpty || !unlistedPIDs.isEmpty else {
            return stallChecked(.fine, generation: generation, reportsUnlisted: reportsUnlisted, proven: [])
        }
        // Only a switch-off seen applied proves the switch-ons written before it.
        let proves = expectedGone.isEmpty ? [] : proven
        scanQueue.async { [weak self, expectedGone, unlistedPIDs] in
            let verdict = MenuBarStall.evaluate(
                expectedGone: expectedGone, unlistedRunning: unlistedPIDs, slots: MenuBarScanner.agentSlotPIDs())
            Task { @MainActor [weak self] in
                self?.stallChecked(verdict, generation: generation, reportsUnlisted: reportsUnlisted, proven: proves)
            }
        }
    }

    private func stallChecked(
        _ verdict: MenuBarStall.Verdict, generation: Int, reportsUnlisted: Bool, proven: Set<String>
    ) {
        // A newer switch-off scheduled another check, or hiding stopped meanwhile.
        guard stallChecks.isCurrent(generation), wantsHiding, listStatus == .ready else { return }
        switch verdict {
        case .fine:
            // MenuBarAgent applied the switch-off, so also every switch-on written before it.
            if !proven.isEmpty { switches.confirmShown(proven) }
            if menuBarProblem == .stalled { menuBarProblem = nil }
            if reportsUnlisted, case .unlisted = menuBarProblem { menuBarProblem = nil }
        case .stalled:
            menuBarStalled()
        case .unlisted(let ids):
            guard menuBarProblem != .stalled else { return }
            menuBarProblem = .unlisted(ids)
            logger.info("still not listed: \(ids.sorted(), privacy: .public)")
        case .unknown:
            break
        }
    }

    private var isNotShown: Bool {
        if case .notShown = menuBarProblem { return true }
        return false
    }

    /// Checks `keys` about 1.5 s after a switch-off; see `runStallCheck`.
    private func scheduleStallCheck(_ keys: Set<String>) {
        releasedBeforeStallCheck.formUnion(switches.releasedKeys)
        stallChecks.schedule(keys)
    }

    private func cancelStallCheck() {
        stallChecks.cancel()
        releasedBeforeStallCheck = []
    }

    /// Per entry key, the running processes of the apps its switch turns on: what should
    /// get a place in the menu bar once MenuBarAgent applies it.
    private func runningProcesses(ofKeys keys: Set<String>) -> [String: Set<pid_t>] {
        let running = NSWorkspace.shared.runningApplications.filter { !$0.isTerminated }
        var byID: [String: Set<pid_t>] = [:]
        for app in running {
            guard let id = app.bundleIdentifier else { continue }
            byID[id, default: []].insert(app.processIdentifier)
        }
        var result: [String: Set<pid_t>] = [:]
        for key in keys {
            let ids = switches.itemBundleIDs(ofKeys: [key])
            result[key] = ids.reduce(into: Set<pid_t>()) { $0.formUnion(byID[$1] ?? []) }
        }
        return result
    }

    /// Off the main thread: keeps only processes that publish a status item, then asks
    /// MenuBarAgent which have a place in the bar.
    nonisolated private static func checkShown(_ running: [String: Set<pid_t>]) -> MenuBarStall.ShownVerdict {
        let expected = running.mapValues { $0.filter(MenuBarScanner.publishesItems(pid:)) }
        guard expected.values.contains(where: { !$0.isEmpty }) else { return .unknown }
        return MenuBarStall.evaluateShown(expected: expected, slots: MenuBarScanner.agentSlotPIDs())
    }

    /// About 1.5 s after switching entries back on: did their items come back? MenuBarAgent
    /// can stop applying the list while the file says "on" (and later write its stale
    /// "off" back), so until their items are seen drawn CapyBar keeps watching them.
    private func runShownCheck(_ keys: Set<String>, generation: Int) {
        guard isTrusted, listStatus == .ready, !isShuttingDown else { return }
        let keys = keys.intersection(switches.releasedKeys)
        guard !keys.isEmpty else { return }
        let running = runningProcesses(ofKeys: keys)
        scanQueue.async { [weak self, running] in
            let verdict = Self.checkShown(running)
            Task { @MainActor [weak self] in
                self?.shownChecked(verdict, keys: keys, running: running, generation: generation)
            }
        }
    }

    private func shownChecked(
        _ verdict: MenuBarStall.ShownVerdict, keys: Set<String>, running: [String: Set<pid_t>], generation: Int
    ) {
        guard shownChecks.isCurrent(generation), listStatus == .ready, !isShuttingDown,
            case .checked(let shown, let missing) = verdict
        else { return }
        guard missing.isEmpty else {
            // Proven only what was seen: the rest stays watched.
            switches.confirmShown(shown)
            let ids = switches.itemBundleIDs(ofKeys: missing).intersection(runningBundleIDs)
            menuBarProblem = .notShown(ids.isEmpty ? missing : ids)
            logger.error(
                "switched-on icons didn’t come back \(LogEvent.menuBarNotShown.tag("n=\(missing.count)"), privacy: .public)"
            )
            return
        }
        // MenuBarAgent applied this write: also the keys of it with nothing to look at.
        switches.confirmShown(keys)
        if isNotShown { menuBarProblem = nil }
    }

    private func menuBarStalled() {
        guard menuBarProblem != .stalled else { return }
        menuBarProblem = .stalled
        logger.error("switched-off icons stayed in the menu bar \(LogEvent.menuBarStalled.tag(), privacy: .public)")
    }

    /// The panel row's button, and only that: restarting MenuBarAgent makes the whole menu
    /// bar blink, so CapyBar never does it by itself. launchd starts it again; the new one
    /// is noticed like any MenuBarAgent restart, which checks the list and the stall again.
    func restartMenuBar() {
        guard menuBarProblem != nil, !isRestartingMenuBar, let pid = MenuBarAgentWatch.currentPID(), pid > 0
        else { return }
        isRestartingMenuBar = true
        // Asked again right before: never signal a pid that was reused meanwhile.
        guard MenuBarAgentWatch.currentPID() == pid, kill(pid, SIGTERM) == 0 else {
            isRestartingMenuBar = false
            logger.error("couldn’t restart the menu bar \(LogEvent.menuBarRestart.tag("ok=false"), privacy: .public)")
            return
        }
        let checks: [Duration] = [.seconds(1), .seconds(3)]
        for (index, delay) in checks.enumerated() {
            Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, isRestartingMenuBar else { return }
                let current = MenuBarAgentWatch.currentPID()
                if let current, current != pid {
                    isRestartingMenuBar = false
                    logger.info("menu bar restarted \(LogEvent.menuBarRestart.tag("ok=true"), privacy: .public)")
                    noticeAgentRestart()
                } else if index == checks.count - 1 {
                    isRestartingMenuBar = false
                    logger.error(
                        "the menu bar didn’t come back yet \(LogEvent.menuBarRestart.tag("ok=false"), privacy: .public)"
                    )
                }
            }
        }
    }

    // MARK: - Scanning

    /// Reads every app's status items through Accessibility, off the main thread.
    func refreshItems() {
        refreshLoginItem()
        // Also the way a grant is noticed if macOS posts nothing for it.
        trustMayHaveChanged()
        // The user may have flipped a switch, or picked the list, since: one read, and a
        // write only if something differs.
        apply()
        guard isTrusted, !isScanning else { return }
        isScanning = true
        let own = ownID
        let apps = Self.statusCapableApps().compactMap { app -> (pid: pid_t, bundleID: String)? in
            guard let id = app.bundleIdentifier, id != own, !Allowlist.isAppleProcess(id) else { return nil }
            return (app.processIdentifier, id)
        }
        scanQueue.async { [weak self] in
            let scan = MenuBarScanner.scan(apps)
            let found = scan?.items ?? []
            let folded = scan?.folded
            Task { @MainActor [weak self] in
                guard let self else { return }
                items = found
                let swept = Set(found.map(\.bundleID))
                // MenuBarAgent busy (laying out the bar): keep the last answer rather than
                // dropping folded apps from the list until the next scan.
                unscannedOwners = (folded ?? unscannedOwners).subtracting(swept)
                isScanning = false
                let owners = swept.union(unscannedOwners)
                if !iconless.isDisjoint(with: owners) {
                    iconless.subtract(owners)
                    prefs.iconless = iconless
                }
                rebuildEntries()
            }
        }
    }

    private func rebuildEntries() {
        var info: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications { info[app.processIdentifier] = app }

        // Apps with status items (also those folded behind macOS's overflow arrow), plus
        // hidden running apps whose items we cannot see right now, plus hidden apps that
        // are not running: anything in the cubby can always be seen and taken out again.
        var entries: [String: AppEntry] = [:]
        let folded = info.values.compactMap { app in
            app.bundleIdentifier.flatMap { unscannedOwners.contains($0) ? ($0, app.processIdentifier) : nil }
        }
        let owners = items.map { ($0.bundleID, $0.pid) } + folded
        let hiddenRunning = info.values.compactMap { app in
            app.bundleIdentifier.flatMap { hidden.contains($0) ? ($0, app.processIdentifier) : nil }
        }
        for (bundleID, pid) in owners + hiddenRunning where entries[bundleID] == nil && bundleID != ownID {
            let app = info[pid]
            entries[bundleID] = AppEntry(
                bundleID: bundleID,
                name: app?.localizedName ?? bundleID,
                icon: app?.icon
            )
        }
        for bundleID in hidden where entries[bundleID] == nil && bundleID != ownID {
            entries[bundleID] = Self.notRunningEntry(bundleID)
        }
        let rows = rowsOfSharedSwitches(Set(entries.keys).union(appOrder))
        let ranks = Allowlist.appRanks(order: appOrder, rows: rows)
        let unranked = appOrder.count
        let rank = { (bundleID: String) in ranks[bundleID] ?? unranked }
        foldSharedSwitches(&entries, rows: rows, running: info.values)
        appEntries = entries.values.sorted { lhs, rhs in
            let left = rank(lhs.bundleID)
            let right = rank(rhs.bundleID)
            if left != right { return left < right }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        // The offset keeps the sort stable, so several icons of one app stay in their
        // menu bar order; apps that are not running follow their settings order.
        var ranked: [(key: (Int, Int), entry: PanelEntry)] = items.enumerated()
            .filter { hidden.contains($0.element.bundleID) }
            .map { offset, item in
                let app = info[item.pid]
                let name = app?.localizedName ?? item.bundleID
                let title = item.label.map { $0 == name ? name : "\(name) — \($0)" } ?? name
                let entry = PanelEntry(bundleID: item.bundleID, item: item, title: title, icon: app?.icon)
                return ((rank(item.bundleID), offset), entry)
            }
        var listed = Set(items.map(\.bundleID))
        let scanned = listed
        let candidates = Self.statusCapableApps()
        let unscanned =
            candidates
            .filter { app in
                app.bundleIdentifier.map {
                    Allowlist.needsUnscannedEntry(
                        bundleID: $0, scanned: scanned, hidden: hidden, iconless: iconless, ownBundleID: ownID,
                        rows: rows)
                } ?? false
            }
            .sorted { $0.processIdentifier < $1.processIdentifier }
        for (offset, app) in unscanned.enumerated() {
            guard let bundleID = app.bundleIdentifier, listed.insert(bundleID).inserted else { continue }
            let entry = PanelEntry(
                bundleID: bundleID, item: nil, pid: app.processIdentifier,
                title: app.localizedName ?? bundleID, icon: app.icon)
            ranked.append(((rank(bundleID), items.count + offset), entry))
        }
        if showsNotRunningApps {
            for (offset, app) in appEntries.enumerated() where !app.isRunning {
                let entry = PanelEntry(
                    bundleID: app.bundleID, item: nil, title: "\(app.name) — not running", icon: app.icon)
                ranked.append(((rank(app.bundleID), items.count + offset), entry))
            }
        }
        panelEntries = ranked.sorted { $0.key < $1.key }.map(\.entry)
        navigator.update(titles: panelEntries.map(\.title))
    }

    /// Apps that share one switch get one row, named after the app whose entry it is: its
    /// switch hides and shows them all anyway (`group`). Running if any of them runs.
    private func foldSharedSwitches(
        _ entries: inout [String: AppEntry], rows: [String: String],
        running: Dictionary<pid_t, NSRunningApplication>.Values
    ) {
        for (bundleID, row) in rows where row != bundleID && row != ownID {
            guard let entry = entries.removeValue(forKey: bundleID) else { continue }
            if let existing = entries[row] {
                entries[row]?.isRunning = existing.isRunning || entry.isRunning
            } else if let app = running.first(where: { $0.bundleIdentifier == row }) {
                entries[row] = AppEntry(bundleID: row, name: app.localizedName ?? row, icon: app.icon)
            } else {
                var outer = Self.notRunningEntry(row)
                outer.isRunning = entry.isRunning
                entries[row] = outer
            }
        }
    }

    /// The row each app goes under (`MenuBarSwitches.rows`); each its own while the list
    /// can't be read.
    private func rowsOfSharedSwitches(_ bundleIDs: Set<String>) -> [String: String] {
        guard canHide, listStatus == .ready else { return [:] }
        return switches.rows(of: bundleIDs)
    }

    /// Starts a hidden app that is not running; its icon then waits in the cubby.
    func launch(_ bundleID: String) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            // Not brought back at once: the panel has only just closed and CapyBar may still
            // be active, which could close a panel shown now before it is seen.
            notes.post(.app(bundleID: bundleID, text: "Couldn’t find \(bundleID)."))
            return
        }
        notes.clearReport()
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) {
            [self] _, error in
            guard let error else { return }
            let text = error.localizedDescription
            Task { @MainActor [weak self] in
                self?.reportFailure(.app(bundleID: bundleID, text: "Couldn’t open the app: \(text)"))
            }
        }
    }

    // MARK: - Opening a hidden item

    /// What a click on a panel entry does. `secondary` (a right click) asks for the
    /// item's right-click menu; an app not running just launches either way. The panel
    /// closes first, unless the item's menu copy opens over it.
    func open(_ entry: PanelEntry, secondary: Bool = false) {
        lastClick = .now
        if let item = entry.item {
            open(item, secondary: secondary)
            return
        }
        closePanel?()
        if let pid = entry.pid {
            openUnscanned(bundleID: entry.bundleID, pid: pid, secondary: secondary)
        } else {
            launch(entry.bundleID)
        }
    }

    /// A hidden app whose icon was never laid out: reveal it, wait until its status
    /// items show up in Accessibility, then open the first one like any other item.
    private func openUnscanned(bundleID: String, pid: pid_t, secondary: Bool) {
        guard canReveal() else { return }
        // The entry may be older than the last quit; never read another process's items
        // under this app's name.
        guard AppIdentity.isRunning(bundleID, pid: pid) else {
            rebuildEntries()
            return
        }
        beginReveal(bundleID)
        apply()
        waitForUnscanned(bundleID: bundleID, pid: pid, secondary: secondary)
    }

    /// Waits until the revealed app's status items show up, then opens the first one.
    private func waitForUnscanned(bundleID: String, pid: pid_t, secondary: Bool) {
        let timeout = Self.revealTimeout
        revealQueue.async { [weak self] in
            let found = MenuBarScanner.waitForItems(pid: pid, bundleID: bundleID, timeout: timeout)
            // Read while still revealed: a hidden app has no place in the bar.
            let hasSlot = found.isEmpty && MenuBarScanner.hasSlot(pid: pid)
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let first = found.first, AppIdentity.isRunning(bundleID, pid: pid) else {
                    missedIcon(bundleID: bundleID, pid: pid, hasSlot: hasSlot)
                    return
                }
                // Now that the icons exist, the cubby lists them one by one.
                items.removeAll { $0.pid == pid }
                items.append(contentsOf: found)
                rebuildEntries()
                press(first, secondary: secondary)
            }
        }
    }

    /// A revealed app showed no status item. A Dock app (a browser, an editor) often has
    /// none at all, so it leaves the cubby. A menu-bar-only app exists for its icon, so it
    /// stays: this was more likely a slow app. A folded icon stays too.
    private func missedIcon(bundleID: String, pid: pid_t, hasSlot: Bool) {
        guard let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundleID else {
            endReveal()
            rebuildEntries()
            return
        }
        let missing = Allowlist.missingIcon(isDockApp: app.activationPolicy == .regular, hasSlot: hasSlot)
        endReveal()
        let name = Self.appName(bundleID)
        let text: String
        switch missing {
        case .folded:
            text = "Couldn’t open the menu of \(name): not enough room in the menu bar."
        case .none:
            iconless.insert(bundleID)
            prefs.iconless = iconless
            text = "\(name) has no menu bar icon."
        case .notFound:
            text = "Couldn’t find the menu bar icon of \(name)."
        }
        reportFailure(.app(bundleID: bundleID, text: text))
        rebuildEntries()
    }

    /// Switches the app off again. One reveal runs at a time, so this ends it.
    private func endReveal() {
        revealSession = nil
        apply()
        isBusy = false
    }

    /// Keep the panel open while trying a copy. The real menu needs the panel closed.
    private func open(_ item: MenuBarItem, secondary: Bool = false) {
        guard !secondary, MenuCopy.isOffered(isPaused: isPaused, isHidden: hidden.contains(item.bundleID)) else {
            closePanel?()
            return reveal(item, secondary: secondary)
        }
        guard canReveal() else { return }
        // Keep the panel's height and highlights stable under the menu.
        let session = MenuCopySession(itemID: item.id, fromPanel: isPanelOpen)
        menuCopySession = session
        Task { [weak self] in
            try? await Task.sleep(for: Self.slowMenuRead)
            guard let self, menuCopySession?.request == session.request, menuCopySession?.phase == .reading else {
                return
            }
            menuCopySession?.phase = .slow
        }
        revealQueue.async { [weak self] in
            let read = MenuCopy.read(item)
            Task { @MainActor [weak self] in
                guard let self, menuCopySession?.request == session.request else { return }
                switch read {
                case .success(let copy):
                    logger.info(
                        "menu of \(item.bundleID, privacy: .public): copy, \(copy.entries.count) entries, truncated \(copy.truncated)"
                    )
                    menuCopySession?.phase = .open
                    showMenuCopy?(copy.entries, session.request) { [weak self] handle in
                        self?.press(handle, of: copy, item: item)
                    }
                case .failure(let miss):
                    logger.info(
                        "menu of \(item.bundleID, privacy: .public): no copy, \(miss.rawValue, privacy: .public)")
                    menuCopySession = nil
                    closePanel?()
                    openWithoutCopy(item)
                }
            }
        }
    }

    private func press(_ handle: Int, of copy: MenuCopy, item: MenuBarItem) {
        // The copy can stay open for minutes: the app may be gone, or its pid reused.
        guard AppIdentity.isRunning(item.bundleID, pid: item.pid) else { return rebuildEntries() }
        revealQueue.async { [weak self] in
            let error = copy.press(handle)
            guard error != .success else { return }
            Task { @MainActor [weak self] in
                // A timeout counts as done: the app may be showing a dialog, and a second
                // press could do the entry twice.
                let done = error == .cannotComplete
                logger.info(
                    "menu of \(item.bundleID, privacy: .public): press \(error.rawValue), \(done ? "counted as done" : "reveal", privacy: .public)"
                )
                if !done { self?.openWithoutCopy(item) }
            }
        }
    }

    /// Without a copy of its menu: the item is pressed where it is, which opens most
    /// menus and popovers without drawing the icon. One that showed nothing is revealed.
    private func openWithoutCopy(_ item: MenuBarItem) {
        guard !opensInBar.contains(item.bundleID) else { return reveal(item, secondary: false) }
        guard canReveal() else { return }
        isBusy = true
        notes.clearReport()
        presser.pressInPlace(item) { [weak self] outcome in
            guard let self else { return }
            isBusy = false
            logger.info(
                "menu of \(item.bundleID, privacy: .public): in place, \(String(describing: outcome), privacy: .public)"
            )
            switch outcome {
            case .opened:
                break
            case .nothingShown:
                // A popover never drawn since its app started, or a window-style item that
                // ignores the press: it needs its icon in the bar.
                opensInBar.insert(item.bundleID)
                reveal(item, secondary: false)
            case .gone:
                rebuildEntries()
            case .noResponse:
                reportFailure(.app(bundleID: item.bundleID, text: "\(Self.appName(item.bundleID)) isn’t responding."))
            }
        }
    }

    /// Switches the item's app on for a moment, opens its menu, switches it off again once
    /// closed. MenuBarAgent draws it within about a second, which the press waits for.
    private func reveal(_ item: MenuBarItem, secondary: Bool) {
        guard canReveal() else { return }
        beginReveal(item.bundleID)
        apply()
        press(item, secondary: secondary)
    }

    func menuCopyClosed(_ request: UUID) {
        guard menuCopySession?.request == request else { return }
        menuCopySession = nil
    }

    /// Not while another reveal runs, and only with Accessibility.
    private func canReveal() -> Bool {
        guard acceptsOpen else { return false }
        guard isTrusted else {
            notes.post(.general("CapyBar needs Accessibility permission."))
            return false
        }
        return true
    }

    /// Every app that shares the item's switch is revealed with it, so the switch goes on.
    private func beginReveal(_ bundleID: String) {
        isBusy = true
        notes.clearReport()
        revealSession = (bundleID, group(bundleID))
    }

    private func press(_ item: MenuBarItem, secondary: Bool) {
        presser.press(item, preferred: prefs.preferredMethod(for: item.bundleID), secondary: secondary) {
            [weak self] outcome in
            self?.finishOpen(item, outcome, secondary: secondary)
        }
    }

    private func finishOpen(_ item: MenuBarItem, _ outcome: PressOutcome, secondary: Bool) {
        guard outcome == .notDrawn, AppIdentity.isRunning(item.bundleID, pid: item.pid) else {
            endReveal()
            switch outcome {
            case .finished(let method):
                // A right click says nothing about how a left click opens this app.
                if !secondary { prefs.setPreferredMethod(method, for: item.bundleID) }
            case .notDrawn:
                rebuildEntries()
            case .noResponse:
                reportFailure(.app(bundleID: item.bundleID, text: "\(Self.appName(item.bundleID)) isn’t responding."))
            }
            return
        }
        // Switched on and still not drawn: folded behind the overflow arrow (it has a slot),
        // or MenuBarAgent stopped applying the list (no slot at all). Asked while still on.
        let isOn = switches.isAllowed(item.bundleID) == true
        let pid = item.pid
        scanQueue.async { [weak self] in
            let slots = isOn ? MenuBarScanner.agentSlotPIDs() : nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                endReveal()
                let name = Self.appName(item.bundleID)
                if let slots, !slots.contains(pid) {
                    menuBarStalled()
                    reportFailure(
                        .app(
                            bundleID: item.bundleID,
                            text: "Couldn’t open the menu of \(name): the menu bar stopped updating."))
                } else {
                    reportFailure(
                        .app(
                            bundleID: item.bundleID,
                            text: "Couldn’t open the menu of \(name): not enough room in the menu bar."))
                }
            }
        }
    }

    /// Why a click in the panel failed. The click closed the panel, so soon after it the
    /// panel comes back to say why; later, the reason waits for the next opening.
    private func reportFailure(_ report: PanelNotes.Report) {
        notes.post(report)
        if ContinuousClock.now - lastClick < Self.failureReopenWindow { showPanel?() }
    }

    /// Name and icon from the app's bundle on disk; a deleted app shows its bundle ID.
    private static func notRunningEntry(_ bundleID: String) -> AppEntry {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return AppEntry(bundleID: bundleID, name: bundleID, icon: nil, isRunning: false)
        }
        let name = (FileManager.default.displayName(atPath: url.path) as NSString).deletingPathExtension
        return AppEntry(
            bundleID: bundleID, name: name, icon: NSWorkspace.shared.icon(forFile: url.path), isRunning: false)
    }

    static func appName(_ bundleID: String) -> String {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName ?? bundleID
    }

    private static func shortcutTaken(_ combo: KeyCombo) -> String {
        "\(combo.displayString) is taken by macOS or another app. Choose another shortcut."
    }
}
