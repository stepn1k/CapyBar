import Foundation

/// A VPN set up in System Settings, as SystemConfiguration describes it.
package struct VPNService: Equatable, Sendable {
    static let ciscoID = "com.cisco.anyconnect"
    package let id: String
    package var name: String
    /// The Network Extension that runs it, for VPN apps; nil for VPNs built into macOS.
    package var providerBundleID: String?
    package var isConnected: Bool

    package init(id: String, name: String, providerBundleID: String? = nil, isConnected: Bool) {
        self.id = id
        self.name = name
        self.providerBundleID = providerBundleID
        self.isConnected = isConnected
    }
}

/// What the network looks like right now. Read from the System Configuration dynamic
/// store by `NetworkWatch`; built by hand in tests.
package struct NetworkSnapshot: Equatable, Sendable {
    /// The interface that carries the default route.
    package var primaryInterface: String?
    /// Interface name to its IPv4 addresses.
    package var ipv4: [String: [String]]
    package var services: [VPNService]

    package init(primaryInterface: String? = nil, ipv4: [String: [String]] = [:], services: [VPNService] = []) {
        self.primaryInterface = primaryInterface
        self.ipv4 = ipv4
        self.services = services
    }
}

/// One row per service. Profiles can share a name and even the same app.
package struct VPNStatus: Identifiable, Equatable, Sendable {
    package let id: String
    package var isConnected: Bool
    package var name: String
    /// The installed app whose menu bar icon controls this VPN, when one is known.
    package var appBundleID: String?

    package init(id: String, isConnected: Bool, name: String, appBundleID: String? = nil) {
        self.id = id
        self.isConnected = isConnected
        self.name = name
        self.appBundleID = appBundleID
    }

    /// The name used for a tunnel that no VPN in System Settings owns.
    package static let unnamed = "VPN"

    private static let tunnelPrefixes = ["utun", "ipsec", "ppp", "tun", "tap", "wg"]

    /// Connected services first, in System Settings order within each group.
    package static func evaluate(_ network: NetworkSnapshot, isApp: (String) -> Bool) -> [VPNStatus] {
        var rows = network.services.map { service in
            let app: String?
            if service.id == VPNService.ciscoID {
                let client = "com.cisco.secureclient.gui"
                app = isApp(client) ? client : nil
            } else {
                app = service.providerBundleID.flatMap { appBundleID(forProvider: $0, isApp: isApp) }
            }
            return VPNStatus(id: service.id, isConnected: service.isConnected, name: service.name, appBundleID: app)
        }
        // A tunnel alone can't tell us which profile owns it. Avoid counting a named VPN twice.
        if !rows.contains(where: \.isConnected), isTunnelUp(network) {
            rows.append(VPNStatus(id: "unnamed", isConnected: true, name: unnamed))
        }
        return rows.sorted { $0.isConnected && !$1.isConnected }
    }

    static func isTunnelUp(_ network: NetworkSnapshot) -> Bool {
        if let primary = network.primaryInterface, isTunnel(primary) { return true }
        return network.ipv4.contains { interface, addresses in
            isTunnel(interface) && addresses.contains(where: isRoutable)
        }
    }

    static func isTunnel(_ interface: String) -> Bool {
        tunnelPrefixes.contains { interface.hasPrefix($0) }
    }

    static func isRoutable(_ address: String) -> Bool {
        !address.isEmpty && !address.hasPrefix("169.254.") && !address.hasPrefix("127.")
    }

    /// A Network Extension lives inside its app and its bundle ID extends the app's
    /// (`toggle.vpn.extension-tunnel` in `toggle.vpn`), so the app is found by dropping
    /// the last parts until an installed app matches. One part alone (`com`) is never an
    /// app ID worth trusting.
    package static func appBundleID(forProvider provider: String, isApp: (String) -> Bool) -> String? {
        var parts = provider.split(separator: ".", omittingEmptySubsequences: false)
        guard !parts.contains(where: \.isEmpty) else { return nil }
        while parts.count >= 2 {
            parts.removeLast()
            let candidate = parts.joined(separator: ".")
            if parts.count >= 2, isApp(candidate) { return candidate }
        }
        return nil
    }
}
