import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {

    private let controller = CubbyController()
    private var statusItem: StatusItemController?
    private var signalSources: [any DispatchSourceSignal] = []
    private var terminatedBySignal = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        quitOnSignals()
        // Opened straight from Downloads: CapyBar can hide nothing from there, so it
        // moves itself into Applications and starts again from there, no questions asked.
        var moveFailure: String?
        if AppMover.isDownloadedCopy(bundleID: controller.ownID) {
            guard let failure = AppMover.moveAndRelaunch(bundleID: controller.ownID) else {
                NSApp.terminate(nil)
                return
            }
            moveFailure = failure.message
        }
        statusItem = StatusItemController(controller: controller)
        controller.start()
        if let moveFailure { controller.reportMoveFailure(moveFailure) }
        // Off unless the user turned on automatic checks. Not right at launch, so a
        // login-time start does not race the network coming up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { Updater.shared.checkIfDue() }
        // Show where CapyBar lives and what to do first, also after an update that needs
        // the menu bar list before it can hide again. A moment later, so the status item
        // has its place in the menu bar to anchor the panel to.
        if controller.isFirstRun || controller.needsListSetup {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.statusItem?.showPanel()
            }
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        statusItem?.finishPanelActivation()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    /// Every switch CapyBar turned off goes back on before it quits, also at logout,
    /// restart and shutdown. If some stay off (CapyBar lost access to the list), a Quit the
    /// user chose says so; one macOS or a signal asked for is only logged. A Quit the user
    /// chose also waits about 1.5 s to see the icons come back: MenuBarAgent can stop
    /// applying the list, and then only restarting it (the user's click) brings them back.
    /// Without that check the record stays, so the next launch looks again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let complete = controller.prepareToQuit()
        guard !controller.isPoweringOff, !terminatedBySignal else { return .terminateNow }
        guard complete else {
            NSApp.activate()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Some icons stay hidden"
            alert.informativeText =
                "CapyBar couldn’t switch them back on. Switch them on in System Settings › Menu Bar, "
                + "or open CapyBar while holding Option."
            if controller.hasOutstandingLoans {
                alert.messageText = "Some menu bar switches couldn’t be restored"
                alert.informativeText = "An icon shown temporarily may still be on. Check System Settings › Menu Bar."
            }
            alert.addButton(withTitle: "Open Menu Bar Settings")
            alert.addButton(withTitle: "Quit")
            if alert.runModal() == .alertFirstButtonReturn { controller.openMenuBarSettings() }
            return .terminateNow
        }
        let running = controller.iconsToCheck
        guard !running.isEmpty else { return .terminateNow }
        Task { @MainActor [controller] in
            let notBack = await controller.iconsNotBack(running)
            if !notBack.isEmpty {
                NSApp.activate()
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Some icons didn’t come back"
                let names = ListFormatter.localizedString(byJoining: notBack.map(CubbyController.appName).sorted())
                alert.informativeText =
                    "The menu bar stopped updating, so \(names) stay hidden. Restarting the menu bar brings "
                    + "them back; it blinks once."
                alert.addButton(withTitle: "Restart Menu Bar")
                alert.addButton(withTitle: "Quit")
                if alert.runModal() == .alertFirstButtonReturn { controller.restartMenuBarBeforeQuitting() }
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        controller.stop()
    }

    /// `killall CapyBar`, `kill`, Homebrew's `uninstall quit:` and a closed Terminal end
    /// CapyBar with a signal: it quits the usual way, so the switches go back on. A force
    /// quit or a crash can't be caught; the next launch puts things right.
    private func quitOnSignals() {
        signalSources = [SIGTERM, SIGINT, SIGHUP].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.terminatedBySignal = true
                    NSApp.terminate(nil)
                }
            }
            source.resume()
            return source
        }
    }

    private func showSettings() {
        statusItem?.showPanel(withSettings: true)
    }
}
