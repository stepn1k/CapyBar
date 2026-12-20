import CapyBarCore
import Foundation

@MainActor
func allowlistTests() {
    section("Allowlist.switchedOff (Allow in the Menu Bar)")
    do {
        let own = "app.capybar.CapyBar"
        check(
            Allowlist.switchedOff(hidden: ["a", "b"], revealed: [], ownBundleID: own) == ["a", "b"],
            "every hidden app is switched off, running or not")
        check(
            Allowlist.switchedOff(hidden: ["a", "b"], revealed: ["b"], ownBundleID: own) == ["a"],
            "a revealed app is switched back on")
        check(
            Allowlist.switchedOff(hidden: ["a", own, "com.apple.Siri"], revealed: [], ownBundleID: own) == ["a"],
            "never CapyBar itself, never Apple's own processes")
        check(Allowlist.switchedOff(hidden: [], revealed: [], ownBundleID: own).isEmpty, "nothing hidden: nothing off")
    }

    let own = "app.capybar.CapyBar"

    section("Allowlist.shouldAutoHide")
    check(
        Allowlist.shouldAutoHide(bundleID: "com.example.new", known: [], hideNewApps: true, ownBundleID: own),
        "new third-party app is a candidate")
    check(
        !Allowlist.shouldAutoHide(bundleID: "com.example.new", known: [], hideNewApps: false, ownBundleID: own),
        "setting off: nothing auto-hidden")
    check(
        !Allowlist.shouldAutoHide(
            bundleID: "com.example.old", known: ["com.example.old"], hideNewApps: true, ownBundleID: own),
        "known app is not auto-hidden again")
    check(
        !Allowlist.shouldAutoHide(
            bundleID: "com.apple.TextInputMenuAgent", known: [], hideNewApps: true, ownBundleID: own),
        "Apple agents stay visible")
    check(
        !Allowlist.shouldAutoHide(bundleID: own, known: [], hideNewApps: true, ownBundleID: own),
        "own app is never auto-hidden")

    section("Allowlist.needsUnscannedEntry")
    func unscanned(
        _ id: String, scanned: Set<String> = [], hidden: Set<String> = ["a"], iconless: Set<String> = []
    )
        -> Bool
    {
        Allowlist.needsUnscannedEntry(
            bundleID: id, scanned: scanned, hidden: hidden, iconless: iconless, ownBundleID: own)
    }
    check(unscanned("a"), "hidden running app the scan missed gets an entry")
    check(!unscanned("a", scanned: ["a"]), "an app the scan found is listed by its icons instead")
    check(!unscanned("b"), "an app that is not hidden gets none")
    check(!unscanned("a", iconless: ["a"]), "an app known to have no icon gets none")
    check(!unscanned(own, hidden: [own]), "own app never gets one")
    check(!unscanned("com.apple.Siri", hidden: ["com.apple.Siri"]), "Apple agents never get one")
    let docker = ["com.docker.docker": "com.docker.docker", "com.electron.dockerdesktop": "com.docker.docker"]
    func dockerNeeds(_ id: String, scanned: Set<String>) -> Bool {
        Allowlist.needsUnscannedEntry(
            bundleID: id, scanned: scanned, hidden: Set(docker.keys), iconless: [], ownBundleID: own, rows: docker)
    }
    check(
        !dockerNeeds("com.docker.docker", scanned: ["com.electron.dockerdesktop"]),
        "an app whose helper's icon was found gets no extra entry")
    check(
        !dockerNeeds("com.electron.dockerdesktop", scanned: ["com.docker.docker"]),
        "nor a helper whose app's icon was found")
    check(dockerNeeds("com.docker.docker", scanned: []), "with no icon found in the row, it still gets one")
    check(
        dockerNeeds("com.docker.docker", scanned: ["com.other"]),
        "an icon of another row doesn't count")

    section("Allowlist.appRanks")
    let rows = ["outer": "outer", "helper": "outer", "second": "outer", "other": "other"]
    let old = Allowlist.appRanks(order: ["helper", "other", "second"], rows: rows)
    check(old["outer"] == 0 && old["helper"] == 0 && old["second"] == 0, "0.10 order uses the first helper")
    check(old["other"] == 1, "an unrelated app keeps its rank")
    let moved = Allowlist.appRanks(order: ["helper", "other", "outer"], rows: rows)
    check(moved["outer"] == 2 && moved["helper"] == 2 && moved["second"] == 2, "a saved row wins over old helpers")
    let current = Allowlist.appRanks(order: ["outer", "other"], rows: rows)
    check(current["helper"] == 0 && current["second"] == 0, "moving a row moves every one of its icons")
    check(Allowlist.appRanks(order: ["helper"], rows: [:]) == ["helper": 0], "no list keeps the original order")

    section("Allowlist.isAppleProcess")
    check(Allowlist.isAppleProcess("com.apple.MenuBarAgent"), "MenuBarAgent is Apple's")
    check(Allowlist.isAppleProcess("com.apple.TextInputMenuAgent"), "the input menu agent is Apple's")
    check(!Allowlist.isAppleProcess("com.google.Chrome"), "a third-party app is not")
    check(!Allowlist.isAppleProcess("com.applepie.app"), "a look-alike prefix is not")
}

@MainActor
func missingIconTests() {
    section("Allowlist.missingIcon")
    check(
        Allowlist.missingIcon(isDockApp: true, hasSlot: nil, unlisted: true) == .notFound,
        "an agent timeout cannot rule out an icon")
    check(
        Allowlist.missingIcon(isDockApp: true, hasSlot: false, unlisted: false) == .notFound,
        "a listed app with a stalled switch remains reachable")
    check(
        Allowlist.missingIcon(isDockApp: true, hasSlot: true, unlisted: false) == .folded,
        "a Dock app folded behind the arrow keeps its place in the cubby")
    check(
        Allowlist.missingIcon(isDockApp: false, hasSlot: true, unlisted: false) == .folded,
        "a menu bar app folded behind the arrow is reported as lack of room")
    check(
        Allowlist.missingIcon(isDockApp: true, hasSlot: false, unlisted: true) == .none,
        "a Dock app with no place in the bar has no icon")
    check(
        Allowlist.missingIcon(isDockApp: false, hasSlot: false, unlisted: true) == .notFound,
        "a menu bar app with no place was more likely slow, it stays")
}
