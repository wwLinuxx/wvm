import Foundation

public struct WVMError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// What is installed in the VM (SYSTEM). Here it decides on words and on what a new VM gets; start-vm also gives the PC other devices for it.
public enum GuestSystem: String, CaseIterable, Sendable {
    case windows, linux

    public var name: String { self == .linux ? "Linux" : "Windows" }
    /// The kind of PC that WVM is, as the download pages of the system call it.
    public var edition: String { self == .linux ? "amd64 or x86_64" : "x64" }
    /// What does copy and paste, shared folders and the size of the screen inside the VM.
    public var tools: String { self == .linux ? "open-vm-tools" : "VMware Tools" }
    /// Linux has them in its own packages. A server without a desktop does not need them.
    public static let toolsCommand = "Debian, Ubuntu: sudo apt install open-vm-tools-desktop\nFedora, Rocky Linux: sudo dnf install open-vm-tools-desktop"
    /// The way into a VM without a window, and its port there.
    public var remote: (name: String, port: Int) { self == .linux ? ("SSH", 22) : ("Remote Desktop", 3389) }

    /// Gigabytes: what a new disk gets, the least that it can have, and what the system takes after some time.
    public var usualDisk: Int { self == .linux ? 64 : 128 }
    public var leastDisk: Int { self == .linux ? 8 : 32 }
    public var takes: Int { self == .linux ? 10 : 40 }

    /// Settings that go along with the system. The PC of Linux has its clock in UTC, and needs no CD with VMware Tools.
    var along: [String: String] { self == .linux ? ["CLOCK": "utc", "DRIVER_CD": "off"] : ["CLOCK": "local", "DRIVER_CD": "on"] }

    /// Words in the names of files, and what a VM is called for them.
    private static let distributions = [
        "debian": "Debian", "ubuntu": "Ubuntu", "kubuntu": "Kubuntu", "xubuntu": "Xubuntu", "lubuntu": "Lubuntu", "linuxmint": "Linux Mint", "mint": "Linux Mint", "kali": "Kali Linux", "zorin": "Zorin OS",
        "fedora": "Fedora", "centos": "CentOS", "rhel": "RHEL", "rocky": "Rocky Linux", "almalinux": "AlmaLinux", "alma": "AlmaLinux", "oraclelinux": "Oracle Linux", "opensuse": "openSUSE", "sles": "SLES",
        "archlinux": "Arch Linux", "arch": "Arch Linux", "manjaro": "Manjaro", "endeavouros": "EndeavourOS", "gentoo": "Gentoo", "alpine": "Alpine Linux", "nixos": "NixOS", "proxmox": "Proxmox"]

    /// What the name of an ISO or a disk says: "ubuntu-24.04.3-live-server-amd64.iso" is Linux, and a good name for the VM is "Ubuntu Server 24.04".
    /// Nil: it says nothing. Only whole words count, or "search" would be Arch Linux.
    public static func guess(from file: URL) -> (system: GuestSystem, name: String?)? {
        let text = file.deletingPathExtension().lastPathComponent, words = text.lowercased().split { !$0.isLetter }.map(String.init)
        if let name = words.lazy.compactMap({ distributions[$0] }).first {
            // The first number that is a version, and not the 64 of x86_64.
            let plain = text.replacingOccurrences(of: "(x86|amd|x)[-_]?64|64[-_]?bit", with: "", options: [.regularExpression, .caseInsensitive])
            let version = plain.range(of: #"(?<![A-Za-z0-9.])\d+(\.\d+)?"#, options: .regularExpression).map { " " + plain[$0] } ?? ""
            return (.linux, name + (words.contains("server") ? " Server" : "") + version)
        }
        if words.contains("linux") { return (.linux, nil) }
        guard words.contains(where: { $0 == "win" || $0 == "windows" }) else { return nil }
        return (.windows, text.firstMatch(of: #/(?i)win(?:dows)?[ _-]?(11|10|8\.1|8|7)(?!\d)/#).map { "Windows \($0.1)" })
    }
}

/// One line of NAME.wvm that a person may change.
public struct SettingKey: Sendable {
    public enum Kind: Sendable { case number(ClosedRange<Int>), choice([String]), size, ports, path, folder, mac, adapter, note }
    public let name: String
    public let kind: Kind
    public let about: String

    public static let ramLimit = Int(ProcessInfo.processInfo.physicalMemory / 1_048_576) * 2 / 3
    public static let cpuLimit = ProcessInfo.processInfo.processorCount

    /// What a new VM gets: enough for Windows 11 and for the Mac. As many virtual CPUs as fast cores: on an M4 Pro, C++ builds
    /// are as fast with 6 as with 8 or 10, and rendering is a third faster with 8 than with 6. Linux, often a server, does well with 4 and 4 GB.
    public static func usualRAM(ofMac bytes: UInt64 = ProcessInfo.processInfo.physicalMemory, for system: GuestSystem = .windows) -> Int {
        let even = Int(bytes >> 30) * 5 / 12 / 2 * 2
        return min(system == .linux ? 4 : 32, max(4, even)) * 1024
    }
    public static func usualCPU(fastCores: Int = MacChip.this.fast, for system: GuestSystem = .windows) -> Int { min(max(fastCores, 4), system == .linux ? 4 : 8) }

    static let onOff = Kind.choice(["on", "off"])

    public static let all: [SettingKey] = [
        .init(name: "SYSTEM", kind: .choice(GuestSystem.allCases.map(\.rawValue)), about: "what is installed in the VM: windows or linux"),
        .init(name: "RAM_MB", kind: .number(2048...max(2048, ramLimit)), about: "memory of the VM, in MB or as 10G"),
        .init(name: "CPU", kind: .number(1...cpuLimit), about: "CPU cores"),
        .init(name: "CPU_MODEL", kind: .choice(["ultra9", "i9"]), about: "the processor the VM sees: ultra9 = Intel Core Ultra 9 285K, i9 = Core i9-12900K; both are equally fast"),
        .init(name: "PC_NAMES", kind: onOff, about: "on = the names of an ASUS board and a GeForce card, off = the names of VMware and QEMU"),
        .init(name: "SECURE_BOOT", kind: onOff, about: "start only systems with a valid signature, as Windows 11 asks for"),
        .init(name: "TPM", kind: onOff, about: "TPM 2.0 chip, which Windows 11 asks for and BitLocker uses"),
        .init(name: "SCREEN", kind: .size, about: "auto (follows the window) or a size such as 1920x1080"),
        .init(name: "FULLSCREEN", kind: onOff, about: "open in full screen"),
        .init(name: "CLIPBOARD", kind: onOff, about: "copy and paste between the Mac and the VM"),
        .init(name: "SHARED_FOLDER", kind: .folder, about: "Mac folder that the VM can open"),
        .init(name: "SHARED_FOLDER2", kind: .folder, about: "one more shared folder"),
        .init(name: "SHARED_FOLDER3", kind: .folder, about: "one more shared folder"),
        .init(name: "NETWORK", kind: .choice(["nat", "bridged", "host", "isolated", "off"]), about: "nat = internet through the Mac, bridged = address from the router, host = only this Mac, isolated = only PORTS, off = no adapter"),
        .init(name: "BRIDGE", kind: .adapter, about: "adapter of the Mac for NETWORK=bridged, such as en0; empty for the one in use"),
        .init(name: "MAC", kind: .mac, about: "address of the network adapter, such as 52:54:00:12:34:56; empty for the usual one"),
        .init(name: "PORTS", kind: .ports, about: "Mac ports that lead to the VM, as mac:vm, such as 3389:3389 for Remote Desktop or 2222:22 for ssh"),
        .init(name: "SOUND", kind: onOff, about: "sound"),
        .init(name: "CACHE_IMAGE", kind: onOff, about: "keep what the VM reads from the image on the Mac's disk"),
        .init(name: "GPU_3D", kind: onOff, about: "3D acceleration"),
        .init(name: "DRIVER_CD", kind: onOff, about: "CD with VMware Tools, for Windows"),
        .init(name: "ENGINE", kind: .choice(["hybrid", "tcg"]), about: "hybrid = fast, tcg = slow, for troubleshooting"),
        .init(name: "IMAGE", kind: .path, about: "base image of the VM, only read"),
        .init(name: "INSTALL_CD", kind: .path, about: "ISO in the CD drive; an empty disk starts from it"),
        .init(name: "BOOT", kind: .choice(["disk", "cd"]), about: "what starts first"),
        .init(name: "DISK2", kind: .path, about: "one more disk, which the VM also writes to"),
        .init(name: "DISK3", kind: .path, about: "one more disk"),
        .init(name: "DISK4", kind: .path, about: "one more disk"),
        .init(name: "DISK5", kind: .path, about: "one more disk"),
        .init(name: "CLOCK", kind: .choice(["local", "utc"]), about: "clock of the PC: local for Windows, utc for Linux"),
        .init(name: "HEADLESS", kind: onOff, about: "run without a window, for Remote Desktop or ssh"),
        .init(name: "NOTES", kind: .note, about: "your notes on this VM"),
    ]

    public static func find(_ name: String) throws -> SettingKey {
        let wanted = name.uppercased()
        let alias = ["RAM": "RAM_MB", "CPUS": "CPU", "3D": "GPU_3D", "SHARED": "SHARED_FOLDER"][wanted] ?? wanted
        if let key = all.first(where: { $0.name == alias }) { return key }
        throw WVMError("There is no setting \(name). Settings: \(all.map(\.name).joined(separator: ", "))")
    }

    /// A value from the command line, where paths may be relative or begin with "~".
    public func value(typed text: String) throws -> String {
        switch kind {
        case .path, .folder:
            guard !text.isEmpty, !text.hasPrefix("$") else { return text }
            return URL(fileURLWithPath: (text as NSString).expandingTildeInPath).standardizedFileURL.path
        default: return text
        }
    }

    /// Returns the value as it goes into the file, or says what is wrong with it.
    public func check(_ text: String) throws -> String {
        switch kind {
        case .number(let range):
            var number = Int(text)
            if name == "RAM_MB", number == nil {
                let upper = text.uppercased().replacingOccurrences(of: "GB", with: "G")
                if upper.hasSuffix("G"), let gigabytes = Int(upper.dropLast()), (1...4096).contains(gigabytes) { number = gigabytes * 1024 }
            }
            guard let number, range.contains(number) else {
                throw WVMError("\(name) must be between \(range.lowerBound) and \(range.upperBound) on this Mac, not \(text).")
            }
            return String(number)
        case .choice(let values):
            guard values.contains(text.lowercased()) else { throw WVMError("\(name) must be \(values.joined(separator: " or ")), not \(text).") }
            return text.lowercased()
        case .size:
            if text.lowercased() == "auto" { return "auto" }
            let parts = text.lowercased().split(separator: "x", omittingEmptySubsequences: false).map { Int($0) }
            guard parts.count == 2, let width = parts[0], let height = parts[1], (800...5120).contains(width), (600...2880).contains(height) else {
                throw WVMError("SCREEN must be auto or a size from 800x600 to 5120x2880, not \(text).")
            }
            return "\(width)x\(height)"
        case .ports:
            for pair in text.split(separator: " ") {
                let ports = pair.split(separator: ":", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
                guard ports.count == 2, ports.allSatisfy({ (1...65535).contains($0) }) else {
                    throw WVMError("PORTS takes pairs such as 3389:3389 or 2222:22, separated by spaces, not \(pair).")
                }
                guard ports[0] >= 1024 else { throw WVMError("macOS keeps the ports below 1024 for itself. Take a higher Mac port than \(ports[0]).") }
            }
            return text
        case .mac:
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard text.isEmpty || parts.count == 6 && parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) && UInt8(parts[0], radix: 16)! & 1 == 0 else { throw WVMError("MAC must look like 52:54:00:12:34:56, not \(text).") }
            return text.lowercased()
        case .adapter:
            guard text.count < 16, text.allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber) }) else { throw WVMError("\(name) must be the name of an adapter such as en0, not \(text).") }
            return text
        case .note: // one line, without the quote that would end it
            return text.replacingOccurrences(of: "\"", with: "'", options: .literal).components(separatedBy: .newlines).joined(separator: " ")
        case .path, .folder:
            // The shell reads this value: "$HOME/..." is welcome, anything else it would run or expand is not.
            let rest = text.hasPrefix("$HOME/") ? text.dropFirst(5) : text[...]
            guard !rest.unicodeScalars.contains(where: { "\"`$\\\n\r".unicodeScalars.contains($0) }) else { throw WVMError("\(name) cannot contain \", `, $, \\ or line breaks.") }
            return text
        }
    }
}

/// The processor of this Mac.
public struct MacChip: Sendable {
    public let name: String, fast: Int, efficient: Int
    public var cores: Int { fast + efficient }
    public static let this: MacChip = {
        func number(_ name: String) -> Int? {
            var value: Int32 = 0, size = MemoryLayout<Int32>.size
            return sysctlbyname(name, &value, &size, nil, 0) == 0 ? Int(value) : nil
        }
        var text = [CChar](repeating: 0, count: 128), size = 128
        let name = sysctlbyname("machdep.cpu.brand_string", &text, &size, nil, 0) == 0 ? String(cString: text) : "Mac"
        let all = ProcessInfo.processInfo.processorCount, fast = number("hw.perflevel0.logicalcpu") ?? all
        return MacChip(name: name, fast: fast, efficient: max(0, all - fast))
    }()
}

/// NAME.wvm: read and changed line by line, so that comments and order stay as they are.
public struct Settings: Sendable {
    public private(set) var lines: [String]
    public init(text: String) { lines = text.components(separatedBy: "\n") }
    public var text: String { lines.joined(separator: "\n") }

    /// Looks at scalars, as the shell does: an accent behind a quote must not hide a path here that the shell sees.
    static func parse(_ line: String) -> (name: String, value: String)? {
        let all = line.unicodeScalars
        guard let equals = all.firstIndex(of: "=") else { return nil }
        let name = String(all[..<equals]).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber || $0 == "_") }) else { return nil }
        let rest = all[all.index(after: equals)...]
        if let quote = rest.first, quote == "\"" || quote == "'" {
            return (name, String(rest.dropFirst().prefix { $0 != quote }))
        }
        return (name, String(rest.prefix { !$0.properties.isWhitespace }))
    }
    /// The comment that a person wrote behind a value, with the space in front of it.
    private static func comment(in line: String) -> Substring {
        line.range(of: #"^[^=]*=(?>"[^"]*"|'[^']*'|\S*)(?=\s+#)"#, options: .regularExpression).map { line[$0.upperBound...] } ?? ""
    }

    /// The last line wins, as in the shell that reads the file.
    public subscript(name: String) -> String? { lines.reversed().lazy.compactMap(Self.parse).first { $0.name == name }?.value }

    /// Windows, also when the file is from before there was a choice.
    public var system: GuestSystem { self["SYSTEM"].flatMap(GuestSystem.init) ?? .windows }

    /// A path with "$HOME/" replaced, as the shell does it.
    public func path(_ name: String) -> String? {
        self[name].map { $0.hasPrefix("$HOME/") ? NSHomeDirectory() + $0.dropFirst(5) : $0 }
    }

    public mutating func set(_ key: SettingKey, to text: String) throws {
        let value = try key.check(text)
        var line = "\(key.name)=\(value)"
        switch key.kind {
        case .path, .folder, .ports, .mac, .note: line = "\(key.name)=\"\(value)\""
        default: break
        }
        if let index = lines.lastIndex(where: { Self.parse($0)?.name == key.name }) {
            lines[index] = line + Self.comment(in: lines[index])
        } else if let index = lines.lastIndex(where: { $0.hasPrefix("#\(key.name)=") }) {
            lines[index] = line
        } else {
            if lines.last == "" { lines.removeLast() }
            lines += ["", "# \(key.about.prefix(1).uppercased())\(key.about.dropFirst())", line, ""]
        }
    }
}
