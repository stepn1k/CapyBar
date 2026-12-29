import AppKit
import CapyBarCore
import Observation
import ServiceManagement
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
        /// `Allowlist.needsUnscannedEntry`). Clicking it lends the app its switch first and looks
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
    /// How long an app lent its switch that was never laid out may take to publish its icons:
    /// MenuBarAgent applies the switched-on entry first.
    static let lendTimeout = MenuBarAgentWatch.applyTimeout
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
    /// A move to Applications started from the panel is under way.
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
    private var loginItemStatus = SMAppService.Status.notRegistered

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

    /// A shield while any VPN is connected, and a row per VPN in the panel.
    var showsVPNStatus: Bool {
        didSet {
            guard showsVPNStatus != oldValue else { return }
            prefs.showsVPNStatus = showsVPNStatus
            if showsVPNStatus {
                networkWatch.start()
            } else {
                networkWatch.stop()
                setVPNs([])
            }
        }
    }

    var menuBarIcon: MenuBarIcon {
        didSet {
            guard menuBarIcon != oldValue else { return }
            prefs.menuBarIcon = menuBarIcon
            onMenuBarIconChange?()
        }
    }

    /// Called when `menuBarIcon` changes, so the status item can redraw itself.
    @ObservationIgnored var onMenuBarIconChange: (() -> Void)?

    private(set) var vpns: [VPNStatus] = []
    /// Redraw the shield and update the names in its tooltip.
    @ObservationIgnored var onVPNChange: (() -> Void)?

    /// Reset when the panel closes.
    var showsSettings = false

    /// The settings' own switches and links, in the order drawn under the apps, for the
    /// keyboard.
    enum OptionRow: String, CaseIterable {
        /// The last row of the app list, where this macOS has the indicator.
        case accessIndicator
        /// The block that opens System Settings › Menu Bar, under the apps.
        case menuBarSettings
        /// The tiles, left to right, then the card's rows.
        case hideNewApps, vpnStatus, checksForUpdates, shortcut, menuBarIcon, showsNotRunningApps
        /// The block that opens System Settings › Login Items, under the card.
        case loginItemsSettings

        /// The tiles, which `shown` lists right after `menuBarSettings`. Three fit the
        /// panel's width.
        static let tiles: [OptionRow] = [.hideNewApps, .vpnStatus, .checksForUpdates]

        @MainActor static let shown = allCases.filter { $0 != .accessIndicator || canHideIndicator }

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
        if !isBusy { shown.vpnIDs = vpns.filter { $0.appBundleID != nil }.map(\.id) }
        shown.update = Updater.shared.available != nil
        shown.moveToApplications = canMoveToApplications
        shown.settings = showsSettings
        return PanelNavigator.zones(for: shown)
    }

    /// The settings' rows, by ID, in the order drawn: the apps (bundle IDs), then
    /// the block under them, the tiles and the rest (`OptionRow.rowID`).
    private var settingsRows: [String] {
        appEntries.map(\.bundleID) + OptionRow.shown.map(\.rowID)
    }

    /// The rows of tiles in `settingsRows`. The blocks that open System Settings, before the
    /// tiles and at the end, are rows of one, so that Tab stops at each.
    private func settingsTiles(in rows: [String]) -> [Range<Int>] {
        let indicatorRows = OptionRow.shown.first == .accessIndicator ? 1 : 0
        assert(
            OptionRow.shown.dropFirst(indicatorRows).starts(with: [.menuBarSettings] + OptionRow.tiles),
            "The Menu Bar block, then the tiles come right under the app list in OptionRow")
        assert(OptionRow.shown.last == .loginItemsSettings, "The Login Items block comes last in OptionRow")
        let menuBar = appEntries.count + indicatorRows
        let firstTile = menuBar + 1
        return [menuBar..<firstTile, firstTile..<(firstTile + OptionRow.tiles.count), (rows.count - 1)..<rows.count]
    }

    /// A key-down while the panel is open, already translated (`PanelKeyRoute`). Returns
    /// what the panel must do; `.ignored` lets the event go on to the system. Escape
    /// always closes.
    /// `isRepeat`: the key is held down (`PanelNavigator.handle`).
    func handlePanelKey(_ route: PanelKeyRoute, isRepeat: Bool = false) -> PanelNavigator.Effect {
        guard isReady else { return route == .key(.escape) ? .close : .ignored }
        if asksForIndicatorFile {
            switch route {
            case .key(.escape): cancelIndicatorFile()
            case .key(.returnKey): if !isRepeat { chooseIndicatorFile() }
            default: return .ignored
            }
            return .handled
        }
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

    /// Return or Space on a settings row: flips its switch, records the shortcut, picks the
    /// next icon, or opens System Settings.
    private func pressSettingsRow(_ id: String) {
        switch OptionRow(rowID: id) {
        case .accessIndicator: setIndicatorHidden(!isIndicatorHidden)
        case .hideNewApps: hideNewApps.toggle()
        case .showsNotRunningApps: showsNotRunningApps.toggle()
        case .shortcut: isRecordingHotkey = true
        case .menuBarIcon: menuBarIcon = menuBarIcon.next
        case .vpnStatus: showsVPNStatus.toggle()
        case .checksForUpdates: Updater.shared.checksAutomatically.toggle()
        case .loginItemsSettings: openLoginItemsSettings()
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

    var acceptsTyping: Bool { isReady && hasIconKeys && !asksForIndicatorFile }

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
        shownRows.panelClosed()
        // The Open panel closes this one and brings it back to the same step.
        if !isChoosingListFile { asksForIndicatorFile = false }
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
                stallChecks.cancel()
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
    /// Only an installed copy hides icons, and of two the one LaunchServices resolves: one
    /// copy owns the switches and their record, and a second one would fight it.
    var canHide: Bool { installProblem == nil }

    @ObservationIgnored private let prefs: Preferences
    @ObservationIgnored private let presser = ItemPresser()
    @ObservationIgnored private let scanQueue = DispatchQueue(label: "app.capybar.scan", qos: .userInitiated)
    @ObservationIgnored private var items: [MenuBarItem] = []
    /// Apps with an icon in the bar that the item scan did not find, typically folded
    /// behind macOS's overflow arrow.
    @ObservationIgnored private var unscannedOwners: Set<String> = []
    /// Settings rows stay under the pointer until this panel closes.
    @ObservationIgnored private var shownRows = ShownRows()
    /// Pause hiding for the group, but only the clicked app can borrow a user's switch.
    @ObservationIgnored private var loan: (target: String, group: Set<String>)?
    private var lentGroup: Set<String> { loan?.group ?? [] }
    /// Hidden apps MenuBarAgent hasn't listed yet: their icons still show until it does.
    @ObservationIgnored private var unlisted: Set<String> = []
    @ObservationIgnored private var runningObservation: NSKeyValueObservation?
    @ObservationIgnored private var lastRunning: Set<String> = []
    @ObservationIgnored private var hadOtherCopy = false
    /// Never-seen apps waiting for their status-item check, with the time after which
    /// they are dropped.
    @ObservationIgnored private var autoHideCandidates: [String: ContinuousClock.Instant] = [:]
    /// In-memory copy of `prefs.known`, for telling new apps apart (`considerNewApps`).
    @ObservationIgnored private var known: Set<String> = []
    /// In-memory copy of `prefs.iconless`.
    @ObservationIgnored private var iconless: Set<String>
    /// Waits for a lent app's icons; separate from `scanQueue` so a scan opened
    /// meanwhile does not queue behind it.
    @ObservationIgnored private let lendQueue = DispatchQueue(label: "app.capybar.lend", qos: .userInitiated)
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
    @ObservationIgnored private var switchOwnership = SwitchOwnership()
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
        /// Entries whose icons didn't come back, by switch key:
        /// MenuBarAgent stopped applying changes. Said also while nothing is hidden.
        case notShown(Set<String>)
    }

    private(set) var menuBarProblem: MenuBarProblem?
    /// The user's restart of the menu bar is under way: the row's button waits.
    private(set) var isRestartingMenuBar = false
    /// The processes whose icons stayed, while `menuBarProblem` is `.stalled`. Empty when a
    /// lent icon never appeared: its absence proves nothing, so only a restart ends that.
    @ObservationIgnored private var stayedPIDs: Set<pid_t> = []
    /// Checks 4 s after a switch-off that the items left the menu bar.
    @ObservationIgnored private lazy var stallChecks = StallCheckSchedule(delay: MenuBarStall.goneCheckDelay) {
        [weak self] _, generation in
        self?.runStallCheck(generation: generation)
    }
    /// About 1.5 s after switching entries back on: did their items come back?
    @ObservationIgnored private lazy var shownChecks = StallCheckSchedule(delay: MenuBarStall.checkDelay) {
        [weak self] keys, generation in
        self?.runShownCheck(keys, generation: generation)
    }
    /// Hides macOS's own access indicator, when the user turned that on.
    @ObservationIgnored private lazy var indicator: IndicatorHider = {
        let hider = IndicatorHider(
            list: ControlCenterListStore(), activities: liveActivities, watch: IndicatorLogWatch(), prefs: prefs,
            ownBundleID: ownID)
        hider.onProblemChange = { [weak self] in
            self?.indicatorProblem = $0
            // The switch shows off then, and only the user turns it on again.
            if $0 == .failed { self?.hidesIndicator = false }
        }
        return hider
    }()
    @ObservationIgnored private let liveActivities = SystemLiveActivityStore()
    /// The user's choice; `isIndicatorHidden` is what the switch shows.
    private var hidesIndicator: Bool {
        didSet { prefs.hidesIndicator = hidesIndicator }
    }
    private(set) var indicatorProblem: IndicatorHider.Problem?
    /// The panel asks for the Live Activity file, only after the user turned hiding on.
    private(set) var asksForIndicatorFile = false
    private(set) var indicatorChoiceFailed = false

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
        menuBarIcon = prefs.menuBarIcon
        hidesIndicator = prefs.hidesIndicator
        hotkey = prefs.hotkey
        ownID = Bundle.main.bundleIdentifier ?? ""
        installProblem = Self.findInstallProblem(bundleID: ownID)
    }

    private static func findInstallProblem(bundleID: String) -> InstallLocation.Problem? {
        let own = Bundle.main.bundleURL
        let folders = InstallLocation.Folders.current
        func resolved() -> String? {
            guard !bundleID.isEmpty else { return nil }
            return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map(AppIdentity.canonicalPath)
        }
        func problem() -> InstallLocation.Problem? {
            InstallLocation.problem(
                bundlePath: AppIdentity.canonicalPath(own), resolvedPath: resolved(), folders: folders)
        }
        let first = problem()
        guard first == .otherCopy(nil) else { return first }
        // LaunchServices knows no copy, for example right after a move: register this one
        // and look again.
        LSRegisterURL(own as CFURL, true)
        return problem()
    }

    /// Why hiding is off because of where CapyBar runs. Kept apart from `notes`, which
    /// go once seen, so it never goes away while it holds.
    var installMessage: String? {
        switch installProblem {
        case .notInstalled:
            return "To hide icons, move CapyBar to the Applications folder."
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
        installProblem == .notInstalled && AppMover.canMove(bundleID: ownID) && !isMoving
    }

    // MARK: - Lifecycle

    func start() {
        // First: the Option check below already reads and writes the list.
        renewListAccess()
        // Safe mode: hold Option while launching to start with everything visible. Every
        // switch CapyBar turned off goes back on.
        if NSEvent.modifierFlags.contains(.option) { isPaused = true }
        // Not from Downloads, or while another copy is the installed one: the login item
        // would point at the wrong copy.
        if canHide, !prefs.loginItemOffered {
            prefs.loginItemOffered = true
            addLoginItem()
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
        hadOtherCopy = otherCopyRunning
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
        scanItems()
    }

    /// Renews access to the list file from the bookmark saved when the user picked it. Also
    /// in a copy that can't hide: it still switches back on what CapyBar switched off.
    private func renewListAccess() {
        if let bookmark = prefs.indicatorBookmark,
            case .refreshed(let fresh) = ListFileAccess.renew(
                from: bookmark, listFile: SystemLiveActivityStore.fileURL)
        {
            prefs.indicatorBookmark = fresh
        }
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

    nonisolated private static let systemSettingsID = "com.apple.systempreferences"
    /// How long after System Settings leaves the front a switched-on entry still counts as
    /// the user's.
    private static let settingsGrace: Duration = .seconds(5)
    @ObservationIgnored private var lastFrontmostID: String?
    @ObservationIgnored private var settingsLeftAt: ContinuousClock.Instant?

    private func frontmostChanged(to id: String?) {
        if lastFrontmostID == Self.systemSettingsID, id != Self.systemSettingsID { settingsLeftAt = .now }
        lastFrontmostID = id
    }

    /// A delayed write can arrive just after the user leaves System Settings.
    private var settingsActive: Bool {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.systemSettingsID { return true }
        guard let left = settingsLeftAt else { return false }
        return ContinuousClock.now - left < Self.settingsGrace
    }

    /// The panel's button for a copy in Downloads that did not move itself at launch. On
    /// success CapyBar quits and the moved copy starts.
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
        // Left changed only without the file: macOS then still shows its white icon, so
        // nothing is hidden for good and there is nothing to ask the user.
        _ = restoreIndicator()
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

    /// Prepare one snapshot for the termination decision and the asynchronous check.
    var iconsToCheck: [String: Set<pid_t>] {
        isTrusted ? runningProcesses(ofKeys: switches.releasedKeys) : [:]
    }

    /// Wait for MenuBarAgent after Quit or Uninstall. Only confirmed missing icons
    /// warrant a warning. A silent agent leaves the record for the next launch.
    func iconsNotBack(_ running: [String: Set<pid_t>]) async -> Set<String> {
        guard !running.isEmpty else { return [] }
        try? await Task.sleep(for: MenuBarStall.checkDelay)
        guard case .checked(let shown, let missing) = await checkShownOffMain(running) else { return [] }
        if switchOwnership.isHeld { switches.confirmShown(shown) }
        guard !missing.isEmpty else { return [] }
        logIconsNotBack(missing.count)
        return missing
    }

    /// At Quit, from the alert's button: the user chose to restart the menu bar.
    func restartMenuBarBeforeQuitting() {
        let ok = MenuBarAgentWatch.restart() != nil
        logger.info("menu bar restarted at quit \(LogEvent.menuBarRestart.tag("ok=\(ok)"), privacy: .public)")
    }

    /// From here on nothing hides any more: no rechecks, no stall checks, no file watch, and
    /// `apply` does nothing. Only `restoreSwitches` still writes.
    private func beginShutdown() {
        isShuttingDown = true
        switchKeeper.cancel()
        stallChecks.cancel()
        shownChecks.cancel()
        listWatch.stop()
    }

    // MARK: - VPN

    private func networkChanged(_ snapshot: NetworkSnapshot) {
        guard showsVPNStatus else { return }
        setVPNs(
            VPNStatus.evaluate(snapshot) { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil })
    }

    private func setVPNs(_ statuses: [VPNStatus]) {
        guard statuses != vpns else { return }
        let connected = statuses.contains(where: \.isConnected)
        if connected != vpns.contains(where: \.isConnected) {
            let state = connected ? "connected" : "not connected"
            logger.info("VPN \(state, privacy: .public)")
        }
        vpns = statuses
        onVPNChange?()
    }

    /// Opens the VPN app's menu bar icon like any hidden one, whether CapyBar hides it or
    /// not; starts the app when it isn't running.
    func openVPNApp(_ bundleID: String) {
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
            reportFailure(.iconNotFound(bundleID: bundleID, name: Self.appName(bundleID)))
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
        let hasOtherCopy = otherCopyRunning
        let copiesChanged = hasOtherCopy != hadOtherCopy
        hadOtherCopy = hasOtherCopy
        let running = runningBundleIDs
        let launched = running.subtracting(lastRunning)
        let quit = lastRunning.subtracting(running)
        lastRunning = running
        if !quit.isEmpty { notes.appsQuit(quit) }
        guard !launched.isEmpty || copiesChanged else { return }
        considerNewApps(launched)
        apply()
        // A previously quiet app or helper may now have an icon we can verify.
        let released = switches.releasedKeys
        if !released.isEmpty, !switches.itemBundleIDs(ofKeys: released).isDisjoint(with: launched) {
            shownChecks.schedule(released)
        }
        // A hidden app MenuBarAgent hasn't listed yet: its entry comes once its item shows.
        if !launched.isDisjoint(with: unlisted) { switchKeeper.trigger(.appLaunched) }
    }

    /// A new MenuBarAgent lists its entries again as it starts: check the list after it.
    private func noticeAgentRestart() {
        guard agentWatch.observe(MenuBarAgentWatch.currentPID()) else { return }
        logger.info("MenuBarAgent restarted \(LogEvent.agentRestarted.tag(), privacy: .public)")
        if menuBarProblem == .stalled { menuBarProblem = nil }
        // A look at the old one says nothing about this one, which is checked once it settles.
        stallChecks.cancel()
        indicator.menuBarRestarted()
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
        systemSettingsID, "com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent",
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
                guard app?.bundleIdentifier == Self.systemSettingsID else { return }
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

    private func addLoginItem() {
        if let error = LoginItem.set(true) {
            notes.post(.general("Couldn’t turn on Open at Login: \(error)"))
        }
        refreshLoginItem()
    }

    /// CapyBar is not in Login Items, and this copy may be added.
    var canAddLoginItem: Bool { canHide && loginItemStatus != .enabled && !loginItemNeedsApproval }
    /// CapyBar is in Login Items, but macOS still waits for the user to allow it.
    var loginItemNeedsApproval: Bool { loginItemStatus == .requiresApproval }

    /// System Settings at Login Items. An app that isn't listed there has no switch to turn
    /// on, so a missing CapyBar is added first, as the block then says.
    func openLoginItemsSettings() {
        // The user may have changed the list since the panel opened.
        let offeredToAdd = canAddLoginItem
        refreshLoginItem()
        if offeredToAdd && canAddLoginItem { addLoginItem() }
        LoginItem.openSystemSettings()
    }

    /// The user changes it in System Settings, so it is re-read when the panel opens.
    func refreshLoginItem() {
        let status = LoginItem.status
        if loginItemStatus != status { loginItemStatus = status }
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
        guard restoreIndicator() else {
            isShuttingDown = false
            apply()
            return "Couldn’t bring back the access indicator. Turn on Hide for it and choose the file, then turn Hide "
                + "off and uninstall again."
        }
        guard restoreSwitches() else {
            isShuttingDown = false
            apply()
            if hasOutstandingLoans { return "Couldn’t put the menu bar switches back. Try uninstalling again." }
            return "Couldn’t turn your icons back on. Choose the menu bar list again, or switch them on "
                + "in System Settings › Menu Bar, then uninstall."
        }
        let notBack = await iconsNotBack(iconsToCheck)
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

    /// While another copy runs, this one hides nothing new: the two would fight over the
    /// list and the record. Only the copy holding the switches may still restore them (see
    /// `SwitchOwnership`).
    private var otherCopyRunning: Bool { !otherCopies.isEmpty }

    /// Only with full access: without it a hidden icon couldn't be opened from the panel,
    /// so after a revoke, or a grant for some apps only, every icon shows again.
    private var wantsHiding: Bool { canHide && isTrusted && !isPaused && !isShuttingDown }

    /// Whether a recheck could change anything: something is to be hidden, or CapyBar has
    /// switches to put back (also in a copy that can't hide).
    private var wantsReconcile: Bool {
        guard !isShuttingDown else { return false }
        return (wantsHiding && !hidden.isEmpty) || !switches.ledger.isEmpty || !switches.lentKeys.isEmpty
            || hidesIndicator || indicator.hasRecord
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
    /// state (hidden, lent, paused, trust), so calling it again is always safe.
    private func apply(toggle: (id: String, hide: Bool)? = nil) {
        guard !isShuttingDown else { return }
        defer { updateIndicator() }
        let hasOtherCopy = otherCopyRunning
        let hiding = wantsHiding
        // A second copy pauses normal writes. The copy that switched the apps must still
        // finish its own loan or restore the switches when it stops hiding.
        let restoring = !hiding || (loan == nil && hasOutstandingLoans)
        guard switchOwnership.claim(otherCopyRunning: hasOtherCopy, restoring: restoring) else {
            // Read only, so the panel shows the real reason, not a setup step.
            listStatus = switches.refreshStatus()
            if canHide { hidingProblem = "Another copy of CapyBar is running, so this one doesn’t hide icons." }
            return
        }
        var next = hidden
        let outcome = switches.reconcile(
            hidden: &next, hiding: hiding, loan: canHide && isTrusted && !hasOtherCopy ? loan : nil,
            toggle: hasOtherCopy ? nil : toggle, settingsActive: settingsActive)
        // A newly listed app or a fresh hide gets another chance after a missed icon.
        let recovered = clearIconless(outcome.covered.union(next.subtracting(hidden)))
        if hidden != next || recovered {
            if isPanelOpen { shownRows.update(from: hidden, to: next) }
            reportManualShow(hidden.intersection(outcome.letGo))
            hidden = next
            rebuildEntries()
        }
        listStatus = switches.status
        if listStatus != .needsAccess { listChoiceFailed = false }
        let newlyUnlisted = outcome.unlisted.subtracting(unlisted)
        unlisted = outcome.unlisted
        hidingProblem = describe(outcome)
        if case .unlisted(let ids) = menuBarProblem {
            let still = ids.intersection(unlistedRunning)
            menuBarProblem = still.isEmpty ? nil : .unlisted(still)
        }
        if isNotShown { updateMissingIcons() }
        if listStatus != .ready {
            menuBarProblem = nil
        } else if !wantsHiding, !isNotShown {
            menuBarProblem = nil
        }
        if !outcome.switchedOff.isEmpty { stallChecks.schedule(outcome.switchedOff) }
        if !outcome.released.isEmpty { shownChecks.schedule(switches.releasedKeys) }
        updateListWatch()
        // A hidden app that runs but isn't listed (at launch, or just hidden) gets the same
        // rechecks as one that just started, so a long wait is reported too.
        if hiding, !newlyUnlisted.isEmpty, !newlyUnlisted.isDisjoint(with: runningBundleIDs) {
            switchKeeper.trigger(.appLaunched)
        }
    }

    /// Switches back on everything CapyBar turned off: Quit, Uninstall. Apps the user
    /// switched back on in System Settings meanwhile leave the cubby, or the next launch
    /// would hide them again. True when nothing CapyBar turned off is left off.
    /// The copy that switched them restores them even while another one runs. A copy that
    /// didn't leaves them to the other one, or restores them if it is the only one left.
    @discardableResult
    private func restoreSwitches() -> Bool {
        guard switchOwnership.claim(otherCopyRunning: otherCopyRunning, restoring: true) else { return true }
        let (complete, letGo) = switches.restoreAll(intent: hidden, settingsActive: settingsActive)
        let shown = hidden.intersection(letGo)
        if !shown.isEmpty {
            hidden.subtract(shown)
            reportManualShow(shown)
            rebuildEntries()
        }
        listStatus = switches.status
        return complete
    }

    // MARK: - The access indicator

    static var canHideIndicator: Bool { SystemLiveActivityStore.isSupported }

    var isIndicatorHidden: Bool { hidesIndicator && indicatorProblem == nil }

    /// The switch in the app list. The first time, or after the file's access went, the
    /// panel asks for the file before anything changes.
    func setIndicatorHidden(_ hide: Bool) {
        notes.clearReport()
        guard hide else {
            hidesIndicator = false
            apply()
            // Turned on again later, it hides everything afresh.
            prefs.indicatorShownClients = []
            return
        }
        // The panel already says why this copy can't.
        guard canHide else { return }
        guard IndicatorLogWatch.isAllowed else {
            indicatorProblem = .needsAdministrator
            return
        }
        guard liveActivities.isWritable else {
            indicatorChoiceFailed = false
            asksForIndicatorFile = true
            return
        }
        hidesIndicator = true
        indicator.reset()
        apply()
    }

    /// Cancel also gives up on an indicator that was hidden until the file's access went.
    func cancelIndicatorFile() {
        asksForIndicatorFile = false
        if hidesIndicator { setIndicatorHidden(false) }
    }

    /// The step's button.
    func chooseIndicatorFile() {
        let file = SystemLiveActivityStore.fileURL
        pickFile(file, message: "Choose \(file.lastPathComponent) to let CapyBar hide the access indicator.") {
            [self] bookmark in
            if let bookmark { prefs.indicatorBookmark = bookmark }
            indicatorChoiceFailed = !liveActivities.isWritable
            if !indicatorChoiceFailed {
                asksForIndicatorFile = false
                setIndicatorHidden(true)
            }
        }
    }

    /// Follows the same conditions as hiding apps. While another copy runs, only the one that
    /// hides the indicator may write, and only to show it again.
    private func updateIndicator() {
        guard hidesIndicator || indicator.hasRecord else { return }
        let hasOtherCopy = otherCopyRunning
        guard indicator.isRunning || !hasOtherCopy else { return }
        let wanted = wantsHiding && hidesIndicator && !hasOtherCopy
        // Right after a launch or while the list file is replaced it can't be read for a moment.
        guard !wanted || listStatus == .ready || indicator.isRunning else { return }
        indicator.update(wanted: wanted)
    }

    /// At Quit and Uninstall. False when a Live Activity stays hidden.
    private func restoreIndicator() -> Bool {
        guard indicator.isRunning || (indicator.hasRecord && !otherCopyRunning) else { return true }
        return indicator.restore()
    }

    var hasOutstandingLoans: Bool { !switches.lentKeys.isEmpty }

    private func reportManualShow(_ shown: Set<String>) {
        guard !shown.isEmpty else { return }
        let names = Self.appNames(shown)
        let pronoun = shown.count == 1 ? "it" : "them"
        notes.post(.general("\(names) turned on in System Settings, so CapyBar shows \(pronoun) again."))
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
            stallChecks.schedule(switches.switchedOffKeys)
        case .appLaunched where !unlistedRunning.isEmpty:
            checksUnlisted = true
            stallChecks.schedule([])
        default:
            break
        }
    }

    private func describe(_ outcome: MenuBarSwitches.Outcome) -> String? {
        if !outcome.overflow.isEmpty { return "CapyBar can’t switch off any more apps, so some icons still show." }
        if !outcome.unswitchable.isEmpty, listStatus == .ready {
            let names = Self.appNames(outcome.unswitchable)
            let still = outcome.unswitchable.count == 1 ? "its icon still shows" : "their icons still show"
            return "macOS doesn’t let CapyBar switch off \(names), so \(still)."
        }
        // Not ready: the setup step says why.
        guard outcome.failed, listStatus == .ready else { return nil }
        return "Couldn’t change macOS’s menu bar list. Some icons may still show."
    }

    func setHidden(_ isHidden: Bool, for bundleID: String) {
        guard bundleID != ownID, Preferences.isValidBundleID(bundleID) else { return }
        notes.appToggled(bundleID)
        apply(toggle: (bundleID, isHidden))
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
        guard isTrusted || AccessibilityTrust.isTrusted, !candidates.isEmpty else { return }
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
        hidden.formUnion(toHide.flatMap { switches.group($0) })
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
        pickFile(ControlCenterListStore.fileURL) { [self] bookmark in
            if let bookmark { prefs.listBookmark = bookmark }
            apply()
            listChoiceFailed = listStatus == .needsAccess
        }
    }

    /// Asks for one protected file. The panel steps aside meanwhile and comes back as it was.
    /// `picked` runs only when the user picked it.
    private func pickFile(_ file: URL, message: String? = nil, picked: @escaping @MainActor (Data?) -> Void) {
        guard canHide, !isChoosingListFile else { return }
        isChoosingListFile = true
        let hadSettings = showsSettings
        closePanel?()
        ListFilePicker.choose(file, message: message) { [weak self] url in
            guard let self else { return }
            isChoosingListFile = false
            if let url { picked(ListFileAccess.bookmark(for: url)) }
            showsSettings = hadSettings
            reopenPanel?()
        }
    }

    /// Running processes whose icons must be gone: switched off, and not lent.
    private var expectedGone: [pid_t: String] {
        Self.running(switches.itemBundleIDs(ofKeys: switches.switchedOffKeys).subtracting(lentGroup))
    }

    private static func running(_ ids: Set<String>) -> [pid_t: String] {
        var found: [pid_t: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            if let id = app.bundleIdentifier, ids.contains(id) { found[app.processIdentifier] = id }
        }
        return found
    }

    /// 4 s after a switch-off: did the items leave the menu bar? Asks MenuBarAgent which
    /// processes still have a place in it, off the main thread. Looks at everything switched
    /// off, so a check replaced by a newer one loses nothing.
    private func runStallCheck(generation: Int) {
        guard isTrusted, wantsHiding, listStatus == .ready else { return }
        scanQueue.async { [weak self] in
            let slots = MenuBarScanner.agentSlotPIDs()
            Task { @MainActor [weak self] in self?.stallChecked(slots: slots, generation: generation) }
        }
    }

    private func stallChecked(slots: Set<pid_t>?, generation: Int) {
        // A newer switch-off scheduled another check, or hiding stopped meanwhile.
        guard stallChecks.isCurrent(generation), wantsHiding, listStatus == .ready else { return }
        let reportsUnlisted = checksUnlisted
        // As things are now: an app shown again or lent since the check began isn't a stall.
        let expectedGone = expectedGone
        clearStallIfOver(expectedGone: expectedGone, slots: slots)
        let verdict = MenuBarStall.evaluate(
            expectedGone: expectedGone, unlistedRunning: reportsUnlisted ? Self.running(unlistedRunning) : [:],
            slots: slots)
        // Without an answer, or behind a stall, unlisted apps wait for the next check.
        switch verdict {
        case .fine, .unlisted: checksUnlisted = false
        case .stalled, .unknown: break
        }
        switch verdict {
        case .fine:
            // This says nothing about a pending return, or an icon a loan didn't bring.
            logger.info("switched-off icons left the menu bar")
            if reportsUnlisted, case .unlisted = menuBarProblem { menuBarProblem = nil }
        case .stalled(let pids):
            menuBarStalled(stayed: pids)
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

    private func runningProcesses(ofKeys keys: Set<String>) -> [String: Set<pid_t>] {
        guard !keys.isEmpty else { return [:] }
        var byID: [String: Set<pid_t>] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let id = app.bundleIdentifier else { continue }
            byID[id, default: []].insert(app.processIdentifier)
        }
        return switches.runningProcesses(ofKeys: keys, byID: byID)
    }

    /// Did the switched-on items come back? Read on `scanQueue`, off the main thread.
    private func checkShownOffMain(_ running: [String: Set<pid_t>]) async -> MenuBarStall.ShownVerdict {
        let queue = scanQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(
                    returning: MenuBarStall.evaluateShown(
                        expected: running, slots: MenuBarScanner.agentSlotPIDs(),
                        publishes: MenuBarScanner.publishesItems(pid:)))
            }
        }
    }

    private func logIconsNotBack(_ count: Int) {
        logger.error(
            "switched-on icons didn’t come back \(LogEvent.menuBarNotShown.tag("n=\(count)"), privacy: .public)")
    }

    /// About 1.5 s after switching entries back on: did their items come back? MenuBarAgent
    /// can stop applying the list while the file says "on" (and later write its stale
    /// "off" back), so until their items are seen drawn CapyBar keeps watching them.
    private func runShownCheck(_ keys: Set<String>, generation: Int) {
        guard isTrusted, listStatus == .ready, !isShuttingDown else { return }
        let running = runningProcesses(ofKeys: keys.intersection(switches.releasedKeys))
        guard !running.isEmpty else { return }
        Task { [weak self] in
            guard let verdict = await self?.checkShownOffMain(running) else { return }
            self?.shownChecked(verdict, generation: generation)
        }
    }

    private func shownChecked(_ verdict: MenuBarStall.ShownVerdict, generation: Int) {
        guard switchOwnership.isHeld, shownChecks.isCurrent(generation), listStatus == .ready, !isShuttingDown,
            case .checked(let shown, let absent) = verdict
        else { return }
        switches.confirmShown(shown)
        updateMissingIcons(adding: absent)
    }

    /// Keep a warning until that entry comes back or stops being wanted on.
    private func updateMissingIcons(adding missing: Set<String> = []) {
        var pending = missing
        if case .notShown(let earlier) = menuBarProblem { pending.formUnion(earlier) }
        pending.formIntersection(switches.releasedKeys)
        if !pending.isEmpty {
            menuBarProblem = .notShown(pending)
            if !missing.isEmpty { logIconsNotBack(pending.count) }
        } else if isNotShown {
            menuBarProblem = nil
        }
    }

    private func menuBarStalled(stayed: Set<pid_t>) {
        guard menuBarProblem != .stalled else {
            stayedPIDs = stayedPIDs.isEmpty || stayed.isEmpty ? [] : stayedPIDs.union(stayed)
            return
        }
        menuBarProblem = .stalled
        stayedPIDs = stayed
        logger.error("switched-off icons stayed in the menu bar \(LogEvent.menuBarStalled.tag(), privacy: .public)")
    }

    private func clearStallIfOver(expectedGone: [pid_t: String], slots: Set<pid_t>?) {
        guard menuBarProblem == .stalled,
            MenuBarStall.isOver(stayed: stayedPIDs, expectedGone: expectedGone, slots: slots)
        else { return }
        menuBarProblem = nil
        logger.info("switched-off icons left the menu bar late")
    }

    /// The panel row's button, and only that: restarting MenuBarAgent makes the whole menu
    /// bar blink, so CapyBar never does it by itself. launchd starts it again; the new one
    /// is noticed like any MenuBarAgent restart, which checks the list and the stall again.
    func restartMenuBar() {
        guard menuBarProblem != nil, !isRestartingMenuBar else { return }
        guard let pid = MenuBarAgentWatch.restart() else {
            logger.error("couldn’t restart the menu bar \(LogEvent.menuBarRestart.tag("ok=false"), privacy: .public)")
            return
        }
        isRestartingMenuBar = true
        // Looked for on the schedule of the list rechecks after a MenuBarAgent restart.
        let checks = SwitchKeeper.delays[.agentRestarted] ?? [.seconds(1), .seconds(3)]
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
        apply()
        scanItems()
    }

    /// The scan alone, also at launch: the first opening of the panel then already has
    /// the icons, rather than swapping its cells for them as the scan comes in.
    private func scanItems() {
        guard isTrusted, !isScanning else { return }
        isScanning = true
        let generation = shownChecks.generation
        let stallGeneration = stallChecks.generation
        let pending = iconsToCheck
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
                // Not if an app was switched off again since the scan began.
                if stallGeneration == stallChecks.generation {
                    clearStallIfOver(expectedGone: expectedGone, slots: scan?.slotPIDs)
                }
                let owners = swept.union(unscannedOwners)
                if !pending.isEmpty {
                    // A scan can prove presence. Only the delayed check can report absence.
                    let verdict = MenuBarStall.evaluateShown(
                        expected: pending, slots: scan?.slotPIDs, publishes: { _ in false })
                    shownChecked(verdict, generation: generation)
                }
                clearIconless(owners)
                rebuildEntries()
            }
        }
    }

    @discardableResult
    private func clearIconless(_ apps: Set<String>) -> Bool {
        guard !iconless.isDisjoint(with: apps) else { return false }
        iconless.subtract(apps)
        prefs.iconless = iconless
        return true
    }

    private func rebuildEntries() {
        var info: [pid_t: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.runningApplications { info[app.processIdentifier] = app }

        // Apps with status items (also those folded behind macOS's overflow arrow), plus
        // hidden running apps whose items we cannot see right now, plus hidden apps that
        // are not running: anything in the cubby can always be seen and taken out again.
        // Rows the user just toggled stay put for this opening of the panel.
        var entries: [String: AppEntry] = [:]
        let folded = info.values.compactMap { app in
            app.bundleIdentifier.flatMap { unscannedOwners.contains($0) ? ($0, app.processIdentifier) : nil }
        }
        let owners = items.map { ($0.bundleID, $0.pid) } + folded
        let hiddenRunning = info.values.compactMap { app in
            app.bundleIdentifier.flatMap {
                hidden.contains($0) || shownRows.contains($0) ? ($0, app.processIdentifier) : nil
            }
        }
        for (bundleID, pid) in owners + hiddenRunning where entries[bundleID] == nil && bundleID != ownID {
            entries[bundleID] = AppEntry(info[pid], bundleID: bundleID)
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
                let app = AppEntry(info[item.pid], bundleID: item.bundleID)
                let title = item.label.map { $0 == app.name ? app.name : "\(app.name) — \($0)" } ?? app.name
                let entry = PanelEntry(bundleID: item.bundleID, item: item, title: title, icon: app.icon)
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
            let named = AppEntry(app, bundleID: bundleID)
            let entry = PanelEntry(
                bundleID: bundleID, item: nil, pid: app.processIdentifier, title: named.name, icon: named.icon)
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
                entries[row] = AppEntry(app, bundleID: row)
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

    /// A hidden app whose icon was never laid out: lend it its switch, wait until its status
    /// items show up in Accessibility, then open the first one like any other item.
    private func openUnscanned(bundleID: String, pid: pid_t, secondary: Bool) {
        guard canLend() else { return }
        // The entry may be older than the last quit; never read another process's items
        // under this app's name.
        guard AppIdentity.isRunning(bundleID, pid: pid) else {
            rebuildEntries()
            return
        }
        beginLoan(bundleID)
        apply()
        waitForUnscanned(bundleID: bundleID, pid: pid, secondary: secondary)
    }

    /// Waits until the lent app's status items show up, then opens the first one.
    private func waitForUnscanned(bundleID: String, pid: pid_t, secondary: Bool) {
        let timeout = Self.lendTimeout
        lendQueue.async { [weak self] in
            let found = MenuBarScanner.waitForItems(pid: pid, bundleID: bundleID, timeout: timeout)
            // Read while still lent: a hidden app has no place in the bar.
            let hasSlot = found.isEmpty ? MenuBarScanner.agentSlotPIDs()?.contains(pid) : nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let first = found.first, AppIdentity.isRunning(bundleID, pid: pid) else {
                    missedIcon(bundleID: bundleID, pid: pid, hasSlot: hasSlot, secondary: secondary)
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

    /// A lent app showed no status item. A Dock app (a browser, an editor) often has
    /// none at all, so it leaves the cubby. A menu-bar-only app exists for its icon, so it
    /// stays: this was more likely a slow app. A folded icon stays too, and is opened from
    /// behind the overflow arrow while still lent.
    private func missedIcon(bundleID: String, pid: pid_t, hasSlot: Bool?, secondary: Bool) {
        guard let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier == bundleID else {
            endLoan()
            rebuildEntries()
            return
        }
        let missing = Allowlist.missingIcon(
            isDockApp: app.activationPolicy == .regular, hasSlot: hasSlot, unlisted: unlisted.contains(bundleID))
        if missing == .folded {
            return openFolded(FoldedTarget(bundleID: bundleID, pid: pid, item: nil), secondary: secondary)
        }
        endLoan()
        let name = Self.appName(bundleID)
        switch missing {
        case .folded:
            break
        case .none:
            iconless.insert(bundleID)
            prefs.iconless = iconless
            reportFailure(.app(bundleID: bundleID, text: "\(name) has no menu bar icon."))
        case .notFound:
            reportFailure(.iconNotFound(bundleID: bundleID, name: name))
        }
        rebuildEntries()
    }

    /// Switches the app off again. One loan runs at a time, so this ends it.
    private func endLoan() {
        loan = nil
        apply()
        isBusy = false
    }

    /// Keep the panel open while trying a copy. The real menu needs the panel closed.
    private func open(_ item: MenuBarItem, secondary: Bool = false) {
        guard !secondary, MenuCopy.isOffered(isPaused: isPaused, isHidden: hidden.contains(item.bundleID)) else {
            closePanel?()
            return lendAndClick(item, secondary: secondary)
        }
        guard canLend() else { return }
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
        lendQueue.async { [weak self] in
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
        lendQueue.async { [weak self] in
            let error = copy.press(handle)
            guard error != .success else { return }
            Task { @MainActor [weak self] in
                // A timeout counts as done: the app may be showing a dialog, and a second
                // press could do the entry twice.
                let done = error == .cannotComplete
                logger.info(
                    "menu of \(item.bundleID, privacy: .public): press \(error.rawValue), \(done ? "counted as done" : "lend", privacy: .public)"
                )
                if !done { self?.openWithoutCopy(item) }
            }
        }
    }

    /// Without a copy of its menu: the item is pressed where it is, which opens most
    /// menus and popovers without drawing the icon. One that showed nothing is lent its switch.
    private func openWithoutCopy(_ item: MenuBarItem) {
        guard canLend() else { return }
        isBusy = true
        notes.clearReport()
        presser.pressInPlace(item) { [weak self] outcome in
            guard let self else { return }
            isBusy = false
            switch outcome {
            case .opened:
                logger.info("menu of \(item.bundleID, privacy: .public): opened in place")
            case .nothingShown(let snapshot):
                logger.info("menu of \(item.bundleID, privacy: .public): nothing shown in place, lending")
                lendAndClick(item, secondary: false, after: snapshot)
            case .gone:
                rebuildEntries()
            case .noResponse:
                reportFailure(.notResponding(bundleID: item.bundleID, name: Self.appName(item.bundleID)))
            }
        }
    }

    /// Switches the item's app on for a moment, opens its menu, switches it off again once
    /// closed. MenuBarAgent draws it within about a second, which the press waits for.
    private func lendAndClick(_ item: MenuBarItem, secondary: Bool, after previous: PressSnapshot? = nil) {
        guard canLend() else { return }
        beginLoan(item.bundleID)
        apply()
        press(item, secondary: secondary, after: previous)
    }

    func menuCopyClosed(_ request: UUID) {
        guard menuCopySession?.request == request else { return }
        menuCopySession = nil
    }

    /// Not while another loan runs, and only with Accessibility.
    private func canLend() -> Bool {
        guard acceptsOpen, !isShuttingDown else { return false }
        guard isTrusted else {
            notes.post(.general("CapyBar needs Accessibility permission."))
            return false
        }
        return true
    }

    /// Every app that shares the item's switch is lent with it, so the switch goes on.
    private func beginLoan(_ bundleID: String) {
        isBusy = true
        notes.clearReport()
        loan = (bundleID, switches.group(bundleID))
    }

    private func press(_ item: MenuBarItem, secondary: Bool, after previous: PressSnapshot? = nil) {
        presser.press(item, preferred: prefs.preferredMethod(for: item.bundleID), secondary: secondary, after: previous)
        {
            [weak self] outcome in
            self?.finishOpen(item, outcome, secondary: secondary)
        }
    }

    private func finishOpen(_ item: MenuBarItem, _ outcome: PressOutcome, secondary: Bool) {
        guard outcome == .notDrawn, AppIdentity.isRunning(item.bundleID, pid: item.pid) else {
            endLoan()
            switch outcome {
            case .finished(let method):
                // A right click says nothing about how a left click opens this app.
                if !secondary { prefs.setPreferredMethod(method, for: item.bundleID) }
            case .notDrawn:
                rebuildEntries()
            case .responded:
                // The press before the loan opened it: nothing to learn about the icon.
                break
            case .covered:
                reportFailure(.covered(bundleID: item.bundleID, name: Self.appName(item.bundleID)))
            case .noResponse:
                reportFailure(.notResponding(bundleID: item.bundleID, name: Self.appName(item.bundleID)))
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
                if let slots, slots.contains(pid) {
                    return openFolded(FoldedTarget(bundleID: item.bundleID, pid: pid, item: item), secondary: secondary)
                }
                endLoan()
                let name = Self.appName(item.bundleID)
                guard slots != nil else {
                    reportFailure(.iconNotFound(bundleID: item.bundleID, name: name))
                    return
                }
                menuBarStalled(stayed: [])
                reportFailure(
                    .app(
                        bundleID: item.bundleID,
                        text: "Couldn’t open the menu of \(name): the menu bar stopped updating."))
            }
        }
    }

    /// Still lent, the icon folded behind the overflow arrow: open its menu from there
    /// (`FoldedOpener`), then switch the app off again. The loan lasts until the menu closes.
    private func openFolded(_ target: FoldedTarget, secondary: Bool) {
        presser.openFolded(target, preferred: prefs.preferredMethod(for: target.bundleID), secondary: secondary) {
            [weak self] result in
            guard let self else { return }
            endLoan()
            logger.info(
                "menu of \(target.bundleID, privacy: .public): folded \(LogEvent.openFolded.tag("route=\(result.route.rawValue) ok=\(result.ok)"), privacy: .public)"
            )
            if !result.ok {
                let name = Self.appName(target.bundleID)
                switch result.press {
                case .covered: reportFailure(.covered(bundleID: target.bundleID, name: name))
                case .noResponse: reportFailure(.notResponding(bundleID: target.bundleID, name: name))
                default: reportFailure(.noRoom(bundleID: target.bundleID, name: name))
                }
            }
            // An app opened without a scanned item may have published its icons by now.
            if target.item == nil { rebuildEntries() }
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

    /// The apps' names, sorted and joined for a sentence ("A, B and C").
    static func appNames(_ bundleIDs: some Collection<String>) -> String {
        ListFormatter.localizedString(byJoining: bundleIDs.map(appName).sorted())
    }

    private static func shortcutTaken(_ combo: KeyCombo) -> String {
        "\(combo.displayString) is taken by macOS or another app. Choose another shortcut."
    }
}

extension CubbyController.AppEntry {
    /// Named as the app names itself, or by its bundle ID if it has no name.
    init(_ app: NSRunningApplication?, bundleID: String) {
        self.init(bundleID: bundleID, name: app?.localizedName ?? bundleID, icon: app?.icon)
    }
}
