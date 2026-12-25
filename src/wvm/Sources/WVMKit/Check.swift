import Foundation

/// One thing that `wvm check` looked at.
public struct Finding: Codable, Sendable {
    public enum Level: String, Codable, Sendable { case good, warning, problem }
    public let level: Level, text: String
    /// What to do, with commands for the terminal; `inApp` says the same for WVM.app where that differs.
    public let fix: String?, inApp: String?
    init(level: Level, text: String, fix: String?, inApp: String? = nil) { self.level = level; self.text = text; self.fix = fix; self.inApp = inApp }
}

extension Home {
    /// From LSMinimumSystemVersion of the app.
    static var oldestSystem: String { Bundle.main.object(forInfoDictionaryKey: "LSMinimumSystemVersion") as? String ?? "27" }

    /// The Mac and the installed program.
    public func check() -> [Finding] {
        var found: [Finding] = []
        let engine = runtime.appendingPathComponent("WVM.app/Contents/MacOS/WVM"), app = runtime.appendingPathComponent("WVM.app")
        #if !arch(arm64)
        found.append(Finding(level: .problem, text: "This Mac has an Intel processor.", fix: "WVM needs Apple Silicon."))
        #endif
        if !FileManager.default.isExecutableFile(atPath: engine.path) {
            found.append(Finding(level: .problem, text: "WVM is not complete: \(Text.path(engine.path)) is missing.", fix: "Copy WVM.app to Applications again."))
        } else {
            let signature = try? run("/usr/bin/codesign", ["--verify", "--strict", app.path])
            found.append(signature?.status == 0 ? Finding(level: .good, text: "The signature of WVM is valid.", fix: nil)
                : Finding(level: .problem, text: "The signature of WVM is not valid, so macOS will not let it run a VM.", fix: "Copy WVM.app to Applications again."))
            let version = try? run(engine.path, ["--version"])
            found.append(version?.status == 0 ? Finding(level: .good, text: "WVM runs on this Mac.", fix: nil)
                : Finding(level: .problem, text: "WVM does not start: \(version?.output.split(separator: "\n").first ?? "no answer")", fix: "WVM needs macOS \(Self.oldestSystem) or later."))
        }
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let free = values?.volumeAvailableCapacityForImportantUsage {
            let text = "\(Text.bytes(free)) free on this Mac."
            found.append(free < 20 << 30 ? Finding(level: .warning, text: text, fix: "The disk of a VM grows. The VM stops when the Mac's disk is full; free some space.") : Finding(level: .good, text: text, fix: nil))
        }
        return found
    }
}

extension VM {
    public func check() throws -> [Finding] {
        var found: [Finding] = []
        let settings = try settings(), running = isRunning
        for key in SettingKey.all {
            guard let value = settings[key.name] else { continue }
            do { _ = try key.check(value) } catch { found.append(Finding(level: .problem, text: error.localizedDescription, fix: "wvm set \(key.name)=VALUE", inApp: "Choose another value, or correct it in the settings of the VM.")) }
        }
        if let image = baseImage ?? settings.path("IMAGE"), !image.isEmpty {
            found.append(FileManager.default.fileExists(atPath: image) ? Finding(level: .good, text: "The base image is there: \(Text.path(image))", fix: nil)
                : Finding(level: .problem, text: "The base image is missing: \(image)", fix: "Connect its drive. If you moved the file, move it back."))
        }
        let hasDisk = FileManager.default.fileExists(atPath: disk.path)
        if !hasDisk, FileManager.default.fileExists(atPath: folder.appendingPathComponent("disk").path) {
            found.append(Finding(level: .problem, text: "The disk of the VM is missing in \(Text.path(disk.deletingLastPathComponent().path)).", fix: "Put it back, or go back to a backup: wvm restore", inApp: "Put it back in the folder of the VM."))
        }
        if !running, hasDisk { // QEMU's tool must not read a disk that is in use
            let info = try? run(home.imageTool.path, ["info", "--output=json", disk.path])
            let json = info.flatMap { try? JSONSerialization.jsonObject(with: Data($0.output.utf8)) as? [String: Any] }
            if let json, info?.status == 0 {
                let corrupt = ((json["format-specific"] as? [String: Any])?["data"] as? [String: Any])?["corrupt"] as? Bool ?? false
                if corrupt { found.append(Finding(level: .problem, text: "The disk is marked as damaged.", fix: "Copy your files out of \(settings.system.name), or go back to a backup: wvm restore", inApp: "Copy your files out of \(settings.system.name).")) }
                else { found.append(Finding(level: .good, text: "The disk can be read: \(Text.bytes(disk.takenBytes)) \(baseImage == nil ? "used" : "of changes").", fix: nil)) }
                if let base = baseImage, let image = settings.path("IMAGE"), (base as NSString).standardizingPath != ((image as NSString).standardizingPath) {
                    found.append(Finding(level: .problem, text: "The disk was made for another base image: \(base)", fix: "wvm set IMAGE=\"\(base)\"", inApp: "Open VM Settings > Storage and click Correct It."))
                }
            } else { found.append(Finding(level: .problem, text: "The disk cannot be read: \(info?.output ?? "qemu-img is missing")", fix: "Go back to a backup: wvm restore", inApp: "Put a copy of the disk in its place.")) }
        }
        if !running {
            for pair in (settings["PORTS"] ?? "").split(separator: " ") where ["nat", "isolated"].contains(settings["NETWORK"] ?? "nat") {
                if let port = pair.split(separator: ":").first.flatMap({ UInt16($0) }), Self.portIsTaken(port) {
                    found.append(Finding(level: .problem, text: "Another program uses port \(port) of this Mac.", fix: "Choose another one, for example: wvm set PORTS=\(port + 1):\(pair.split(separator: ":").last ?? "")", inApp: "Close that program, or change the port in VM Settings > Network."))
                }
            }
        }
        if settings["NETWORK"] == "bridged", let adapter = settings["BRIDGE"], !adapter.isEmpty, !NetworkAdapter.all.contains(where: { $0.id == adapter }) {
            found.append(Finding(level: .problem, text: "The network adapter \(adapter) of this Mac is missing.", fix: "Connect it, or take the one in use: wvm set BRIDGE=", inApp: "Connect it, or choose another one in VM Settings > Network."))
        }
        if let ram = settings["RAM_MB"].flatMap({ Int($0) }) {
            let mac = Int(ProcessInfo.processInfo.physicalMemory >> 20), system = settings.system, usual = SettingKey.usualRAM(for: system) / 1024
            if ram > mac / 2 { found.append(Finding(level: .warning, text: "\(system.name) gets \(ram / 1024) of the Mac's \(mac / 1024) GB, and WVM needs 2-3 GB more.", fix: "If the Mac becomes slow: wvm set RAM=\(usual)G", inApp: "If the Mac becomes slow, give \(system.name) \(usual) GB.")) }
        }
        return found
    }

    static func portIsTaken(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } != 0 && errno == EADDRINUSE
    }
}

/// Numbers and dates as people read them.
public enum Text {
    public static func bytes(_ count: Int64) -> String {
        let gigabytes = Double(count) / Double(1 << 30)
        return gigabytes >= 100 ? "\(Int(gigabytes.rounded())) GB" : gigabytes >= 1 ? short(gigabytes) : "\(count / (1 << 20)) MB"
    }
    /// "8 GB", "2.5 GB"
    public static func gigabytes(_ megabytes: Int) -> String { short(Double(megabytes) / 1024) }
    private static func short(_ gigabytes: Double) -> String { String(format: "%.1f GB", gigabytes).replacingOccurrences(of: ".0 GB", with: " GB") }
    public static func path(_ path: String) -> String { path.hasPrefix(NSHomeDirectory() + "/") ? "~" + path.dropFirst(NSHomeDirectory().count) : path }
    public static func date(_ backup: Backup) -> String {
        backup.date == .distantPast ? "unknown" : backup.stamp.count == 10 ? VM.format("d MMM yyyy").string(from: backup.date) : date(backup.date)
    }
    public static func date(_ date: Date) -> String { VM.format("d MMM yyyy, HH:mm").string(from: date) }
    public static func duration(_ seconds: Int) -> String {
        let (days, hours, minutes) = (seconds / 86400, seconds / 3600 % 24, seconds / 60 % 60)
        return days > 0 ? "\(days) d \(hours) h" : hours > 0 ? "\(hours) h \(minutes) min" : minutes > 0 ? "\(minutes) min" : "\(seconds) s"
    }
}
