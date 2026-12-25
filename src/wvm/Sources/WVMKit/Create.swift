import Foundation

/// An empty store for UEFI settings, as the pinned EDK II build (4 MB) expects it.
public enum EmptyFirmwareStore {
    static let volume = "00000000000000000000000000000000 8d2bf1ff96768b4ca985274707 5b4f50 0040080000000000 5f465648 fffe0400 4800 afb8 0000 00 02 84000000 00100000 0000000000000000"
    static let variables = "782cf3aa7b949a43a1802e144ec37792 b8ff0300 5a fe 0000 00000000"
    static let spare = "2b29589e687c7d49a0ce6500fd9f1b95 2caf2c64 feffffff e00f000000000000"
    public static func make() -> Data {
        var data = Data(repeating: 0xff, count: 0x84000)
        func put(_ hex: String, at offset: Int) {
            let digits = Array(hex.filter { $0 != " " })
            for i in stride(from: 0, to: digits.count, by: 2) { data[offset + i / 2] = UInt8(String(digits[i...i + 1]), radix: 16)! }
        }
        put(volume, at: 0)
        put(variables, at: 0x48)
        put(spare, at: 0x41000)
        return data
    }
}

extension Home {
    /// The name that qemu-img has for the format of a Windows image.
    static func format(of image: URL) throws -> String {
        guard let format = DiskFormat(file: image) else {
            throw WVMError("\(image.lastPathComponent) is not a disk image that WVM knows. It takes \((DiskFormat.allCases.map { "." + $0.rawValue } + [".raw"]).joined(separator: ", ")).")
        }
        return format.tool
    }

    /// The same ports of the VM on Mac ports that no other VM has, so that two VMs can run at once.
    static func free(_ ports: String, besides others: [String]) -> String {
        func pairs(_ text: String) -> [(Int, Int)] { text.split(separator: " ").compactMap { let p = $0.split(separator: ":").compactMap { Int($0) }; return p.count == 2 ? (p[0], p[1]) : nil } }
        var taken = Set(others.flatMap(pairs).map(\.0))
        return pairs(ports).map { pair in
            var port = pair.0
            while taken.contains(port), port < 65535 { port += 1 }
            taken.insert(port)
            return "\(port):\(pair.1)"
        }.joined(separator: " ")
    }

    /// Where the system comes from: a disk that has it already, or the CD that installs it.
    public enum Source: Sendable {
        /// `copyAs`: the VM gets a copy of its own in that format, and the file is not needed any more. Otherwise WVM reads the file and never writes to it.
        case image(URL, copyAs: DiskFormat? = nil)
        case setup(iso: URL, disk: NewDisk, skipHardwareChecks: Bool)
        /// No system yet; the person puts a CD in later.
        case empty(NewDisk)
        /// The PC starts from a CD only. Such a VM has no folder "disk".
        case noDisk
    }
    public struct NewDisk: Sendable, Equatable {
        public var gigabytes: Int, format: DiskFormat, fixed: Bool
        public init(gigabytes: Int, format: DiskFormat = .usual, fixed: Bool = false) { self.gigabytes = gigabytes; self.format = format; self.fixed = fixed }
    }

    /// A new VM. An image is only read; what the VM changes goes to its own disk. SYSTEM in `changes` says what it is for; without it: Windows.
    /// `place` is the folder that gets the folder of the VM.
    public func create(name: String, in place: URL? = nil, from source: Source, driverCD: URL? = nil, changes: [(SettingKey, String)] = [], progress: @escaping DiskImage.Progress = { _ in }) throws -> VM {
        let name = try Self.checkName(name)
        let parent = (place ?? folder).standardizedFileURL.resolvingSymlinksInPath()
        let vm = VM(folder: parent.appendingPathComponent(name), home: self), files = FileManager.default
        guard !files.fileExists(atPath: vm.folder.path) else { throw WVMError("\(vm.folder.path) already exists. Choose another name.") }
        let file: URL?
        switch source { case .image(let url, _): file = url; case .setup(let url, _, _): file = url; case .empty, .noDisk: file = nil }
        if let file, !files.isReadableFile(atPath: file.path) { throw WVMError("Cannot read \(file.path)") }
        let template = runtime.appendingPathComponent("templates/settings.conf")
        guard let text = try? String(contentsOf: template, encoding: .utf8) else { throw WVMError("WVM is not complete: \(template.path) is missing. Copy WVM.app to Applications again.") }
        var settings = Settings(text: text)
        let system = changes.last { $0.0.name == "SYSTEM" }.flatMap { GuestSystem(rawValue: $0.1.lowercased()) } ?? .windows
        try settings.set(.find("RAM_MB"), to: String(min(SettingKey.usualRAM(for: system), max(2048, SettingKey.ramLimit))))
        try settings.set(.find("CPU"), to: String(min(SettingKey.usualCPU(for: system), SettingKey.cpuLimit)))
        if system != .windows { for (key, value) in system.along { try settings.set(.find(key), to: value) } }
        let makeDisk: () throws -> Void
        func new(_ disk: NewDisk) throws -> () throws -> Void {
            guard (system.leastDisk...8192).contains(disk.gigabytes) else { throw WVMError("The disk must have between \(system.leastDisk) and 8192 GB.\(system == .windows ? " Windows 11 needs 64 GB." : "")") }
            let target = vm.folder.appendingPathComponent("disk/disk.\(disk.format.rawValue)")
            return { try DiskImage.create(target, format: disk.format, gigabytes: disk.gigabytes, fixed: disk.fixed, with: self, progress: progress) }
        }
        switch source {
        case .image(let image, let copy):
            let format = try Self.format(of: image), target = vm.folder.appendingPathComponent("disk/disk.\((copy ?? .qcow2).rawValue)") // only a QCOW2 can have a base image
            makeDisk = {
                if let copy { return try DiskImage.read(image, with: self).convert(to: target, format: copy, with: self, progress: progress) }
                let made = try run(self.imageTool.path, ["create", "-q", "-f", "qcow2", "-b", image.path, "-F", format, target.path])
                guard made.status == 0 else { throw WVMError("WVM cannot use this file: \(made.output)") }
            }
            if copy == nil { try settings.set(.find("IMAGE"), to: image.path) }
        case .setup(let iso, let disk, _):
            guard iso.pathExtension.lowercased() == "iso" else { throw WVMError("\(iso.lastPathComponent) is not an ISO file.") }
            makeDisk = try new(disk)
            try settings.set(.find("INSTALL_CD"), to: iso.path)
        case .empty(let disk): makeDisk = try new(disk)
        case .noDisk: makeDisk = { rmdir(vm.folder.appendingPathComponent("disk").path) }
        }
        if let image = settings.path("IMAGE").flatMap({ $0.isEmpty ? nil : URL(fileURLWithPath: $0) }),
           let owner = try vms().first(where: { vm in ([image] + DiskImage.bases(of: image)).contains { file in ([vm.disk] + vm.extraDisks).contains { $0.isSameFile(as: file) } } }) {
            throw WVMError("\(owner.system.name) in \(owner.name) writes to \(image.lastPathComponent), and that would break the new VM. Clone \(owner.name) instead.")
        }
        for (key, value) in changes { try settings.set(key, to: value) }
        try settings.set(.find("PORTS"), to: Self.free(settings["PORTS"] ?? "", besides: try vms().compactMap { try? $0.settings()["PORTS"] }))
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        try VM.makeFolder(vm.folder) // fails when somebody else made it a moment ago; what is in it then is not removed below
        do {
            for part in ["disk", "firmware", "drivers", "cache", "logs", "backup"] {
                try files.createDirectory(at: vm.folder.appendingPathComponent(part), withIntermediateDirectories: true)
            }
            try makeDisk()
            try EmptyFirmwareStore.make().write(to: vm.firmware)
            if case .setup(_, _, true) = source, system == .windows { try SetupAnswers.write(to: vm.setupAnswers) }
            if system == .windows, let cd = try driverCD ?? vms().map(\.driverCD).first(where: { files.fileExists(atPath: $0.path) }) { try files.copyItem(at: cd, to: vm.driverCD) }
            try Task.checkCancellation() // the person pressed Cancel
            try settings.text.write(to: vm.settingsFile, atomically: true, encoding: .utf8)
            try add(vm.folder)
        } catch {
            try? files.removeItem(at: vm.folder) // it did not exist before this call
            throw error
        }
        return vm
    }
}

/// A CD that Windows Setup reads by itself. It switches off the checks for a TPM chip and Secure Boot, which are off in a new VM,
/// and answers nothing else: the person at the screen chooses the language, edition, disk and account.
public enum SetupAnswers {
    static let checks = ["BypassTPMCheck", "BypassSecureBootCheck", "BypassCPUCheck"]
    static var text: String {
        let commands = checks.enumerated().map { index, name in
            """
                    <RunSynchronousCommand wcm:action="add">
                      <Order>\(index + 1)</Order>
                      <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v \(name) /t REG_DWORD /d 1 /f</Path>
                    </RunSynchronousCommand>
            """
        }.joined(separator: "\n")
        return """
        <?xml version="1.0" encoding="utf-8"?>
        <unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <settings pass="windowsPE">
            <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
              <UserData>
                <ProductKey><Key></Key></ProductKey>
              </UserData>
              <RunSynchronous>
        \(commands)
              </RunSynchronous>
            </component>
          </settings>
        </unattend>

        """
    }

    static func write(to iso: URL) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wvm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try text.replacingOccurrences(of: "\n", with: "\r\n").write(to: folder.appendingPathComponent("autounattend.xml"), atomically: true, encoding: .utf8)
        let made = try run("/usr/bin/hdiutil", ["makehybrid", "-quiet", "-iso", "-joliet", "-default-volume-name", "ANSWERS", "-o", iso.path, folder.path])
        guard made.status == 0 else { throw WVMError("Cannot make the CD for Windows Setup: \(made.output)") }
    }
}

extension DiskFormat {
    /// For new disks: Windows itself, Hyper-V and other programs can open a VHDX, so the disk is of use without WVM too.
    public static let usual = DiskFormat.vhdx
    /// The order for a person to choose from.
    public static let choices: [DiskFormat] = [.vhdx, .vhd, .qcow2, .vmdk, .vdi, .img]
}
