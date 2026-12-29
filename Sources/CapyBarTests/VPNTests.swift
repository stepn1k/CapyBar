import CapyBarCore
import Foundation

/// `NetworkWatch.snapshot` against a fake dynamic store.
@MainActor
private func networkSnapshotTests() {
    func service(_ type: String, subType: String? = nil, name: String? = nil) -> [String: [String: Any]] {
        var interface: [String: Any] = ["Type": type]
        interface["SubType"] = subType
        var setup: [String: Any] = [:]
        setup["UserDefinedName"] = name
        return ["": setup, "/Interface": interface]
    }
    var store: [String: [String: Any]] = [
        "State:/Network/Global/IPv4": ["PrimaryInterface": "utun4"],
        "State:/Network/Interface/en0/IPv4": ["Addresses": ["192.168.1.5"]],
        "State:/Network/Interface/utun4/IPv4": ["Addresses": ["10.5.153.254"]],
        "State:/Network/Interface/utun0/IPv4": [:],
        "Setup:/Network/Global/IPv4": ["ServiceOrder": ["ETH", "L2TP", "APP", "IKE"]],
    ]
    let services: [String: [String: [String: Any]]] = [
        "ETH": service("Ethernet", name: "Ethernet"),
        "IKE": service("IPSec", name: "Office IKEv2"),
        "L2TP": service("PPP", subType: "L2TP", name: "Old L2TP"),
        "PPTP": service("PPP", subType: "PPTP", name: "Older PPTP"),
        "PPPOE": service("PPP", subType: "PPPoE", name: "DSL"),
        "APP": service("VPN", name: "Toggle VPN"),
        "ZZZ": service("VPN"),
        "AAA": service("VPN", name: "Unordered"),
        "OFF": service("VPN", name: "Disabled"),
    ]
    for (id, entities) in services {
        for (suffix, value) in entities { store["Setup:/Network/Service/\(id)\(suffix)"] = value }
    }
    store["Setup:/Network/Service/APP/VPN"] = ["NEProviderBundleIdentifier": "toggle.vpn.extension-tunnel"]
    store["Setup:/Network/Service/OFF"]?["__INACTIVE__"] = 1

    // Every key the snapshot reads must be one the watch is notified about.
    var read: Set<String> = []
    func snapshotFromStore() -> NetworkSnapshot {
        NetworkWatch.snapshot(
            value: { key in
                read.insert(key)
                return store[key]
            },
            keys: { pattern in
                guard let regex = try? Regex(pattern) else { return [] }
                let found = store.keys.filter { $0.wholeMatch(of: regex) != nil }
                read.formUnion(found)
                return found
            },
            isConnected: { $0 == "APP" })
    }
    let snapshot = snapshotFromStore()

    check(snapshot.primaryInterface == "utun4", "the default route's interface is read")
    check(
        snapshot.ipv4 == ["en0": ["192.168.1.5"], "utun4": ["10.5.153.254"], "utun0": []],
        "each interface's IPv4 addresses are read, none for one without")
    check(
        snapshot.services.map(\.name) == ["Old L2TP", "Toggle VPN", "Office IKEv2", "Unordered", "Older PPTP", "VPN"],
        "VPN services only, in System Settings order, then the rest by ID; inactive ones skipped")
    check(
        snapshot.services.first { $0.name == "Toggle VPN" }
            == VPNService(
                id: "APP", name: "Toggle VPN", providerBundleID: "toggle.vpn.extension-tunnel", isConnected: true),
        "a VPN app's service has its extension and connection state")
    check(
        snapshot.services.filter(\.isConnected).count == 1 && snapshot.services.allSatisfy { $0.name != "DSL" },
        "only the connected service is connected; PPPoE is not a VPN")
    check(
        NetworkWatch.snapshot(value: { _ in nil }, keys: { _ in [] }, isConnected: { _ in true }) == NetworkSnapshot(),
        "an empty store gives an empty snapshot")

    let ciscoKey = "State:/Network/Service/com.cisco.anyconnect/IPv4"
    store[ciscoKey] = ["InterfaceName": "utun6", "Addresses": ["10.0.0.9"]]
    let rows = VPNStatus.evaluate(snapshotFromStore()) { $0 == "com.cisco.secureclient.gui" || $0 == "toggle.vpn" }
    check(
        rows.filter(\.isConnected).map(\.name) == ["Toggle VPN", "Cisco Secure Client"]
            && rows.first { $0.name == "Cisco Secure Client" }?.appBundleID == "com.cisco.secureclient.gui",
        "a state-only Cisco tunnel appears alongside an active profile and opens its own app")
    store["State:/Network/Service/APP/IPv4"] = store[ciscoKey]
    check(snapshotFromStore() == snapshot, "a tunnel already represented by a profile appears once")
    store["State:/Network/Service/APP/IPv4"] = nil
    store["State:/Network/Service/IKE/IPv4"] = store[ciscoKey]
    let active = VPNStatus.evaluate(snapshotFromStore()) { _ in false }.filter(\.isConnected)
    check(
        active.map(\.id) == ["APP", "com.cisco.anyconnect"] && active.last?.appBundleID == nil,
        "a disconnected profile's stale interface doesn't hide Cisco, even without its app")
    store["State:/Network/Service/IKE/IPv4"] = nil
    store[ciscoKey] = ["InterfaceName": "en0", "Addresses": ["10.0.0.9"]]
    check(snapshotFromStore() == snapshot, "a physical interface isn't a Cisco tunnel")
    store[ciscoKey] = ["InterfaceName": "utun6", "Addresses": ["169.254.1.1"]]
    check(snapshotFromStore() == snapshot, "a link-local address alone doesn't count")
    store[ciscoKey] = nil
    check(snapshotFromStore() == snapshot, "the Cisco row goes away when its state goes away")

    let watched = NetworkWatch.patterns.compactMap { try? Regex($0) }
    let unwatched = read.filter { key in !watched.contains { key.wholeMatch(of: $0) != nil } }
    check(
        watched.count == NetworkWatch.patterns.count && !read.isEmpty && unwatched.isEmpty,
        "every key the snapshot reads is watched (unwatched: \(unwatched.sorted()))")
}

@MainActor
func vpnTests() {
    section("VPN status")
    let installed: Set<String> = ["toggle.vpn", "com.wireguard.macos"]
    let isApp = { installed.contains($0) }
    func evaluate(_ network: NetworkSnapshot) -> [VPNStatus] { VPNStatus.evaluate(network, isApp: isApp) }

    let toggle = VPNService(
        id: "APP", name: "Toggle VPN", providerBundleID: "toggle.vpn.extension-tunnel", isConnected: false)
    var toggleOn = toggle
    toggleOn.isConnected = true
    let wifi = NetworkSnapshot(primaryInterface: "en0", ipv4: ["en0": ["192.168.1.5"]])

    check(evaluate(wifi).isEmpty, "no VPN set up and no tunnel: nothing to show")

    // macOS keeps idle utuns with link-local IPv6 only; they must not count.
    var idle = wifi
    idle.ipv4["utun0"] = []
    idle.ipv4["utun1"] = ["169.254.3.4"]
    check(evaluate(idle).isEmpty, "idle system tunnels are not a VPN")

    var off = wifi
    off.services = [toggle]
    let offRow = VPNStatus(id: "APP", isConnected: false, name: "Toggle VPN", appBundleID: "toggle.vpn")
    check(evaluate(off) == [offRow], "a VPN set up but off is shown as off, with its app")

    var on = off
    on.services = [toggleOn]
    on.primaryInterface = "utun4"
    on.ipv4["utun4"] = ["10.5.153.254"]
    var onRow = offRow
    onRow.isConnected = true
    check(evaluate(on) == [onRow], "a connected VPN appears once with its name and app")

    var reportedOnly = off
    reportedOnly.services = [toggleOn]
    check(
        evaluate(reportedOnly) == [onRow],
        "connected as System Settings says, even before a tunnel shows")

    var split = wifi
    split.ipv4["utun3"] = ["100.64.0.7"]
    let unnamed = VPNStatus(id: "unnamed", isConnected: true, name: VPNStatus.unnamed)
    check(
        evaluate(split) == [unnamed],
        "a tunnel with a real address is a VPN, also when it isn't the default route")

    var full = wifi
    full.primaryInterface = "ppp0"
    check(evaluate(full) == [unnamed], "a tunnel carrying the default route is a VPN")

    var tunnelAndOff = split
    tunnelAndOff.services = [toggle]
    check(
        evaluate(tunnelAndOff) == [unnamed, offRow],
        "a tunnel nobody set up still leaves disconnected VPNs in the panel")

    let builtIn = VPNService(id: "IKE", name: "Office", isConnected: false)
    let office = VPNStatus(id: "IKE", isConnected: false, name: "Office")
    var two = wifi
    two.services = [builtIn, toggle]
    check(
        evaluate(two) == [office, offRow], "with every VPN off, both stay in System Settings order")
    two.services = [builtIn]
    check(
        evaluate(two) == [office], "a built-in VPN has no app to open")

    let missing = VPNService(id: "GONE", name: "Gone", providerBundleID: "com.deleted.app.tunnel", isConnected: false)
    var deleted = wifi
    deleted.services = [missing]
    check(evaluate(deleted) == [VPNStatus(id: "GONE", isConnected: false, name: "Gone")], "a deleted app can't open")

    let work = VPNService(id: "WORK", name: "Work", providerBundleID: "com.unknown.vpn.tunnel", isConnected: true)
    let workRow = VPNStatus(id: "WORK", isConnected: true, name: "Work")
    var both = wifi
    both.services = [builtIn, work, toggleOn]
    check(
        evaluate(both) == [workRow, onRow, office], "both connected VPNs come before disconnected profiles")
    both.services = [work]
    check(
        evaluate(both) == [workRow],
        "a connected VPN whose app isn't installed is shown without an app")

    for interface in ["wg0", "tap1", "ipsec0"] {
        var tunnel = wifi
        tunnel.ipv4[interface] = ["10.0.0.2"]
        check(evaluate(tunnel) == [unnamed], "a \(interface) tunnel with an address is a VPN")
    }
    var loopback = wifi
    loopback.ipv4["utun2"] = ["127.0.0.1"]
    check(evaluate(loopback).isEmpty, "a tunnel with a loopback address only is not a VPN")
    var bridge = wifi
    bridge.ipv4["bridge100"] = ["192.168.64.1"]
    check(evaluate(bridge).isEmpty, "a virtual machine's bridge is not a VPN")

    section("VPN services from System Configuration")
    networkSnapshotTests()

    section("VPN app lookup")
    check(
        VPNStatus.appBundleID(forProvider: "toggle.vpn.extension-tunnel", isApp: isApp) == "toggle.vpn",
        "the extension's app is found by its bundle ID")
    check(
        VPNStatus.appBundleID(forProvider: "com.wireguard.macos.network-extension", isApp: isApp)
            == "com.wireguard.macos", "a longer extension ID finds its app")
    check(
        VPNStatus.appBundleID(forProvider: "com.wireguard.macos.a.b.c", isApp: isApp) == "com.wireguard.macos",
        "nested extension IDs find their app")
    check(VPNStatus.appBundleID(forProvider: "toggle.vpn", isApp: isApp) == nil, "an ID is not its own app")
    check(
        VPNStatus.appBundleID(forProvider: "com.x", isApp: { $0 == "com" }) == nil,
        "a single part is never an app")
    check(
        VPNStatus.appBundleID(forProvider: "toggle..vpn.x", isApp: { _ in true }) == nil,
        "malformed IDs are rejected")
    check(VPNStatus.appBundleID(forProvider: "", isApp: { _ in true }) == nil, "an empty ID has no app")

    section("VPN preference")
    withTestDefaults { defaults, prefs in
        check(prefs.showsVPNStatus, "VPN status is on by default (it shows nothing without a VPN)")
        prefs.showsVPNStatus = false
        check(!Preferences(defaults: defaults).showsVPNStatus, "turning VPN status off is remembered")
    }
}
