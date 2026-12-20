import CapyBarCore

@MainActor
func shownRowsTests() {
    section("Settings rows last for one opening of the panel")
    var rows = ShownRows()
    rows.update(from: ["app", "helper", "other"], to: ["other"])
    rows.update(from: ["other"], to: [])
    check(rows.contains("app") && rows.contains("helper"), "a shared row stays without any scan or switch confirmation")
    rows.update(from: [], to: ["app", "helper"])
    check(!rows.contains("app") && rows.contains("other"), "hiding again only removes that group")
    rows.panelClosed()
    check(!rows.contains("other"), "closing the panel ends the wait even if no icon ever appeared")
}
