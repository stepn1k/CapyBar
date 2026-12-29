import AppKit
import CapyBarCore
import IOKit.ps
import SwiftUI
import UniformTypeIdentifiers

struct SettingsSection: View {
    @Bindable var controller: CubbyController

    /// Up to ten apps the list shows them all; from eleven it scrolls, and the half row
    /// at the bottom says so.
    private static let maxListHeight = 10.5 * SettingsMetrics.rowHeight

    /// One page, in the order the keyboard goes: the apps, which are what people come
    /// here for, then macOS's own icons, then the switches they come back to as tiles
    /// that show their state (like Control Center), then the rest in a card of rows, then
    /// Login Items. The page is as tall as its content, so a short app list leaves no gap
    /// above the version line, and it grows downwards, so the gear stays under the pointer.
    /// The order matches `CubbyController.settingsRows`.
    var body: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            apps
            menuBarSettings
            // No title on screen: the tiles and the card say what they are. VoiceOver
            // still hears where the app list ends and the options begin.
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
                HStack(spacing: SettingsMetrics.tileSpacing) {
                    ForEach(CubbyController.OptionRow.tiles, id: \.self) { row in
                        tile(row)
                            .focusRing(controller.isFocused(row))
                    }
                }
                moreOptions
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Options")
            // Whether CapyBar opens at login is macOS's own switch: this opens the page that
            // changes it, and adds CapyBar there if it is missing.
            loginItems
            HStack {
                HStack(spacing: 4) {
                    VersionLabel(showsUpdate: false)
                    Text("·").foregroundStyle(.tertiary).accessibilityHidden(true)
                    RepositoryLink()
                }
                Spacer()
                TipsButton(hotkey: controller.hotkey)
            }
            .padding(.horizontal, SettingsMetrics.inset)
        }
        .controlSize(.small)
    }

    /// macOS's own icons, which CapyBar can't hide, are set in System Settings.
    private var menuBarSettings: some View {
        SystemSettingsBlock(
            title: SystemItems.title, subtitle: "Manage in System Settings", icons: SystemItems.icons,
            spokenName: "Menu Bar settings, \(SystemItems.title)", action: controller.openMenuBarSettings
        )
        .focusRing(controller.isFocused(.menuBarSettings))
        .help("Open Menu Bar settings. Apps CapyBar hides are switched off there while it runs.")
    }

    private var loginItems: some View {
        SystemSettingsBlock(
            title: "Login Items", subtitle: loginItemsSubtitle, icons: SystemItems.loginItemsIcons,
            spokenName: "Login Items settings", action: controller.openLoginItemsSettings
        )
        .focusRing(controller.isFocused(.loginItemsSettings))
        .help(
            controller.installMessage
                ?? (controller.canAddLoginItem
                    ? "Add CapyBar to Login Items, so hidden icons stay hidden after a restart"
                    : "Open Login Items settings, where you choose whether CapyBar opens at login"))
    }

    /// What the page is for. CapyBar itself comes up only when it won't open at login, and
    /// not for a copy that can't hide: it is the wrong one to open.
    private var loginItemsSubtitle: String {
        if controller.canAddLoginItem { return "Open CapyBar at login" }
        if controller.canHide && controller.loginItemNeedsApproval { return "Allow CapyBar to open at login" }
        return "Choose which apps open at login"
    }

    private var moreOptions: some View {
        Card {
            ShortcutRow(controller: controller)
                .keyboardFocus(controller.isFocused(.shortcut))
            CardDivider(isHidden: controller.isFocused(.shortcut) || controller.isFocused(.menuBarIcon))
            MenuBarIconRow(selection: $controller.menuBarIcon)
                .keyboardFocus(controller.isFocused(.menuBarIcon))
            CardDivider(isHidden: controller.isFocused(.menuBarIcon) || controller.isFocused(.showsNotRunningApps))
            SwitchRow("Keep apps that aren’t running", isOn: $controller.showsNotRunningApps)
                .keyboardFocus(controller.isFocused(.showsNotRunningApps))
                .help("Keep hidden apps that aren’t running in this panel, greyed out; click one to open it")
        }
    }

    private static func note(on problem: IndicatorHider.Problem) -> String {
        switch problem {
        case .needsFile: "CapyBar lost access to the indicator’s file. Turn on Hide to choose it again."
        case .failed: "Couldn’t hide the access indicator. Turn on Hide to try again."
        case .stillHidden:
            "Couldn’t bring back the access indicator. Turn on its Live Activities in System Settings › "
                + "Privacy & Security › System & App Protection Override."
        case .needsAdministrator: "You need an administrator account to hide the access indicator."
        }
    }

    /// One of `OptionRow.tiles`.
    @ViewBuilder
    private func tile(_ row: CubbyController.OptionRow) -> some View {
        switch row {
        case .hideNewApps:
            OptionTile("Hide new apps", symbol: "eye.slash", isOn: $controller.hideNewApps)
                .help("Hide a newly installed app’s icon the first time it appears")
        case .vpnStatus:
            OptionTile("VPN status", symbol: "checkmark.shield", isOn: $controller.showsVPNStatus)
                .help(
                    """
                    Show each VPN’s status and a shield while any VPN is connected. Click a row to open \
                    its app’s menu when available. CapyBar reads this from macOS; nothing is sent.
                    """)
        case .checksForUpdates:
            // It checks and points to the download, it never installs: hence "check" and a
            // refresh arrow, not a download arrow. It only shows the setting: a newer
            // version is the panel's update row, so a click here always does the same thing.
            OptionTile("Update check", symbol: "arrow.triangle.2.circlepath", isOn: checksForUpdates)
                .help(
                    """
                    Check for a new version once a day: CapyBar downloads a small file from GitHub \
                    with the newest version number. Nothing about you or your apps is sent.
                    """)
        case .accessIndicator, .shortcut, .menuBarIcon, .showsNotRunningApps, .menuBarSettings, .loginItemsSettings:
            EmptyView()
        }
    }

    private var checksForUpdates: Binding<Bool> {
        Binding(
            get: { Updater.shared.checksAutomatically },
            set: { Updater.shared.checksAutomatically = $0 }
        )
    }

    /// A switch alone does not say whether on means shown or hidden, so the column is
    /// named, the way System Settings names its columns.
    private var apps: some View {
        VStack(alignment: .leading, spacing: SettingsMetrics.headerSpacing) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Menu bar icons")
                Spacer()
                if !controller.appEntries.isEmpty || CubbyController.canHideIndicator {
                    // Centred over the switches below.
                    Text("Hide")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: SettingsMetrics.switchWidth)
                        .padding(.trailing, SettingsMetrics.inset)
                        .accessibilityHidden(true)
                }
            }
            Card {
                appList
                if CubbyController.canHideIndicator {
                    IndicatorRow(
                        isHidden: Binding(
                            get: { controller.isIndicatorHidden }, set: { controller.setIndicatorHidden($0) }),
                        problem: controller.indicatorProblem, isFocused: controller.isFocused(.accessIndicator))
                }
            }
            if let problem = controller.indicatorProblem {
                Text(Self.note(on: problem))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, SettingsMetrics.inset)
            }
        }
    }

    @ViewBuilder private var appList: some View {
        if controller.appEntries.isEmpty {
            Text(controller.isScanning ? "Looking for icons…" : "No other icons in the menu bar.")
                .foregroundStyle(.secondary)
                .frame(minHeight: SettingsMetrics.rowHeight)
        } else {
            // A List, not a ScrollView: only List gives native drag-to-reorder on macOS.
            // It does not size to its content, so its height is set from the row count.
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(controller.appEntries.enumerated()), id: \.element.id) { position, entry in
                        AppRow(
                            entry: entry, isHidden: hiddenBinding(for: entry.bundleID),
                            // Like a selected row in a system list, the plate has no
                            // hairline through it above or below.
                            showsSeparator: position > 0 && !isFocusedApp(position)
                                && !isFocusedApp(position - 1),
                            isFocused: isFocusedApp(position))
                    }
                    .onMove(perform: controller.moveApps)
                }
                // The keyboard's row stays in sight in a long list.
                .onChange(of: controller.focusedSettingsRowID) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, SettingsMetrics.rowHeight)
            // A macOS List insets every cell by its table's intercell spacing (8 pt
            // leading, 9 pt trailing) whatever the row insets say. Undone here, so the
            // switches line up with "Hide" and with the card under the list.
            .padding(.leading, -8)
            .padding(.trailing, -9)
            .frame(
                height: min(CGFloat(controller.appEntries.count) * SettingsMetrics.rowHeight, Self.maxListHeight)
            )
        }
    }

    private func isFocusedApp(_ position: Int) -> Bool {
        controller.appEntries.indices.contains(position) && controller.isFocused(controller.appEntries[position])
    }

    private func hiddenBinding(for bundleID: String) -> Binding<Bool> {
        Binding(
            get: { controller.hidden.contains(bundleID) },
            set: { controller.setHidden($0, for: bundleID) }
        )
    }
}

/// The access indicator as an app icon: blue on black in both themes, as its Live Activity.
struct IndicatorIcon: View {
    let size: CGFloat

    /// macOS's own drawing of the indicator, from the agent that shows it.
    private static let symbol: Image = {
        let agent = "/System/Library/PrivateFrameworks/UniversalAccess.framework/Resources/AXVisualSupportAgent.app"
        guard let image = Bundle(path: agent)?.image(forResource: "autonomous-control") else {
            return Image(systemName: "square.stack.3d.up.fill")
        }
        return Image(nsImage: image).renderingMode(.template)
    }()

    var body: some View {
        Self.symbol
            .resizable()
            .scaledToFit()
            .frame(width: size * 0.75, height: size * 0.75)
            // The drawing sits a little high and to the right in its frame.
            .offset(x: -size / 64, y: size / 32)
            .foregroundStyle(.blue)
            .environment(\.colorScheme, .dark)
            .frame(width: size, height: size)
            .background(.black, in: RoundedRectangle(cornerRadius: size / 4, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// macOS's own access indicator, always the last row of the list: it isn't an app, so it
/// can't be dragged and has no icon in the panel.
private struct IndicatorRow: View {
    @Binding var isHidden: Bool
    let problem: IndicatorHider.Problem?
    let isFocused: Bool

    var body: some View {
        SwitchRow("Hide access indicator", hint: "Appears when an app controls your Mac", isOn: $isHidden) {
            // An app icon fills 16 of its 20 points.
            IndicatorIcon(size: 16)
                .frame(width: SettingsMetrics.iconSize, height: SettingsMetrics.iconSize)
                // Under the app icons, past where their drag handles are: this row stays last.
                .padding(.leading, AppRow.handleWidth + AppRow.spacing)
            Text("Access indicator").lineLimit(1).fixedSize()
            if problem != nil {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .keyboardFocus(isFocused)
        .help("Appears when an app controls your Mac. macOS calls it System & App Protection Override.")
        .overlay(alignment: .top) {
            Divider().padding(.leading, AppRow.handleWidth + SettingsMetrics.iconSize + 2 * AppRow.spacing)
        }
    }
}

private struct AppRow: View {
    let entry: CubbyController.AppEntry
    @Binding var isHidden: Bool
    let showsSeparator: Bool
    let isFocused: Bool

    fileprivate static let handleWidth: CGFloat = 12
    fileprivate static let spacing: CGFloat = 8

    var body: some View {
        // The column title "Hide" is only drawn, so the switch names the action itself.
        SwitchRow("Hide \(entry.name)", hint: entry.isRunning ? nil : "Not running", isOn: $isHidden) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: Self.handleWidth)
                .help("Drag to reorder")
            ItemIcon(icon: entry.icon, isRunning: entry.isRunning, size: SettingsMetrics.iconSize)
            Text(entry.name)
                .lineLimit(1)
                .foregroundStyle(entry.isRunning ? .primary : .secondary)
            if !entry.isRunning {
                Text("Not running")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .keyboardFocus(isFocused)
        .help(help)
        // Drawn here rather than by the List, so it starts at the name like in Apple's
        // lists with icons, and moves with its row while dragging.
        .overlay(alignment: .top) {
            if showsSeparator {
                Divider().padding(.leading, Self.handleWidth + SettingsMetrics.iconSize + 2 * Self.spacing)
            }
        }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
    }

    private var help: String {
        guard entry.isRunning else {
            return "Not running. Its icon stays hidden next time it starts; turn off to forget it."
        }
        return isHidden ? "Hidden in CapyBar" : "Shown in the menu bar"
    }
}

/// What the blocks that open System Settings show: macOS's own names and icons.
@MainActor
private enum SystemItems {
    static let title = items.map(\.name).joined(separator: ", ") + "…"
    static let icons = items.compactMap(\.icon)
    /// The page's own icon, drawn by macOS from the page's extension.
    static let loginItemsIcons: [NSImage] = {
        let page = "/System/Library/ExtensionKit/Extensions/LoginItems.appex"
        return FileManager.default.fileExists(atPath: page) ? [NSWorkspace.shared.icon(forFile: page)] : []
    }()

    /// The items people most often look for in Menu Bar settings, with their icons from
    /// the Settings sidebar.
    private static let items: [(name: String, icon: NSImage?)] = [
        ("Wi-Fi", icon("wifi")),
        // A desktop Mac has no Battery item.
        hasBattery ? ("Battery", icon("battery")) : ("Bluetooth", icon("bluetooth")),
        ("Sound", icon("sound")),
    ]

    /// The icon macOS draws for a page of System Settings, or nil if this macOS has no
    /// such type: the block then goes without it.
    private static func icon(_ page: String) -> NSImage? {
        UTType("com.apple.graphic-icon.\(page)").map { NSWorkspace.shared.icon(for: $0) }
    }

    private static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else { return false }
        return sources.contains { source in
            let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any]
            return description?[kIOPSTypeKey] as? String == kIOPSInternalBatteryType
        }
    }
}

/// "GitHub" next to the version: as quiet as the version itself, underlined on hover.
/// Opens in the browser, so CapyBar itself makes no request.
private struct RepositoryLink: View {
    @ViewState private var isHovered = false

    var body: some View {
        Button("GitHub") { NSWorkspace.shared.open(UpdateCheck.repositoryURL) }
            .buttonStyle(.plain)
            .font(.caption2)
            .foregroundStyle(isHovered ? .secondary : .tertiary)
            .underline(isHovered)
            .onHover { isHovered = $0 }
            .help("Open CapyBar on GitHub")
            .accessibilityAddTraits(.isLink)
    }
}

/// A "?" that lists what the keyboard and the right-click menu can do. Help lives here,
/// out of the way, instead of hints in the panel itself.
private struct TipsButton: View {
    let hotkey: KeyCombo?
    @ViewState private var isShown = false

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Image(systemName: "questionmark.circle")
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .focusable(false)
        .help("Help")
        .accessibilityLabel("Help")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                group("Keys") {
                    if let hotkey { tip(hotkey.displayString, "Open CapyBar") }
                    tip("Type or ⌘F", "Search")
                    tip("← → ↑ ↓", "Move around the panel")
                    tip("Return", "Open an icon’s menu")
                    tip("Esc", "Clear search / Close")
                }
                group("Right-click") {
                    tip("An app icon", "Same as in the menu bar")
                    tip("The CapyBar icon", "Show All Icons and more")
                }
                VStack(alignment: .leading, spacing: 4) {
                    note("Return or Space presses. Tab finishes the name you’re typing, then jumps to the next part.")
                    if hotkey == nil {
                        note("Set a keyboard shortcut in settings to open CapyBar from any app.")
                    }
                }
            }
            .font(.callout)
            .padding(12)
            .frame(width: 300, alignment: .leading)
        }
    }

    /// A heading and its own grid, so each group sizes its key column to its own keys
    /// and everything starts at the same left edge.
    private func group(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                rows()
            }
        }
    }

    private func tip(_ keys: String, _ text: String) -> some View {
        GridRow {
            Text(keys)
                .foregroundStyle(.secondary)
            Text(text)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The global shortcut, recorded in place like in System Settings: click the keys,
/// press new ones. Escape cancels, Delete removes it.
private struct ShortcutRow: View {
    let controller: CubbyController
    @ViewState private var monitor: Any?
    @ViewState private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("Keyboard shortcut")
                Spacer(minLength: 8)
                keys
            }
            .frame(minHeight: SettingsMetrics.rowHeight)
            if let problem = controller.hotkeyProblem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help("Opens CapyBar from any app. Click on the right, then press the keys.")
        .onChange(of: controller.isRecordingHotkey) { _, isRecording in
            isRecording ? startRecording() : stopRecording()
        }
        .onDisappear {
            // Settings close together with the panel, possibly before onChange runs:
            // never leave the monitor swallowing keys.
            stopRecording()
            controller.isRecordingHotkey = false
        }
    }

    private var keys: some View {
        HStack(spacing: 4) {
            // Before the keys, so they stay at the right edge when it comes up.
            if controller.hotkey != nil, !controller.isRecordingHotkey {
                Button {
                    controller.setHotkey(nil)
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.borderless)
                .help("Remove shortcut")
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityHidden(true)
            }
            Text(title)
                .foregroundStyle(controller.hotkey == nil || controller.isRecordingHotkey ? .secondary : .primary)
                .lineLimit(1)
        }
        .valuePlate(isHovered: isHovered, isActive: controller.isRecordingHotkey)
        .onHover { isHovered = $0 }
        .onTapGesture { controller.isRecordingHotkey.toggle() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Keyboard shortcut")
        .accessibilityValue(title)
        .accessibilityAddTraits(.isButton)
        .accessibilityActions {
            if controller.hotkey != nil {
                Button("Remove shortcut") { controller.setHotkey(nil) }
            }
        }
    }

    private var title: String {
        if controller.isRecordingHotkey { return "Press keys…" }
        return controller.hotkey?.displayString ?? "Record"
    }

    private func startRecording() {
        controller.takeKeyboard?()
        stopRecording()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            switch event.keyCode {
            case KeyCombo.KeyCode.escape where flags.isEmpty:
                controller.isRecordingHotkey = false
            case KeyCombo.KeyCode.delete where flags.isEmpty, KeyCombo.KeyCode.forwardDelete where flags.isEmpty:
                controller.setHotkey(nil)
            default:
                // A plain letter would fire while typing anywhere: wait for a real shortcut.
                guard let combo = KeyCombo(event: event) else {
                    NSSound.beep()
                    return nil
                }
                controller.setHotkey(combo)
            }
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// CapyBar's own icon in the menu bar. It is picked once, so the row shows only the one in
/// use and a menu holds the rest.
private struct MenuBarIconRow: View {
    @Binding var selection: MenuBarIcon
    @ViewState private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text("CapyBar icon")
            Spacer(minLength: 8)
            Menu {
                Picker("CapyBar icon", selection: $selection) {
                    ForEach(MenuBarIcon.allCases, id: \.self) { icon in
                        Label {
                            Text(icon.name)
                        } icon: {
                            Image(nsImage: icon.image())
                        }
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack(spacing: 4) {
                    Image(nsImage: selection.image())
                        .resizable()
                        .scaledToFit()
                        // Smaller than in the menu bar, for room inside the plate.
                        .frame(height: 14)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .valuePlate(isHovered: isHovered)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { isHovered = $0 }
            .focusable(false)
            .accessibilityLabel("CapyBar icon")
            .accessibilityValue(selection.name)
        }
        .frame(minHeight: SettingsMetrics.rowHeight)
        .help("The icon CapyBar shows in the menu bar")
    }
}

/// A rounded box like the grouped forms in System Settings.
private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(.horizontal, SettingsMetrics.inset)
        .background(
            Color.primary.opacity(SettingsMetrics.cardFill),
            in: RoundedRectangle(cornerRadius: SettingsMetrics.cornerRadius))
    }
}

/// A switch drawn as a tile, like a module of Control Center on the Mac: a circle filled
/// while it is on with its state beside it, and its name under them, all from the left.
private struct OptionTile: View {
    let name: String
    let symbol: String
    @Binding var isOn: Bool

    private static let circle: CGFloat = 26
    /// A line of text keeps room under its glyphs, so the bottom inset is a point less
    /// than the top one for the two to look the same.
    private static let bottomInset = SettingsMetrics.inset - 1
    /// How far a caption may shrink before it is cut, in a narrow panel.
    private static let minimumScale: CGFloat = 0.85

    init(_ name: String, symbol: String, isOn: Binding<Bool>) {
        self.name = name
        self.symbol = symbol
        _isOn = isOn
    }

    private var state: String { isOn ? "On" : "Off" }

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isOn ? Color.white : Color.primary)
                        .frame(width: Self.circle, height: Self.circle)
                        .background(isOn ? Color.accentColor : Color.primary.opacity(0.08), in: Circle())
                    Text(state)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(Self.minimumScale)
                }
                Text(name)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.minimumScale)
            }
            .padding(.horizontal, SettingsMetrics.inset)
            .padding(.top, SettingsMetrics.inset)
            .padding(.bottom, Self.bottomInset)
        }
        .buttonStyle(TileButtonStyle())
        .focusable(false)
        // Labelled on the button itself: `.accessibilityElement(children: .ignore)` would
        // put a new element in its place that VoiceOver cannot press.
        .accessibilityLabel(name)
        .accessibilityValue(state)
        .accessibilityAddTraits(.isToggle)
    }
}

/// The look of a tile: its label on a grey rounded shape as wide as it may grow, a shade
/// darker under the pointer so it reads as something to click, and dimmed while the
/// mouse is down on it, as a system button does.
private struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Tile(configuration: configuration)
    }

    private struct Tile: View {
        let configuration: Configuration
        @ViewState private var isHovered = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: SettingsMetrics.cornerRadius)
            let fill = SettingsMetrics.cardFill + (isHovered ? SettingsMetrics.hoverFill : 0)
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(fill), in: shape)
                .contentShape(shape)
                .onHover { isHovered = $0 }
                .opacity(configuration.isPressed ? 0.6 : 1)
        }
    }
}

/// Spacing on a 4 pt grid, after the panels Apple opens from the menu bar (Wi-Fi,
/// Bluetooth): titles, card content and the footer all start at the same inset.
private enum SettingsMetrics {
    /// From a card's edge to its content; titles and the footer line up with it.
    static let inset: CGFloat = 8
    static let rowHeight: CGFloat = 28
    static let iconSize: CGFloat = 20
    /// A mini switch's frame, measured on macOS 27.
    static let switchWidth: CGFloat = 36
    /// The plate behind a row's value (`valuePlate`).
    static let plateHeight: CGFloat = 22
    static let plateInset: CGFloat = 5
    /// Between a section title and its card.
    static let headerSpacing: CGFloat = 6
    /// Between sections, and above the footer.
    static let sectionSpacing: CGFloat = 14
    /// Between the option tiles.
    static let tileSpacing: CGFloat = 6
    /// Cards and tiles alike, so the two shapes side by side line up.
    static let cornerRadius: CGFloat = 8
    /// The grey of cards and tiles, as an opacity of the text colour.
    static let cardFill = 0.05
    /// Added to it under the pointer: enough to see at a glance on both themes.
    static let hoverFill = 0.07
}

/// A section title above a card, small, bold and grey like in the Wi-Fi and Bluetooth
/// menus: a panel under the menu bar, not a Settings window.
private struct SectionHeader: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, SettingsMetrics.inset)
            .accessibilityAddTraits(.isHeader)
    }
}

/// What the icon before leaves of an icon in the stack: all but its body, 16 of its 20
/// points, and a thin gap around it.
private struct BesideIcon: Shape {
    let step: CGFloat

    func path(in rect: CGRect) -> Path {
        let before = rect.offsetBy(dx: -step, dy: 0).insetBy(dx: 0.5, dy: 0.5)
        return Path(rect).subtracting(Path(roundedRect: before, cornerRadius: 5, style: .continuous))
    }
}

/// A block of its own that opens a page of System Settings: macOS's icons for it, its
/// name with a line under it, and an arrow that says it leaves CapyBar. Opening System
/// Settings makes no request.
private struct SystemSettingsBlock: View {
    let title: String
    let subtitle: String
    let icons: [NSImage]
    /// Names the page for VoiceOver, which the title alone may not.
    let spokenName: String
    let action: () -> Void
    @ViewState private var isHovered = false

    /// From one icon to the next, which goes under it.
    private static let step: CGFloat = 12

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                HStack(spacing: Self.step - SettingsMetrics.iconSize) {
                    ForEach(Array(icons.enumerated()), id: \.offset) { index, icon in
                        ItemIcon(icon: icon, size: SettingsMetrics.iconSize)
                            // Nothing lies over the first: the cut falls beside it.
                            .mask(BesideIcon(step: index == 0 ? SettingsMetrics.iconSize : Self.step))
                            .zIndex(Double(-index))
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right")
                    .font(.caption)
                    .foregroundStyle(isHovered ? .primary : .secondary)
            }
            .padding(.horizontal, SettingsMetrics.inset)
            .padding(.vertical, 6)
        }
        .buttonStyle(TileButtonStyle())
        .focusable(false)
        .onHover { isHovered = $0 }
        .accessibilityLabel(spokenName)
        // Voice Control also takes the name on screen.
        .accessibilityInputLabels([title, spokenName])
        .accessibilityValue(subtitle)
        .accessibilityAddTraits(.isLink)
    }
}

extension View {
    /// The keyboard's ring around a tile: 3 pt outside the shape, its corners
    /// following the shape's.
    func focusRing(_ isShown: Bool) -> some View {
        overlay {
            if isShown {
                RoundedRectangle(cornerRadius: SettingsMetrics.cornerRadius + 3)
                    .strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 2)
                    .padding(-3)
                    .allowsHitTesting(false)
            }
        }
    }

    /// A row's value that can be clicked: plain, with a grey plate only under the pointer,
    /// and outlined while it waits for keys (`isActive`). The plate, not the value, lines up
    /// with the switches, so it keeps clear of the card's edge.
    fileprivate func valuePlate(isHovered: Bool, isActive: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        return padding(.horizontal, SettingsMetrics.plateInset)
            .frame(minHeight: SettingsMetrics.plateHeight)
            .background(Color.primary.opacity(isHovered ? SettingsMetrics.hoverFill : 0), in: shape)
            .overlay { shape.strokeBorder(isActive ? Color.accentColor : .clear) }
            .contentShape(shape)
    }

    /// The settings row the keyboard chose: the accent plate of a selected icon,
    /// 2 pt inside the card on every side, its corners following the card's.
    func keyboardFocus(_ isFocused: Bool) -> some View {
        background {
            if isFocused {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.accentColor.opacity(0.3))
                    .padding(.horizontal, 2 - SettingsMetrics.inset)
                    .padding(.vertical, 2)
            }
        }
    }
}

/// Hairline between rows of one card.
/// Hidden (but keeping its place) next to the keyboard's row, as in a system list.
private struct CardDivider: View {
    var isHidden = false

    var body: some View {
        Divider().opacity(isHidden ? 0 : 1)
    }
}

/// Label on the left, switch pinned to the right edge, so every switch lines up.
/// `name` is what VoiceOver reads for the switch, `hint` after a pause; the label beside
/// it is only drawn.
private struct SwitchRow<Label: View>: View {
    let name: String
    var hint: String?
    @Binding var isOn: Bool
    @ViewBuilder var label: Label

    init(_ name: String, hint: String? = nil, isOn: Binding<Bool>, @ViewBuilder label: () -> Label) {
        self.name = name
        self.hint = hint
        _isOn = isOn
        self.label = label()
    }

    var body: some View {
        HStack(spacing: 8) {
            label.accessibilityHidden(true)
            Spacer(minLength: 8)
            // The section's controlSize does not reach a switch, and a full-size one is
            // taller than the 20 pt app icon beside it.
            Toggle(name, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
                .accessibilityHint(hint ?? "")
        }
        .frame(minHeight: SettingsMetrics.rowHeight)
    }
}

extension SwitchRow where Label == Text {
    /// A row whose label is just its name.
    init(_ name: String, isOn: Binding<Bool>) {
        self.init(name, isOn: isOn) { Text(name) }
    }
}
