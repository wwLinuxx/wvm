import AppKit
import Darwin
import Foundation

/// The folder that holds the VMs, and the runtime (QEMU and its files) that runs them.
public struct Home: Sendable {
    public let folder: URL, runtime: URL
    /// The list of VMs in other folders is a preference of the app, or for WVM_HOME and tests the file .machines in the folder.
    let usesPreferences: Bool
    public init(folder: URL, runtime: URL? = nil, usesPreferences: Bool = false) {
        self.folder = folder.standardizedFileURL.resolvingSymlinksInPath()
        self.runtime = runtime ?? self.folder.appendingPathComponent("runtime")
        self.usesPreferences = usesPreferences
    }

    public static let identifier = "local.wwlinux.wvm"
    public static let usualFolder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("WVM")

    /// The folder chosen in the settings of WVM.app, or ~/WVM.
    public static var chosenFolder: URL {
        get {
            guard let path = CFPreferencesCopyAppValue("folder" as CFString, identifier as CFString) as? String, !path.isEmpty else { return usualFolder }
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        set {
            CFPreferencesSetAppValue("folder" as CFString, newValue.standardizedFileURL.path as CFString, identifier as CFString)
            CFPreferencesAppSynchronize(identifier as CFString)
        }
    }

    /// The runtime a program belongs to: WVM.app/Contents/Resources/runtime for the app and what is in it, or the folder "runtime" around it.
    static func runtime(of program: URL) -> URL? {
        var folder = program.resolvingSymlinksInPath()
        while folder.path != "/" {
            folder.deleteLastPathComponent()
            if folder.lastPathComponent == "runtime" { return folder }
            let inside = folder.appendingPathComponent("Resources/runtime")
            if folder.lastPathComponent == "Contents", FileManager.default.fileExists(atPath: inside.path) { return inside }
        }
        return nil
    }

    /// WVM_HOME comes first. A runtime outside of an app stands next to its VMs.
    public static func find(environment: [String: String] = ProcessInfo.processInfo.environment, program: String? = nil) -> Home {
        let own = (program ?? Processes.path(of: getpid())).flatMap { runtime(of: URL(fileURLWithPath: $0)) }
        if let set = environment["WVM_HOME"], !set.isEmpty {
            let home = Home(folder: URL(fileURLWithPath: (set as NSString).expandingTildeInPath))
            return FileManager.default.fileExists(atPath: home.runtime.path) ? home : Home(folder: home.folder, runtime: own)
        }
        if let own, !own.path.contains(".app/Contents/") { return Home(folder: own.deletingLastPathComponent()) }
        return Home(folder: chosenFolder, runtime: own ?? URL(fileURLWithPath: "/Applications/WVM.app/Contents/Resources/runtime"), usesPreferences: true)
    }

    public var starter: URL { runtime.appendingPathComponent("bin/start-vm") }
    public var imageTool: URL { runtime.appendingPathComponent("bin/qemu-img") }

    /// The folders of VMs that are not in `folder`.
    public var added: [URL] {
        get {
            let paths = usesPreferences ? CFPreferencesCopyAppValue("machines" as CFString, Self.identifier as CFString) as? [String]
                : (try? String(contentsOf: folder.appendingPathComponent(".machines"), encoding: .utf8))?.split(separator: "\n").map(String.init)
            return (paths ?? []).map { URL(fileURLWithPath: $0) }
        }
        nonmutating set {
            let paths = newValue.map(\.path)
            if usesPreferences {
                CFPreferencesSetAppValue("machines" as CFString, paths as CFArray, Self.identifier as CFString)
                CFPreferencesAppSynchronize(Self.identifier as CFString)
            } else { try? paths.joined(separator: "\n").write(to: folder.appendingPathComponent(".machines"), atomically: true, encoding: .utf8) }
        }
    }

    /// Puts a VM from another folder in the list. The file is its NAME.wvm, or the folder itself.
    @discardableResult
    public func add(_ file: URL) throws -> VM {
        var isFolder: ObjCBool = false
        FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder)
        let place = (isFolder.boolValue ? file : file.deletingLastPathComponent()).standardizedFileURL.resolvingSymlinksInPath(), vm = VM(folder: place, home: self)
        guard vm.exists else { throw WVMError("There is no VM in \(place.path)") }
        if place.deletingLastPathComponent().path != folder.path, !added.contains(where: { $0.path == place.path }) {
            // Translated code that somebody else could have changed. WVM makes it again; the first start takes longer.
            if !vm.isRunning { try? FileManager.default.removeItem(at: place.appendingPathComponent("cache/hvdbt.aot")) }
            added.append(place)
        }
        return vm
    }
    /// Takes it off the list; its files stay.
    public func remove(_ place: URL) { added.removeAll { $0.path == place.path } }

    /// The VMs in the folder and those that were added. A VM on a drive that is not connected is not among them; see `missing`.
    public func vms() throws -> [VM] {
        var places = added
        if FileManager.default.fileExists(atPath: folder.path) { // or nothing was created yet
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { throw WVMError("Cannot read the folder of the VMs, \(folder.path)") }
            places += names.filter { !$0.hasPrefix(".") }.map { folder.appendingPathComponent($0) }
        }
        var seen = Set<String>()
        return places.filter { seen.insert($0.path).inserted }.map { VM(folder: $0, home: self) }.filter(\.exists)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    public var missing: [URL] { added.filter { !VM(folder: $0, home: self).exists } }

    /// The VM whose name contains the text, or that has this folder. Without a text: the only VM.
    public func vm(named text: String?) throws -> VM {
        let vms = try vms()
        guard !vms.isEmpty else { throw WVMError("There are no VMs in \(folder.path). Create one with: wvm new NAME --image FILE") }
        let list = vms.map { "  " + $0.name }.joined(separator: "\n")
        guard let text, !text.isEmpty else {
            if vms.count == 1 { return vms[0] }
            throw WVMError("There is more than one VM. Add a part of the name:\n\(list)")
        }
        if text.contains("/"), let one = vms.first(where: { $0.folder.isSameFile(as: URL(fileURLWithPath: text)) }) { return one }
        let exact = vms.filter { $0.name.caseInsensitiveCompare(text) == .orderedSame }
        if exact.count == 1 { return exact[0] }
        if !exact.isEmpty { throw WVMError("More than one VM has the name \(text). Say which one with its folder:\n\(exact.map { "  " + $0.folder.path }.joined(separator: "\n"))") }
        let found = vms.filter { $0.name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        if found.count == 1 { return found[0] }
        if found.isEmpty { throw WVMError("No VM has \"\(text)\" in its name. The VMs are:\n\(list)") }
        throw WVMError("\"\(text)\" fits more than one VM:\n\(found.map { "  " + $0.name }.joined(separator: "\n"))")
    }
}

public struct VM: Sendable {
    public let folder: URL
    public let home: Home
    public var name: String { folder.lastPathComponent }

    public init(folder: URL, home: Home) { self.folder = folder; self.home = home }

    /// NAME.wvm in the folder of the VM. The first versions of WVM had config/settings.conf; `change` and `start` move it.
    public var settingsFile: URL {
        let files = FileManager.default, own = folder.appendingPathComponent("\(name).wvm")
        if files.fileExists(atPath: own.path) { return own }
        if let other = (try? files.contentsOfDirectory(atPath: folder.path))?.sorted().first(where: { $0.hasSuffix(".wvm") && !$0.hasPrefix(".") }) { return folder.appendingPathComponent(other) }
        return files.fileExists(atPath: oldSettingsFile.path) ? oldSettingsFile : own
    }
    private var oldSettingsFile: URL { folder.appendingPathComponent("config/settings.conf") }
    var exists: Bool { FileManager.default.fileExists(atPath: settingsFile.path) }
    func moveOldSettings() throws {
        guard settingsFile == oldSettingsFile else { return }
        try FileManager.default.moveItem(at: oldSettingsFile, to: folder.appendingPathComponent("\(name).wvm"))
        rmdir(oldSettingsFile.deletingLastPathComponent().path) // only when it is empty
    }

    /// The disk Windows starts from: disk/disk.qcow2, or another format.
    public var disk: URL {
        let all = DiskFormat.allCases.map { folder.appendingPathComponent("disk/disk.\($0.rawValue)") }
        if let found = all.first(where: { FileManager.default.fileExists(atPath: $0.path) }) { return found }
        // It is gone, or there never was one. The backups still have its format.
        let saved = (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []
        return all.first { disk in saved.contains { $0.hasPrefix("disk-") && $0.hasSuffix("." + disk.pathExtension) } } ?? all[0]
    }
    public var firmware: URL { folder.appendingPathComponent("firmware/uefi-vars.fd") }
    /// What the TPM chip remembers; swtpm chooses the name of the file.
    public var tpm: URL { folder.appendingPathComponent("firmware/tpm/tpm2-00.permall") }
    public var backups: URL { folder.appendingPathComponent("backup") }
    public var logs: URL { folder.appendingPathComponent("logs") }
    public var driverCD: URL { folder.appendingPathComponent("drivers/VMware-tools-windows.iso") }
    public var setupAnswers: URL { folder.appendingPathComponent("drivers/setup-answers.iso") }
    /// The last picture of the screen that WVM.app took.
    public var lastScreen: URL { folder.appendingPathComponent("cache/screen.png") }
    public var controlSocket: String { folder.appendingPathComponent("cache/vm.qmp").path }

    /// The image under the disk, as the disk itself names it. A name without "/" in front counts from the folder of the disk.
    public var baseImage: String? { Self.base(of: disk)?.path }

    // MARK: Settings

    public func settings() throws -> Settings {
        guard let text = try? String(contentsOf: settingsFile, encoding: .utf8) else { throw WVMError("Cannot read \(settingsFile.path)") }
        return Settings(text: text)
    }
    /// Reads the file. The app has it in `Machine.system`.
    public var system: GuestSystem { (try? settings())?.system ?? .windows }

    /// Writes all of the changes, or none when one of them is wrong.
    public func change(_ changes: [(SettingKey, String)]) throws {
        var settings = try settings()
        for (key, value) in changes { try settings.set(key, to: value) }
        // In the network of the router every VM needs an address of its own.
        if changes.contains(where: { $0.0.name == "NETWORK" }), ["bridged", "host"].contains(settings["NETWORK"]), (settings["MAC"] ?? "").isEmpty { try settings.set(.find("MAC"), to: SettingKey.randomMAC()) }
        try moveOldSettings()
        try settings.text.write(to: settingsFile, atomically: true, encoding: .utf8)
    }

    // MARK: State

    public var pid: pid_t? {
        guard let real = realpath(folder.path, nil) else { return nil } // resolvingSymlinksInPath leaves /private out
        defer { free(real) }
        let wanted = String(cString: real)
        return Processes.all().first { pid in
            Processes.isEngine(pid) && Processes.workingDirectory(of: pid) == wanted
        }
    }
    public var isRunning: Bool { pid != nil }

    /// One piece of work at a time: a start, a backup, a clone, a move. The lock is on the folder itself, so nothing is left of it when the
    /// program ends, however it ends. The caller closes the file that it gets. When `done` is true, it gets the file without the lock.
    func claim(_ action: String, patience: Double = 0, until done: () -> Bool = { false }) throws -> Int32 {
        let hold = open(folder.path, O_RDONLY | O_CLOEXEC), end = Date().addingTimeInterval(patience)
        guard hold >= 0 else { throw WVMError("Cannot read \(folder.path): \(String(cString: strerror(errno)))") }
        while flock(hold, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK { // any other answer: a drive in the network that has no locks
            if done() { break }
            guard Date() < end else { close(hold); throw WVMError("WVM is busy with \(name): it starts, or it is copied or moved. Wait until that is done before you \(action).") }
            usleep(50_000)
        }
        return hold
    }

    public struct Status: Codable, Sendable {
        public var name: String, folder: String, running: Bool
        public var pid: Int32?, uptimeSeconds: Int?, cpuPercent: Int?, memoryBytes: Int64?
        public var diskBytes: Int64, image: String?, imageConnected: Bool, lastBackup: Date?
        public var settings: [String: String]
    }

    /// `measure` is how long to watch the CPU use, in seconds.
    public func status(measure: Double = 0.3) throws -> Status {
        let settings = try settings(), pid = pid, image = baseImage ?? settings.path("IMAGE").flatMap { $0.isEmpty ? nil : $0 }
        var status = Status(name: name, folder: folder.path, running: pid != nil, pid: pid, diskBytes: disk.takenBytes, image: image,
                            imageConnected: image.map { FileManager.default.fileExists(atPath: $0) } ?? true,
                            lastBackup: try? listBackups().last?.date, settings: [:])
        for key in SettingKey.all { status.settings[key.name] = settings[key.name] }
        if let pid {
            status.uptimeSeconds = Processes.started(pid).map { Int(Date().timeIntervalSince($0)) }
            if let before = Processes.use(of: pid) {
                status.memoryBytes = before.memory
                if measure > 0 {
                    let begin = Date()
                    Thread.sleep(forTimeInterval: measure)
                    if let after = Processes.use(of: pid) { status.cpuPercent = Int(((after.cpu - before.cpu) / Date().timeIntervalSince(begin) * 100).rounded()) }
                }
            }
        }
        return status
    }

    /// The disk may only be copied or replaced while nothing uses it.
    public func requireOff(_ action: String) throws {
        if isRunning { throw WVMError("\(name) is running. Shut \(system.name) down before you \(action): wvm stop") }
        if let other = Processes.using(disk.path).first {
            throw WVMError("Another program is using the disk of \(name): \(Processes.path(of: other) ?? "process \(other)"). Close it before you \(action).")
        }
    }

    // MARK: Start and stop

    public enum Started: Equatable, Sendable { case now, alreadyRunning }

    /// Brings the VM's window to the front, also one that runs in the background. macOS activates another app only for the app in front,
    /// so the VM gets a message as well (src/qemu/ui/cocoa.m, showWindowAsked).
    public func showWindow(of pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.activate()
        DistributedNotificationCenter.default().postNotificationName(Notification.Name("local.wwlinux.wvm.show-window"), object: String(pid), userInfo: nil, deliverImmediately: true)
    }

    /// Waits as long as WVM lives: an external drive that slept can take most of a minute to answer.
    public func start(timeout: Double = 180) throws -> Started {
        if let pid {
            try? resume()
            showWindow(of: pid)
            return .alreadyRunning
        }
        guard FileManager.default.isExecutableFile(atPath: home.starter.path) else { throw WVMError("WVM is not complete: \(home.starter.path) is missing. Copy WVM.app to Applications again.") }
        // Until QEMU is there, nobody sees that the VM starts. A second QEMU would take the control socket of the first one away.
        let hold = try claim("start it", patience: 10, until: { isRunning })
        defer { close(hold) }
        if isRunning { return .alreadyRunning } // the other start was faster
        try requireNoDependents()
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try moveOldSettings()
        let log = logs.appendingPathComponent("start.log")
        let child = try launch(log: log)
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            var status: Int32 = 0
            if waitpid(child, &status, WNOHANG) == child {
                throw WVMError(Self.reason(in: (try? String(contentsOf: log, encoding: .utf8)) ?? "") ?? "\(name) stopped right after the start. See: wvm logs")
            }
            if (try? QMP(path: controlSocket, timeout: 1)) != nil {
                Thread.detachNewThread { var end: Int32 = 0; waitpid(child, &end, 0) } // or it stays in the list of processes
                return .now
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw WVMError("\(name) started, but WVM has not answered for \(Int(timeout)) seconds. The drive with the image or ISO may not answer.")
    }

    /// QEMU's own locks keep two running VMs apart. But nothing keeps Windows from writing to the base image of a VM that is off, which destroys that VM.
    private func requireNoDependents() throws {
        for file in [disk] + files(SettingKey.extraDisks, in: try settings()).map({ URL(fileURLWithPath: $0) }) {
            let isMain = file == disk, way = isMain ? "Clone \(name) and start the clone instead." : "Convert it to a new disk and attach that."
            for vm in (try? home.vms()) ?? [self] {
                if vm.use(of: file) == .base { throw WVMError("\(file.lastPathComponent) is the base image of \(vm.name). \(system.name) in \(name) would write to it and destroy that VM. \(way)") }
                if !isMain, vm.hasBackup(file) { throw WVMError("\(file.lastPathComponent) is a backup of \(vm.name), and \(system.name) in \(name) would write to it. \(way)") }
            }
        }
    }

    /// What start.command or QEMU said last, without their prefixes.
    static func reason(in log: String) -> String? {
        let lines = log.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let line = lines.last(where: { $0.hasPrefix("ERROR: ") }) { return String(line.dropFirst(7)) }
        guard let line = lines.last else { return nil }
        return line.range(of: "^(WVM|qemu[^:]*): ", options: .regularExpression).map { String(line[$0.upperBound...]) } ?? line
    }

    /// In a session of its own, so that Windows keeps running when the terminal closes.
    private func launch(log: URL) throws -> pid_t {
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/zsh"), strdup(home.starter.path), strdup(folder.path), nil]
        defer { arguments.forEach { free($0) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, "/bin/zsh", &actions, &attributes, &arguments, environ)
        guard result == 0 else { throw WVMError("Cannot start \(name): \(String(cString: strerror(result)))") }
        return child
    }

    /// Presses the power button of the PC and waits until Windows is off. False: Windows is still running after the timeout.
    public func stop(timeout: Double = 120) throws -> Bool {
        guard let pid else { return true }
        try pressPowerButton()
        return waitForEnd(of: pid, timeout: timeout)
    }
    /// Lets go of the socket at the end. QEMU serves one client, and `cutPower` must get through while `stop` still waits for Windows.
    private func pressPowerButton() throws {
        let qmp = try QMP(path: controlSocket)
        try qmp.command("cont") // a paused Windows does not feel the power button
        try qmp.command("system_powerdown")
    }

    /// Like pulling the power cord.
    public func cutPower() throws -> Bool {
        guard let pid else { return true }
        try QMP(path: controlSocket).command("quit")
        return waitForEnd(of: pid, timeout: 15)
    }

    private func waitForEnd(of pid: pid_t, timeout: Double) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if !Processes.isAlive(pid) { return true }
            Thread.sleep(forTimeInterval: 0.2)
        }
        return false
    }

    // MARK: Pictures and use

    /// CPU seconds since the start and memory in bytes, for a program that asks again and again.
    public func use(of pid: pid_t) -> (cpu: Double, memory: Int64)? { Processes.use(of: pid) }
    public func started(_ pid: pid_t) -> Date? { Processes.started(pid) }

    /// Settings that were saved after the start wait for the next one.
    public func settingsAreNewer(than pid: pid_t) -> Bool {
        guard let start = Processes.started(pid), let changed = (try? FileManager.default.attributesOfItem(atPath: settingsFile.path))?[.modificationDate] as? Date else { return false }
        return changed > start.addingTimeInterval(2)
    }

    /// Saves a picture of the screen as PNG.
    public func screenshot(to file: URL) throws {
        guard isRunning else { throw WVMError("\(name) is off. Start it first: wvm start") }
        let folder = file.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: folder.path) else { throw WVMError("Cannot write to \(folder.path)") }
        try QMP(path: controlSocket, timeout: 15).command("screendump", ["filename": file.path, "format": "png"])
    }
}

extension URL {
    /// What the file takes on the drive. A VHDX with empty places is much longer than that.
    public var takenBytes: Int64 {
        var file = self
        file.removeAllCachedResourceValues()
        return (try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize).map(Int64.init) ?? size
    }
    var size: Int64 { ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?.int64Value ?? 0 }
}
