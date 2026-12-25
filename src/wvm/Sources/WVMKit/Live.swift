import Darwin
import Foundation

/// What can be done with a VM while it runs, through QEMU's control socket.
extension VM {
    public func pause() throws { try control().command("stop") }

    /// Goes on after a pause, wakes Windows from sleep, and tries again after the Mac's disk was full.
    public func resume() throws { try Self.resume(control(), name) }
    static func resume(_ qmp: QMP, _ name: String, patience: Double = 0.5) throws {
        switch try state(qmp) {
        case "running": return
        case "suspended": try qmp.command("system_wakeup")
        case let before:
            try qmp.command("cont")
            guard before == "io-error" else { return }
            Thread.sleep(forTimeInterval: patience)
            if try state(qmp) == "io-error" { throw WVMError("\(name) had to stop again, because there is no space for its disk. Free some space on that drive, then resume.") }
        }
    }

    /// Like the reset button of a PC: Windows starts again without saving.
    public func reset() throws { try Self.reset(control()) }
    static func reset(_ qmp: QMP) throws {
        try qmp.command("system_reset")
        if try state(qmp) != "running" { try qmp.command("cont") } // it was paused, and would wait at the very beginning
    }

    public func pressCtrlAltDelete() throws {
        let qmp = try control()
        guard try Self.state(qmp) == "running" else { throw WVMError("\(name) is paused. Resume it first.") } // QEMU would drop the keys
        try qmp.command("send-key", ["keys": ["ctrl", "alt", "delete"].map { ["type": "qcode", "data": $0] }])
    }

    /// Changes the CD in the drive, and INSTALL_CD, so that it is still there after the next start. Nil takes the CD out. Works for a VM that is off, too.
    public func insertCD(_ iso: URL?) throws {
        let key = try SettingKey.find("INSTALL_CD"), files = FileManager.default
        var path = ""
        if let iso {
            path = iso.standardizedFileURL.path
            var isFolder: ObjCBool = false
            guard iso.pathExtension.lowercased() == "iso" else { throw WVMError("\(iso.lastPathComponent) is not an ISO file.") }
            guard files.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue, files.isReadableFile(atPath: path) else { throw WVMError("Cannot read \(path)") }
            path = try key.check(path)
        }
        guard isRunning else { return try change([(key, path)]) }
        try Self.changeCD(control(), to: path)
        // Windows has the CD already. The file keeps its date, so that nobody is told to restart Windows for it; see `settingsAreNewer`.
        let date = (try? files.attributesOfItem(atPath: settingsFile.path))?[.modificationDate]
        try change([(key, path)])
        if let date { try? files.setAttributes([.modificationDate: date], ofItemAtPath: settingsFile.path) }
    }

    /// Windows can lock the drive. It is asked to let go first, as by the button of a real drive. Then the CD goes out all the same: nobody writes to it.
    static func changeCD(_ qmp: QMP, to path: String, patience: Double = 3) throws {
        let end = Date().addingTimeInterval(patience)
        var force = false
        while true {
            do {
                if path.isEmpty {
                    try qmp.command("eject", ["id": "cd", "force": force])
                    try qmp.command("blockdev-close-tray", ["id": "cd"])
                } else { try qmp.command("blockdev-change-medium", ["id": "cd", "filename": path, "format": "raw", "read-only-mode": "read-only", "force": force]) }
                return
            } catch let error as WVMError {
                if error.message.contains("'cd' not found") { throw WVMError("This VM was started by an older WVM, which cannot change the CD. Shut it down and start it again.") }
                guard error.message.contains("is locked"), !force else { throw error }
                if Date() < end { Thread.sleep(forTimeInterval: 0.25) } else { force = true }
            }
        }
    }

    /// Plugs the network cable in or out, until the VM is switched off.
    public func connectNetwork(_ connected: Bool) throws {
        let qmp = try control()
        do { try qmp.command("set_link", ["name": "net", "up": connected]) } catch let error as WVMError where error.message.contains("'net' not found") {
            throw WVMError("\(name) has no network adapter that WVM can reach. Look at NETWORK in its settings, then shut the VM down and start it again.")
        }
        if connected { try? FileManager.default.removeItem(at: unplugged) } else { try String(pid ?? 0).write(to: unplugged, atomically: true, encoding: .utf8) }
    }
    /// QEMU does not tell, so the process that lost its cable is written down.
    public var isNetworkConnected: Bool {
        guard let text = try? String(contentsOf: unplugged, encoding: .utf8) else { return true }
        return pid_t(text) != pid
    }
    private var unplugged: URL { folder.appendingPathComponent("cache/unplugged") }

    public struct Activity: Sendable {
        public var isPaused: Bool
        /// Bytes since the start, of all disks together.
        public var read: Int64, written: Int64
        /// The drive of the disk is full. Windows waits, and goes on with `resume` when there is space again.
        public var isOutOfSpace = false
    }
    public func activity() throws -> Activity { try Self.activity(control()) }
    static func activity(_ qmp: QMP) throws -> Activity {
        let state = try state(qmp)
        var all = Activity(isPaused: !["running", "suspended"].contains(state), read: 0, written: 0, isOutOfSpace: state == "io-error")
        for drive in try qmp.command("query-blockstats") as? [[String: Any]] ?? [] {
            guard let name = drive["device"] as? String, name == "system" || name.hasPrefix("disk"), let stats = drive["stats"] as? [String: Any] else { continue }
            all.read += (stats["rd_bytes"] as? NSNumber)?.int64Value ?? 0
            all.written += (stats["wr_bytes"] as? NSNumber)?.int64Value ?? 0
        }
        return all
    }
    public var isPaused: Bool { isRunning && (try? activity())?.isPaused == true }

    /// QEMU serves one client, and a second one can wait. macOS refuses a third, so that one has to ask again.
    func control(patience: Double = 5) throws -> QMP {
        guard isRunning else { throw WVMError("\(name) is off. Start it first: wvm start") }
        let end = Date().addingTimeInterval(patience)
        while true {
            do { return try QMP(path: controlSocket) } catch let error as WVMError {
                guard error.message.contains(String(cString: strerror(ECONNREFUSED))), Date() < end, isRunning else { throw error }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }
    /// running, paused, prelaunch (paused, then reset), suspended (Windows sleeps) or io-error (no space for the disk).
    private static func state(_ qmp: QMP) throws -> String {
        guard let state = (try qmp.command("query-status") as? [String: Any])?["status"] as? String else { throw WVMError("WVM does not say whether it is running.") }
        return state
    }
}

/// What can be done with a VM that is off.
extension VM {
    /// More disks of this VM that are not in its folder. A clone does not get them, because a disk belongs to one VM.
    public var disksOutside: [URL] { ((try? settings()).map { files(SettingKey.extraDisks, in: $0) } ?? []).filter { inside($0) == nil }.map { URL(fileURLWithPath: $0) } }

    /// Files and folders of the Mac outside of the VM's folder that Windows can open. A VM from somebody else brings its settings along, and they can name any.
    public var reaches: [String] {
        guard let settings = try? settings() else { return [] }
        return files(["SHARED_FOLDER", "SHARED_FOLDER2", "SHARED_FOLDER3"] + SettingKey.extraDisks + ["INSTALL_CD"], in: settings).filter { inside($0) == nil } + (baseImage.map { inside($0) == nil ? [$0] : [] } ?? [])
    }

    /// A complete copy with its own name, in `place` or next to this VM. It has the same base image. macOS clones the files, so it takes space only as the VMs change.
    /// On another drive it is a real copy, which takes time and space. It gets no backups, and not the disks in `disksOutside`. Cancel its Task to stop it.
    @discardableResult
    public func clone(as name: String, in place: URL? = nil, progress: DiskImage.Progress = { _ in }) throws -> VM {
        let hold = try claim("clone it")
        defer { close(hold) }
        try requireOff("clone it")
        let target = try freeFolder(Home.checkName(name), in: place ?? folder.deletingLastPathComponent()), files = FileManager.default
        let own = try settings()
        var settings = try settings(in: target, keeping: ["IMAGE"])
        for key in SettingKey.extraDisks { if let path = self.files([key], in: own).first, inside(path) == nil { try settings.set(.find(key), to: "") } }
        try settings.set(.find("MAC"), to: "52:54:00" + (0..<3).map { _ in String(format: ":%02x", UInt8.random(in: 0...255)) }.joined())
        try settings.set(.find("PORTS"), to: Home.free(own["PORTS"] ?? "", besides: home.vms().compactMap { try? $0.settings()["PORTS"] } + [own["PORTS"] ?? ""]))

        // By their place in the folder, so that a file with two uses is copied once.
        let disks = Set(([disk.path] + self.files(SettingKey.extraDisks, in: own)).compactMap(inside))
        for file in disks { try requireWhole(file) }
        var wanted = disks
        if let cd = self.files(["INSTALL_CD"], in: own).first, files.fileExists(atPath: cd), let file = inside(cd) { wanted.insert(file) }
        let copied = try contents().filter { $0.kind == .file && (wanted.contains($0.place) || $0.place.hasPrefix("/drivers/") || $0.place == "/firmware/uefi-vars.fd" || $0.place == "/firmware/tpm/tpm2-00.permall") }
        if let lost = wanted.subtracting(copied.map(\.place)).first { throw WVMError("WVM cannot copy \(folder.path + lost)") }
        try Self.makeFolder(target)
        do {
            for part in ["disk", "firmware", "drivers", "cache", "logs", "backup"] { try files.createDirectory(at: target.appendingPathComponent(part), withIntermediateDirectories: true) }
            try transfer(copied, to: target, progress: progress)
            for file in disks { if let base = newBase(of: file, in: target, movesWith: false) { try rebase(target.appendingPathComponent(file), to: base) } }
            try requireOff("clone it")
            guard copied.allSatisfy({ item(at: $0.place) == $0 }) else { throw WVMError("\(self.name) was changed while it was copied. Clone it again.") }
            try settings.text.write(to: target.appendingPathComponent("\(target.lastPathComponent).wvm"), atomically: true, encoding: .utf8) // last: now it is a VM
            return try home.add(target)
        } catch {
            try? files.removeItem(at: target) // it did not exist before this call
            throw error
        }
    }

    /// The folder and the settings file get the new name.
    @discardableResult
    public func rename(to name: String) throws -> VM {
        let hold = try claim("rename it")
        defer { close(hold) }
        try requireOff("rename it")
        let name = try Home.checkName(name), parent = folder.deletingLastPathComponent(), target = parent.appendingPathComponent(name)
        if name.utf8.elementsEqual(self.name.utf8) { return self }
        if Self.info(target).map({ $0.number == Self.info(folder)?.number }) != true { _ = try freeFolder(name, in: parent) } // else only upper and lower case change
        try requireNoNeighbours()
        return try relocate(to: target)
    }

    /// Moves the folder of the VM, also to another drive. There it is a copy, and the old folder goes to the Trash. Cancel its Task to stop it.
    @discardableResult
    public func move(to place: URL, progress: DiskImage.Progress = { _ in }) throws -> VM {
        let hold = try claim("move it")
        defer { close(hold) }
        try requireOff("move it")
        guard Self.info(folder)?.kind == .folder else { throw WVMError("\(folder.path) is a link to another folder. Move that folder instead.") }
        if real(place.path) == real(folder.deletingLastPathComponent().path) { throw WVMError("\(name) is already in \(place.path)") }
        let target = try freeFolder(name, in: place)
        try requireNoNeighbours()
        if Self.info(folder)?.drive == Self.info(target.deletingLastPathComponent())?.drive {
            let moved = try relocate(to: target)
            progress(1)
            return moved
        }
        return try carry(to: target, progress: progress)
    }

    /// Gives the folder its new path on the same drive. When a step fails, those before it are taken back.
    private func relocate(to target: URL) throws -> VM {
        let files = FileManager.default, old = settingsFile, file = target.lastPathComponent + ".wvm", fresh = folder.appendingPathComponent(file)
        let settings = try settings(in: target), before = try self.settings().text
        let settingsPlace = String(old.path.dropFirst(folder.path.count)), sameFile = Self.info(fresh).map { $0.number == Self.info(old)?.number } ?? false
        if !sameFile, Self.info(fresh) != nil { throw WVMError("There is already a file \(file) in the folder of \(name). Choose another name, or remove that file.") }
        // Disks that name their base image by its place in this folder. Their new names are right here as well as in `target`, so nothing has to be taken back.
        for item in try contents() {
            guard let base = newBase(of: item.place, in: target, movesWith: true) else { continue }
            let disk = folder.appendingPathComponent(item.place).resolvingSymlinksInPath()
            try Self.copy(disk, to: disk) { try rebase(disk.appendingPathExtension("partial"), to: base) }
        }
        var undo: [() -> Void] = []
        do {
            if !sameFile {
                undo.append { try? files.removeItem(at: fresh) }
                try settings.text.write(to: fresh, atomically: true, encoding: .utf8) // the old one counts as long as the folder has the old name
            } else {
                if old.lastPathComponent != file { try Self.rename(old, fresh); undo.append { try? Self.rename(fresh, old) } }
                if settings.text != before { undo.append { try? before.write(to: fresh, atomically: true, encoding: .utf8) }; try settings.text.write(to: fresh, atomically: true, encoding: .utf8) }
            }
            // The list has both places for a moment, so that the VM is in it whatever happens.
            let isListed = real(target.deletingLastPathComponent().path) != real(home.folder.path)
            if isListed { undo.append { home.remove(target) }; home.added.append(target) } // not the list from before: others change it, too
            try Self.rename(folder, target)
        } catch {
            undo.reversed().forEach { $0() }
            throw error
        }
        if !sameFile {
            try? files.removeItem(at: target.appendingPathComponent(settingsPlace))
            if settingsPlace.hasPrefix("/config/") { rmdir(target.path + "/config") } // only when it is empty
        }
        forget(folder, unless: target)
        return VM(folder: target, home: home)
    }

    /// Moves the folder to another drive: copies it, looks whether everything has arrived, and only then puts the old one into the Trash.
    private func carry(to target: URL, progress: DiskImage.Progress) throws -> VM {
        let files = FileManager.default
        do { _ = try files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: folder, create: true) } catch {
            throw WVMError("The drive of \(name) has no Trash, so WVM cannot put the old folder there. Clone the VM to the new place instead.")
        }
        _ = try settings(in: target) // or it fails after the long copy
        let old = String(settingsFile.path.dropFirst(folder.path.count)), all = try contents().filter { $0.place != old && !$0.place.hasSuffix("/.DS_Store") }
        try Self.makeFolder(target)
        do {
            try transfer(all, to: target, progress: progress)
            for item in all where item.kind == .file { if let base = newBase(of: item.place, in: target, movesWith: true) { try rebase(target.appendingPathComponent(item.place), to: base) } }
            try requireOff("move it")
            guard try contents().filter({ $0.place != old && !$0.place.hasSuffix("/.DS_Store") }) == all else { throw WVMError("The folder of \(name) was changed while it was copied. Move it again.") }
            try settings(in: target).text.write(to: target.appendingPathComponent("\(target.lastPathComponent).wvm"), atomically: true, encoding: .utf8)
            if real(target.deletingLastPathComponent().path) != real(home.folder.path) { home.added.append(target) } // not the list from before the copy: others change it, too
            do { try files.trashItem(at: folder, resultingItemURL: nil) } catch { throw WVMError("Cannot put the old folder of \(name) into the Trash, so it stays where it is: \(error.localizedDescription)") }
        } catch {
            guard Self.info(folder) != nil else { return VM(folder: target, home: home) } // never without the original
            home.remove(target)
            try? files.removeItem(at: target)
            throw error
        }
        forget(folder, unless: target)
        return VM(folder: target, home: home)
    }

    private func forget(_ old: URL, unless new: URL) { if home.added.contains(where: { $0.path == old.path }), old.path != new.path { home.added = home.added.filter { $0.path != old.path } } }

    // MARK: Paths

    /// The files that these settings name. A path without "/" in front counts from the folder of the VM.
    func files(_ keys: [String], in settings: Settings) -> [String] {
        keys.compactMap { settings.path($0) }.filter { !$0.isEmpty }.map { $0.hasPrefix("/") ? $0 : folder.path + "/" + $0 }
    }

    /// The part of the path behind the folder of this VM, such as "/disk/disk.qcow2". Nil: it is somewhere else.
    private func inside(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL, own = real(folder.path)
        // A link in the folder is in the folder, wherever it leads.
        let file = Self.info(url)?.kind == .link ? real(url.deletingLastPathComponent().path) + "/" + url.lastPathComponent : real(path)
        return file == own ? "" : file.hasPrefix(own + "/") ? String(file.dropFirst(own.count)) : nil
    }

    /// The settings for this VM when its folder is `target`. The files of the `kept` ones stay where they are.
    private func settings(in target: URL, keeping kept: Set<String> = []) throws -> Settings {
        var settings = try settings()
        for key in SettingKey.all {
            guard key.isPath, let path = files([key.name], in: settings).first else { continue }
            if !kept.contains(key.name), let place = inside(path) { try settings.set(key, to: target.path + place) }
            else if settings.path(key.name) != path { try settings.set(key, to: URL(fileURLWithPath: path).standardizedFileURL.path) } // it counted from the old folder
        }
        // Without this setting it is the folder "Shared" next to the VM, and Windows would find another, empty one.
        let parent = folder.deletingLastPathComponent(), shared = parent.appendingPathComponent("Shared").path
        if settings["SHARED_FOLDER"] == nil, target.deletingLastPathComponent().path != parent.path, FileManager.default.fileExists(atPath: shared) { try settings.set(.find("SHARED_FOLDER"), to: shared) }
        return settings
    }

    /// Where a VM called `name` can go. Nothing is there yet.
    private func freeFolder(_ name: String, in place: URL) throws -> URL {
        let place = place.standardizedFileURL.resolvingSymlinksInPath(), target = place.appendingPathComponent(name)
        guard Self.info(place)?.kind == .folder else { throw WVMError("There is no folder \(place.path)") }
        if inside(place.path) != nil || VM(folder: place, home: home).exists { throw WVMError("\(place.path) is the folder of a VM. Choose another folder.") }
        guard Self.info(target) == nil else { throw WVMError("\(target.path) already exists. Choose another name.") }
        guard FileManager.default.isWritableFile(atPath: place.path) else { throw WVMError("Cannot write to \(place.path)") }
        return target
    }

    /// Another VM that needs a file in this folder would not start any more.
    public func requireNoNeighbours() throws {
        var found: [String] = []
        for other in try home.vms() where real(other.folder.path) != real(folder.path) {
            let settings = try? other.settings()
            let named = settings.map { other.files(["IMAGE", "INSTALL_CD"] + SettingKey.extraDisks, in: $0) } ?? []
            for file in [other.folder.path, other.disk.path] + named + ((try? other.listBackups()) ?? []).map({ other.backupDisk($0.stamp).path }) {
                var next: String? = file, steps = 0
                while let one = next, steps < 20 { // a base image can have a base image
                    if let place = inside(one) {
                        let line = "  \(other.name) needs \(folder.path + place)"
                        if !found.contains(line) { found.append(line) }
                        break
                    }
                    next = Self.base(of: URL(fileURLWithPath: one))?.path; steps += 1
                }
            }
        }
        if !found.isEmpty { throw WVMError("Other VMs use files in the folder of \(name), and would not start any more:\n\(found.joined(separator: "\n"))") }
    }

    /// The file under a disk: qcow2 has its name in the header, VMDK in a text near the beginning. Works while the disk is in use.
    /// `name` is what the disk says; without "/" in front it counts from the folder of the disk.
    static func base(of disk: URL) -> (name: String, path: String)? {
        guard ["qcow2", "vmdk", "partial"].contains(disk.pathExtension.lowercased()), let file = try? FileHandle(forReadingFrom: disk) else { return nil }
        defer { try? file.close() }
        guard let head = try? file.read(upToCount: 65536), head.count >= 20 else { return nil }
        var data: Data?
        if head.prefix(4) == Data([0x51, 0x46, 0x49, 0xfb]) {
            let offset = head[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, length = head[16..<20].reduce(0) { $0 << 8 | Int($1) }
            if offset > 0, (1...1023).contains(length), (try? file.seek(toOffset: offset)) != nil { data = try? file.read(upToCount: length) }
        } else if let start = head.range(of: Data("parentFileNameHint=\"".utf8)), let end = head[start.upperBound...].firstIndex(of: 0x22) { data = head[start.upperBound..<end] }
        guard let name = data.flatMap({ String(data: $0, encoding: .utf8) }), !name.isEmpty, !name.hasPrefix("json:"), !name.contains("://") else { return nil }
        return (name, resolve(name, from: disk))
    }
    private static func resolve(_ name: String, from disk: URL) -> String {
        name.hasPrefix("/") ? name : URL(fileURLWithPath: real(disk.deletingLastPathComponent().path) + "/" + name).standardizedFileURL.path
    }

    /// The name of its base image that a disk must get when the VM is in `target`. Nil: what it says stays right.
    /// `movesWith`: a base image in this folder goes along. Its name then counts from the disk, such as "../base.vhd", and is right wherever the folder is.
    private func newBase(of place: String, in target: URL, movesWith: Bool) -> String? {
        guard let base = Self.base(of: folder.appendingPathComponent(place)) else { return nil }
        let own = movesWith ? inside(base.path) : nil, depth = place.split(separator: "/").count - 1
        if real(Self.resolve(base.name, from: target.appendingPathComponent(place))) == real(own.map { target.path + $0 } ?? base.path) { return nil }
        return own.map { (depth > 0 ? String(repeating: "../", count: depth) : "./") + $0.dropFirst() } ?? base.path
    }

    /// Changes the name of the base image in the header of a disk. Only for a copy that WVM made.
    private func rebase(_ disk: URL, to base: String) throws {
        let name = disk.lastPathComponent.replacingOccurrences(of: ".partial", with: ""), info = try run(home.imageTool.path, ["info", "--output=json", "-f", "qcow2", disk.path])
        let json = (try? JSONSerialization.jsonObject(with: Data(info.output.utf8))) as? [String: Any]
        guard info.status == 0, let format = json?["backing-filename-format"] as? String ?? DiskFormat(file: URL(fileURLWithPath: base))?.tool else {
            throw WVMError("\(name) is based on another file, and WVM cannot tell it the new place of that file. Convert the disk first.")
        }
        let made = try run(home.imageTool.path, ["rebase", "-u", "-f", "qcow2", "-F", format, "-b", base, disk.path])
        guard made.status == 0, Self.base(of: disk)?.name == base else { throw WVMError("Cannot change the base image of \(name): \(made.output)") }
    }

    /// Refuses a disk that is in use, or that has its data in another file: the clone would write to the same one.
    private func requireWhole(_ place: String) throws {
        let file = folder.appendingPathComponent(place)
        guard let info = Self.info(file) else { throw WVMError("A disk of \(name) is missing: \(file.path)") }
        guard info.kind == .file else { throw WVMError("\(file.path) is a link to another place, so WVM cannot clone it.") }
        if let other = Processes.using(file.path).first { throw WVMError("Another program is using \(file.path): \(Processes.path(of: other) ?? "process \(other)"). Close it first.") }
        try requireOneFile(file, before: "clone the VM")
    }
    /// A copy of a disk that has its data in another file would share that file with the original.
    func requireOneFile(_ file: URL, before action: String) throws {
        let handle = try FileHandle(forReadingFrom: file), head = try handle.read(upToCount: 80) ?? Data()
        try? handle.close()
        let isQcow = head.count == 80 && head.prefix(4) == Data([0x51, 0x46, 0x49, 0xfb]) && head[7] >= 3
        if head.starts(with: Data("# Disk DescriptorFile".utf8)) || isQcow && head[79] & 4 != 0 { throw WVMError("\(file.lastPathComponent) consists of more than one file. Convert it first, then \(action).") }
    }

    // MARK: Files

    struct Item: Equatable {
        enum Kind { case file, folder, link, other }
        var place: String
        let kind: Kind, drive: dev_t, number: ino_t, size: Int64, used: Int64, changed: Double
    }
    static func info(_ file: URL) -> Item? {
        var info = stat()
        guard lstat(file.path, &info) == 0 else { return nil }
        let kind: Item.Kind = switch info.st_mode & S_IFMT { case S_IFREG: .file; case S_IFDIR: .folder; case S_IFLNK: .link; default: .other }
        return Item(place: "", kind: kind, drive: info.st_dev, number: info.st_ino, size: kind == .file ? info.st_size : 0, used: Int64(info.st_blocks) * 512,
                    changed: kind == .folder ? 0 : Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }
    private func item(at place: String) -> Item? {
        var item = Self.info(folder.appendingPathComponent(place))
        item?.place = place
        return item
    }

    /// Everything in the folder but sockets. A folder that cannot be read is an error, or a move would lose it.
    private func contents() throws -> [Item] {
        var all: [Item] = [], open = [""]
        while let place = open.popLast() {
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path + place).sorted()
            for name in names where !(name.hasPrefix("._") && names.contains(String(name.dropFirst(2)))) { // attributes of the other file, on drives that have none
                guard let item = item(at: "\(place)/\(name)"), item.kind != .other else { continue }
                if item.kind == .folder { open.append(item.place) }
                all.append(item)
            }
        }
        return all
    }

    static func makeFolder(_ folder: URL) throws {
        guard mkdir(folder.path, 0o755) == 0 else { throw WVMError("Cannot create \(folder.path): \(String(cString: strerror(errno)))") }
    }

    /// Does not replace what is there, except the same file in other letters.
    private static func rename(_ old: URL, _ new: URL) throws {
        if info(new).map({ $0.number == info(old)?.number }) != true, renamex_np(old.path, new.path, UInt32(RENAME_EXCL)) == 0 { return }
        guard info(new) == nil || info(new)?.number == info(old)?.number else { throw WVMError("\(new.path) already exists.") }
        guard Darwin.rename(old.path, new.path) == 0 else { throw WVMError("Cannot rename \(old.path): \(String(cString: strerror(errno)))") }
    }

    /// Clones the items into the folder, or copies them where macOS cannot clone. Everything is on the drive when this returns.
    private func transfer(_ items: [Item], to target: URL, progress: DiskImage.Progress) throws {
        let files = FileManager.default, drive = try target.resourceValues(forKeys: [.volumeSupportsFileCloningKey, .volumeSupportsSparseFilesKey, .volumeAvailableCapacityForImportantUsageKey])
        let clones = Self.info(folder.resolvingSymlinksInPath())?.drive == Self.info(target)?.drive && drive.volumeSupportsFileCloning == true
        if !clones {
            let needed = items.reduce(Int64(0)) { $0 + (drive.volumeSupportsSparseFiles == true ? min($1.used, $1.size) : $1.size) }
            var system = statfs()
            let free = max(statfs(target.path, &system) == 0 ? Int64(system.f_bavail) * Int64(system.f_bsize) : 0, drive.volumeAvailableCapacityForImportantUsage ?? 0)
            guard needed + 1 << 30 <= free else { throw WVMError("\(name) needs \(Text.bytes(needed)) there, and the drive has only \(Text.bytes(free)) free. WVM keeps 1 GB of it free.") }
        }
        let total = max(1, Double(items.reduce(0) { $0 + $1.size }))
        var done = 0.0, told = 0.0
        progress(0)
        for item in items {
            let source = folder.appendingPathComponent(item.place), result = target.appendingPathComponent(item.place)
            switch item.kind {
            case .folder: try files.createDirectory(at: result, withIntermediateDirectories: true)
            case .link:
                try files.copyItem(at: source, to: result)
                guard files.fileExists(atPath: source.path) == files.fileExists(atPath: result.path) else { throw WVMError("The link \(source.path) would not lead to its file any more. Remove it first.") }
            default:
                try files.createDirectory(at: result.deletingLastPathComponent(), withIntermediateDirectories: true)
                if !clones || clonefile(source.path, result.path, 0) != 0 {
                    try Self.copyBytes(source, to: result) { at in
                        let now = (done + Double(at)) / total
                        if now - told >= 0.002 { told = now; progress(min(now, 1)) }
                    }
                }
                guard Self.info(result)?.size == item.size else { throw WVMError("The copy of \(source.lastPathComponent) is not complete.") }
            }
            done += Double(item.size)
        }
        let folder = open(target.path, O_RDONLY)
        if folder >= 0 { _ = fcntl(folder, F_FULLFSYNC); close(folder) } // the drive empties its own memory as well
        progress(1)
    }

    /// Copies one file with its attributes. Holes stay holes, so that a disk of 128 GB with 20 GB in it needs 20 GB.
    static func copyBytes(_ source: URL, to target: URL, block: Int = 8 << 20, done: (Int64) -> Void) throws {
        func failed(_ what: String) -> WVMError { WVMError(errno == ENOSPC ? "The drive is full." : errno == EFBIG ? "\(source.lastPathComponent) is too large for that drive. A drive in the format ExFAT or APFS can hold it." : "Cannot \(what): \(String(cString: strerror(errno)))") }
        let input = open(source.path, O_RDONLY)
        guard input >= 0 else { throw failed("read \(source.path)") }
        defer { close(input) }
        let output = open(target.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard output >= 0 else { throw failed("write \(target.path)") }
        defer { close(output) }
        for file in [input, output] { _ = fcntl(file, F_NOCACHE, 1) } // or a large disk pushes everything else out of memory
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: block, alignment: 16384), size = lseek(input, 0, SEEK_END)
        defer { buffer.deallocate() }
        var at: off_t = 0
        while at < size {
            if Task.isCancelled { throw CancellationError() }
            let data = lseek(input, at, SEEK_DATA)
            if data < 0, errno == ENXIO { break } // only a hole is left
            if data > at { at = data; done(at); continue }
            let hole = lseek(input, at, SEEK_HOLE), end = hole > at ? hole : size // some drives know no holes
            let count = pread(input, buffer, Int(min(off_t(block), end - at)), at)
            guard count > 0 else { if count < 0, errno == EINTR { continue }; throw count == 0 ? WVMError("\(source.path) became shorter while it was copied.") : failed("read \(source.path)") }
            var written = 0
            while written < count {
                let part = pwrite(output, buffer + written, count - written, at + off_t(written))
                if part < 0 { if errno == EINTR { continue }; throw failed("write \(target.path)") }
                written += part
            }
            at += off_t(count)
            done(at)
        }
        if lseek(output, 0, SEEK_END) < size { guard ftruncate(output, size) == 0 else { throw failed("write \(target.path)") } }
        copyfile(source.path, target.path, nil, copyfile_flags_t(COPYFILE_METADATA)) // dates and tags; a drive that has none is fine
        guard fsync(output) == 0 else { throw failed("write \(target.path)") }
    }
}

/// One spelling for each file: without links, in the letters that the drive has for it. What does not exist stays as it is.
private func real(_ path: String) -> String {
    var url = URL(fileURLWithPath: path).standardizedFileURL, rest: [String] = []
    while url.path != "/" {
        if let found = (try? url.resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath { return NSString.path(withComponents: [found] + rest) }
        rest.insert(url.lastPathComponent, at: 0)
        url.deleteLastPathComponent()
    }
    return NSString.path(withComponents: ["/"] + rest)
}

private extension SettingKey { var isPath: Bool { switch kind { case .path, .folder: true; default: false } } }

extension Home {
    /// The name as the VM will have it, or what is wrong with it.
    static func checkName(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"), !["runtime", "shared"].contains(name.lowercased()),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.union(.newlines).contains) else { throw WVMError("\"\(name)\" cannot be the name of a VM. Choose another name.") }
        guard name.utf8.count <= 200 else { throw WVMError("This name is too long. Choose a shorter one.") } // a file name holds 255 bytes, and WVM adds to it
        return name
    }
}
