import Foundation

/// One entry of PORTS, as it is typed: a program on the Mac that connects to `mac` reaches the port `windows` of the VM, which may also be a Linux.
public struct PortRule: Sendable, Equatable {
    public var mac: String, windows: String
    public init(mac: String = "", windows: String = "") { self.mac = mac; self.windows = windows }

    /// Every entry, also a wrong one, so that a person sees it and can correct it.
    public static func parse(_ text: String) -> [PortRule] {
        text.split(whereSeparator: \.isWhitespace).map { entry in
            let ports = entry.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return PortRule(mac: ports[0], windows: ports.count > 1 ? ports[1] : "")
        }
    }
    /// Rows that nobody filled in are left out.
    public static func text(_ rules: [PortRule]) -> String {
        func number(_ text: String) -> String { port(text).map(String.init) ?? text.filter { !$0.isWhitespace } }
        return rules.filter { !$0.isEmpty }.map { "\(number($0.mac)):\(number($0.windows))" }.joined(separator: " ")
    }
    static func port(_ text: String) -> Int? { Int(text.trimmingCharacters(in: .whitespaces)).flatMap { (1...65535).contains($0) ? $0 : nil } }

    public var isEmpty: Bool { (mac + windows).allSatisfy(\.isWhitespace) }
    public var macPort: Int? { Self.port(mac) }
    public var windowsPort: Int? { Self.port(windows) }

    /// The ports of a VM that people ask for. macOS refuses the Mac ports below 1024, so `mac` is another one there.
    public static let known: [(windows: Int, mac: Int, name: String)] = [
        (3389, 3389, "Remote Desktop"), (22, 2222, "SSH"), (445, 4450, "Windows file sharing"), (80, 8080, "Web server"), (443, 8443, "Web server, HTTPS")]
    /// Those that a person may want for this system.
    public static func known(for system: GuestSystem) -> [(windows: Int, mac: Int, name: String)] { known.filter { system == .windows || ![3389, 445].contains($0.windows) } }
    public var name: String? { windowsPort.flatMap { port in Self.known.first { $0.windows == port }?.name } }

    /// A rule for a port of the VM, on a Mac port that is not in `taken`.
    public static func free(to windows: Int, besides taken: Set<Int>) -> PortRule {
        var port = known.first { $0.windows == windows }?.mac ?? max(windows, 1024)
        while taken.contains(port), port < 65535 { port += 1 }
        return PortRule(mac: String(port), windows: String(windows))
    }

    /// What is wrong with one of the rules.
    public static func problem(_ rules: [PortRule], at index: Int) -> String? {
        guard rules.indices.contains(index), !rules[index].isEmpty else { return nil }
        guard let port = rules[index].macPort, rules[index].windowsPort != nil else { return "Ports are numbers from 1 to 65535." }
        return rules.indices.contains { $0 != index && rules[$0].macPort == port } ? "Port \(port) of the Mac is in this list twice." : nil
    }
}

/// The settings of a VM while a person changes them. Only what differs from the file is written later.
public struct SettingsDraft: Sendable {
    private let saved: Settings
    private var typed: [String: String] = [:]
    public init(_ saved: Settings) { self.saved = saved }

    /// What start-vm takes for a setting that is not in the file; CLOCK is utc for Linux. SHARED_FOLDER is not here: without it Windows sees the folder
    /// "Shared" next to the VM, and an empty value means no folder.
    static let usual = ["SYSTEM": "windows", "RAM_MB": "8192", "CPU": "6", "CPU_MODEL": "ultra9", "ENGINE": "hybrid", "GPU_3D": "on", "NETWORK": "nat", "BRIDGE": "", "PORTS": "", "SCREEN": "auto", "FULLSCREEN": "off",
                        "SOUND": "on", "DRIVER_CD": "on", "CLIPBOARD": "on", "CACHE_IMAGE": "off", "BOOT": "disk", "CLOCK": "local", "HEADLESS": "off", "MAC": "", "PC_NAMES": "off", "SECURE_BOOT": "off", "TPM": "off",
                        "IMAGE": "", "INSTALL_CD": "", "DISK2": "", "DISK3": "", "DISK4": "", "DISK5": "", "SHARED_FOLDER2": "", "SHARED_FOLDER3": "", "NOTES": ""]

    private func unset(_ name: String) -> String? { name == "CLOCK" ? system.along[name] : Self.usual[name] }

    public subscript(name: String) -> String {
        get { typed[name] ?? saved[name] ?? unset(name) ?? "" }
        set { typed[name] = newValue == (saved[name] ?? unset(name)) ? nil : newValue }
    }
    /// Takes the settings along that go with the system, unless they had a value of their own.
    public var system: GuestSystem {
        get { GuestSystem(rawValue: self["SYSTEM"]) ?? .windows }
        set {
            let along = newValue.along.filter { self[$0.key] == system.along[$0.key] }
            self["SYSTEM"] = newValue.rawValue
            for (key, value) in along { if differs("SYSTEM") { self[key] = value } else { forget(key) } }
        }
    }
    /// A path with "$HOME/" replaced. Nil: not in the file.
    public func path(_ name: String) -> String? { typed[name] ?? saved.path(name) ?? Self.usual[name] }
    /// Back to what the file says.
    public mutating func forget(_ name: String) { typed[name] = nil }
    public func differs(_ name: String) -> Bool { typed[name] != nil }

    public var changes: [(SettingKey, String)] { SettingKey.all.compactMap { key in typed[key.name].map { (key, $0) } } }

    /// What is wrong with a value, for the person who looks at its field.
    public func problem(_ name: String) -> String? {
        guard let key = try? SettingKey.find(name), let value = typed[name] ?? saved[name] else { return nil }
        do { _ = try key.check(value) } catch {
            switch key.kind {
            case .number(let range): return name == "RAM_MB" ? "Give \(system.name) \((range.lowerBound + 1023) / 1024) to \(range.upperBound / 1024) GB, in whole GB." : "Give \(system.name) \(range.lowerBound) to \(range.upperBound) cores."
            case .size: return "The width can be 800 to 5120, the height 600 to 2880."
            case .mac: return "An address looks like 52:54:00:12:34:56, and its first pair is an even number."
            case .path, .folder: return "WVM cannot use a path with \", `, $ or \\ in it."
            case .choice(let values): return "The settings file says \"\(value)\", which WVM does not know. Choose \(values.count == 2 && values.contains("on") ? "on or off" : "a value")."
            case .adapter: return "The Mac has no adapter with such a name. Choose another one."
            default: return error.localizedDescription
            }
        }
        return nil
    }

    // MARK: Values that are not shown as they are written

    /// RAM_MB in GB. What is not a number stays as it is typed, so that it can be corrected.
    public var memory: String {
        get {
            let value = self["RAM_MB"]
            guard let megabytes = Int(value) else { return value.hasSuffix("G") ? String(value.dropLast()) : value }
            return megabytes % 1024 == 0 ? String(megabytes / 1024) : String(format: "%.1f", Double(megabytes) / 1024)
        }
        set {
            let text = newValue.trimmingCharacters(in: .whitespaces)
            guard text != memory else { return }
            self["RAM_MB"] = Int(text).flatMap { (0...9999).contains($0) ? String($0 * 1024) : nil } ?? text + "G"
        }
    }

    public var ports: [PortRule] {
        get { PortRule.parse(self["PORTS"]) }
        set { self["PORTS"] = newValue.filter { !$0.isEmpty } == PortRule.parse(saved["PORTS"] ?? "") ? saved["PORTS"] ?? "" : PortRule.text(newValue) }
    }

    /// Only these two networks have port rules. In the others Windows has an address that the Mac can reach, or none.
    public static func usesPorts(_ network: String) -> Bool { ["nat", "isolated"].contains(network) }
    public var usesPorts: Bool { Self.usesPorts(self["NETWORK"]) }
    /// Windows is in a network with other devices, where two of them must not have the same MAC address.
    public var hasNeighbours: Bool { ["bridged", "host"].contains(self["NETWORK"]) }
    /// The network and the MAC address in it, where two VMs must not have the same. Nil: start-vm makes an address for this VM, or it has no neighbours.
    public var address: [String]? { hasNeighbours && !self["MAC"].isEmpty ? [self["NETWORK"], self["MAC"].lowercased()] : nil }


    public static let diskKeys = SettingKey.extraDisks
    /// The disks besides the one that Windows starts from. Each one keeps its place when another one goes.
    public var disks: [(key: String, path: String)] { Self.diskKeys.compactMap { key in path(key).flatMap { $0.isEmpty ? nil : (key, $0) } } }
    public var freeDisk: String? { Self.diskKeys.first { self[$0].isEmpty } }

    public static let folderKeys = ["SHARED_FOLDER", "SHARED_FOLDER2", "SHARED_FOLDER3"]
    /// `usual` is the folder that Windows sees when the file does not name one.
    public func folders(usual: String) -> [(key: String, path: String)] {
        Self.folderKeys.compactMap { key in (path(key) ?? usual).isEmpty ? nil : (key, path(key) ?? usual) }
    }
    public var freeFolder: String? { Self.folderKeys.first { path($0) == "" } }
    /// Windows sees each folder under its last name.
    public func folderProblem(_ key: String, usual: String) -> String? {
        if let problem = problem(key) { return problem }
        let all = folders(usual: usual).map { (key: $0.key, name: ($0.path as NSString).lastPathComponent) }
        guard let name = all.first(where: { $0.key == key })?.name else { return nil }
        if name.contains("=") { return "\(system.name) cannot open a shared folder with = in its name." }
        return all.contains { $0.key != key && $0.name.lowercased() == name.lowercased() } ? "Two of the folders have this name. \(system.name) would see only one of them." : nil
    }
}

extension VM {
    /// The folder that Windows sees when SHARED_FOLDER is not in the settings.
    public var usualSharedFolder: URL { folder.deletingLastPathComponent().appendingPathComponent("Shared") }

    /// Why this VM cannot get this name.
    public func problem(withName text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if name == self.name { return nil }
        if name.isEmpty { return "The VM needs a name." }
        if name.hasPrefix(".") || name.contains(where: { "/:\n".contains($0) }) { return "A name cannot begin with a dot or contain / or :" }
        if ["runtime", "shared"].contains(name.lowercased()) { return "WVM uses this name itself." }
        if name.utf8.count > 200 { return "The name is too long." }
        let target = folder.deletingLastPathComponent().appendingPathComponent(name)
        return name.lowercased() != self.name.lowercased() && FileManager.default.fileExists(atPath: target.path) ? "There is already something with this name in the same folder." : nil
    }
}
