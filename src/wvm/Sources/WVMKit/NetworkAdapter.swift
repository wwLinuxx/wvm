import Foundation
import SystemConfiguration

/// An adapter of the Mac that a VM can share with it (NETWORK=bridged): Wi-Fi, Ethernet and so on.
public struct NetworkAdapter: Identifiable, Hashable, Sendable {
    public let id: String, title: String
    public init(id: String, title: String) { self.id = id; self.title = title }

    /// Those that are in the Mac now. macOS can bridge Wi-Fi and Ethernet, no VPN and no phone over Bluetooth.
    public static var all: [NetworkAdapter] {
        let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? []
        return interfaces.compactMap { interface in
            guard let id = SCNetworkInterfaceGetBSDName(interface) as String?, let kind = SCNetworkInterfaceGetInterfaceType(interface),
                  [kSCNetworkInterfaceTypeEthernet, kSCNetworkInterfaceTypeIEEE80211].contains(where: { CFEqual($0, kind) }) else { return nil }
            return NetworkAdapter(id: id, title: SCNetworkInterfaceGetLocalizedDisplayName(interface) as String? ?? id)
        }
    }
}

extension SettingKey {
    /// An address for the network adapter of a VM. The first three bytes are the usual ones of QEMU.
    public static func randomMAC() -> String {
        (["52", "54", "00"] + (0..<3).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }).joined(separator: ":")
    }
}
