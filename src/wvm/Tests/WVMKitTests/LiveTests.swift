import XCTest
@testable import WVMKit

/// Clone, rename and move, with small files in place of disks.
final class MoveTests: XCTestCase {
    var home: Home!, top: URL!
    let files = FileManager.default

    override func setUpWithError() throws {
        top = files.temporaryDirectory.appendingPathComponent("wvm-move-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try files.createDirectory(at: top.appendingPathComponent("VMs/Shared"), withIntermediateDirectories: true)
        try files.createDirectory(at: top.appendingPathComponent("Other"), withIntermediateDirectories: true)
        home = Home(folder: top.appendingPathComponent("VMs"), runtime: top.appendingPathComponent("runtime"))
        try make("Tiny", "PORTS=\"3389:3389\"\n")
    }
    override func tearDownWithError() throws { try files.removeItem(at: top) }

    @discardableResult
    func make(_ name: String, _ settings: String = "", in place: URL? = nil) throws -> VM {
        let vm = VM(folder: (place ?? home.folder).appendingPathComponent(name), home: home)
        for part in ["disk", "firmware", "logs", "cache", "drivers", "backup"] { try files.createDirectory(at: vm.folder.appendingPathComponent(part), withIntermediateDirectories: true) }
        try "# My VM\nCPU=6\n\(settings)".write(to: vm.folder.appendingPathComponent("\(name).wvm"), atomically: true, encoding: .utf8)
        for (file, text) in ["disk/disk.qcow2": "disk of \(name)", "firmware/uefi-vars.fd": "uefi", "drivers/VMware-tools-windows.iso": "tools", "logs/engine.log": "log", "cache/screen.png": "picture", "backup/disk-2026-12-22.qcow2": "backup"] {
            try Data(text.utf8).write(to: vm.folder.appendingPathComponent(file))
        }
        if place != nil { try home.add(vm.folder) }
        return vm
    }
    func write(_ text: String, _ path: String) throws -> String { try Data(text.utf8).write(to: URL(fileURLWithPath: path)); return path }
    func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }
    /// Everything in a folder, to see that a failure has changed nothing.
    func state(_ folder: URL) throws -> [String: String] {
        try files.subpathsOfDirectory(atPath: folder.path).reduce(into: [:]) { $0[$1] = text(folder.appendingPathComponent($1)) ?? "" }
    }
    /// A disk with only the header that names a base image.
    func disk(on base: String) -> Data {
        var disk = Data([0x51, 0x46, 0x49, 0xfb, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0x40, 0, 0, 0, UInt8(base.utf8.count)])
        disk += Data(repeating: 0, count: 0x40 - disk.count) + Data(base.utf8) + Data(repeating: 0, count: 100)
        return disk
    }

    // MARK: Clone

    func testClones() throws {
        let vm = try home.vm(named: "tiny"), own = try write("two", vm.folder.path + "/disk/data.vhdx"), other = try write("three", top.path + "/Other/big.vhdx"), cd = try write("iso", vm.folder.path + "/Setup.iso")
        try vm.change([(.find("DISK2"), other), (.find("DISK3"), own), (.find("INSTALL_CD"), cd), (.find("NOTES"), "for tests"), (.find("IMAGE"), "/Volumes/X/win.vhd")])
        XCTAssertEqual(vm.disksOutside.map(\.path), [other])
        let before = try state(vm.folder), seen = Seen()
        let copy = try vm.clone(as: " Second ") { seen.add($0) }
        XCTAssertEqual(copy.folder.path, home.folder.path + "/Second"); XCTAssertEqual(try home.vms().map(\.name), ["Second", "Tiny"]); XCTAssertEqual(home.added, [])
        XCTAssertEqual(try state(vm.folder), before); XCTAssertEqual(seen.all.first, 0); XCTAssertEqual(seen.all.last, 1)
        XCTAssertEqual(try files.subpathsOfDirectory(atPath: copy.folder.path).filter { !files.isFolder(copy.folder.path + "/" + $0) }.sorted(),
                       ["Second.wvm", "Setup.iso", "disk/data.vhdx", "disk/disk.qcow2", "drivers/VMware-tools-windows.iso", "firmware/uefi-vars.fd"]) // no backups, cache, logs
        let settings = try copy.settings()
        XCTAssertEqual(settings["DISK2"], ""); XCTAssertEqual(settings["DISK3"], copy.folder.path + "/disk/data.vhdx"); XCTAssertEqual(settings["INSTALL_CD"], copy.folder.path + "/Setup.iso")
        XCTAssertEqual(settings["IMAGE"], "/Volumes/X/win.vhd"); XCTAssertEqual(settings["NOTES"], "for tests"); XCTAssertEqual(settings["CPU"], "6"); XCTAssertEqual(settings["PORTS"], "3390:3389")
        XCTAssertNotNil(try XCTUnwrap(settings["MAC"]).range(of: "^52:54:00(:[0-9a-f]{2}){3}$", options: .regularExpression)); XCTAssertNil(settings["SHARED_FOLDER"])
        XCTAssertNotEqual(try vm.clone(as: "Third").settings()["MAC"], settings["MAC"])
        try Data("changed".utf8).write(to: copy.disk); XCTAssertEqual(text(vm.disk), "disk of Tiny")
    }

    /// Settings written by hand can spell a path in other letters, or go through a link.
    func testKnowsItsFilesByAnySpelling() throws {
        let vm = try home.vm(named: "tiny"), link = top.appendingPathComponent("Link")
        for name in ["data.vhdx", "more.vhdx", "near.vhdx"] { _ = try write(name, vm.folder.path + "/disk/" + name) }
        try files.createSymbolicLink(at: link, withDestinationURL: vm.folder)
        try vm.change([(.find("DISK2"), home.folder.path + "/TINY/Disk/DATA.vhdx"), (.find("DISK3"), link.path + "/disk/more.vhdx"), (.find("INSTALL_CD"), "/private" + vm.folder.path + "/drivers/VMware-tools-windows.iso"), (.find("DISK4"), "disk/near.vhdx"), (.find("DISK5"), "../../Other/far.vhdx"), (.find("IMAGE"), "base.vhd")])
        XCTAssertEqual(vm.disksOutside.map(\.standardizedFileURL.path), [top.path + "/Other/far.vhdx"])
        let copy = try vm.clone(as: "Copy"); XCTAssertEqual(try copy.settings()["IMAGE"], vm.folder.path + "/base.vhd"); XCTAssertEqual(try copy.settings()["DISK5"], "")
        try copy.change([(.find("IMAGE"), "")]) // or the first VM has to stay
        let new = try vm.rename(to: "New"); XCTAssertEqual(try new.settings()["IMAGE"], new.folder.path + "/base.vhd"); XCTAssertEqual(try new.settings()["DISK5"], top.path + "/Other/far.vhdx")
        for new in [copy, new] {
            let settings = try new.settings()
            XCTAssertEqual(["DISK2", "DISK3", "DISK4", "INSTALL_CD"].map { settings[$0] }, ["disk/data.vhdx", "disk/more.vhdx", "disk/near.vhdx", "drivers/VMware-tools-windows.iso"].map { new.folder.path + "/" + $0 })
            XCTAssertEqual(new.extraDisks.prefix(3).map { text($0) }, ["data.vhdx", "more.vhdx", "near.vhdx"])
        }
    }

    func testClonesToAnotherFolder() throws {
        let vm = try home.vm(named: "tiny"), copy = try vm.clone(as: "Tiny", in: top.appendingPathComponent("Other"))
        XCTAssertEqual(home.added.map(\.path), [copy.folder.path]); XCTAssertEqual(try home.vms().count, 2)
        XCTAssertEqual(try copy.settings()["SHARED_FOLDER"], home.folder.path + "/Shared") // the same folder as before
        XCTAssertNil(try vm.settings()["SHARED_FOLDER"])
    }

    func testRefusesWrongClones() throws {
        let vm = try home.vm(named: "tiny"), before = try state(top)
        for name in ["", ".x", "a/b", "a:b", "Shared", "tiny", "TINY", "two\nlines", String(repeating: "x", count: 201)] { XCTAssertThrowsError(try vm.clone(as: name), name) }
        for place in ["Nowhere", "VMs/Tiny", "VMs/Tiny/disk", "VMs/Tiny/Tiny.wvm"] { XCTAssertThrowsError(try vm.clone(as: "New", in: top.appendingPathComponent(place)), place) }
        XCTAssertEqual(try state(top), before)
    }

    /// Whatever goes wrong, nothing new stays and nothing old is gone.
    func testAFailedCloneLeavesNothing() throws {
        let vm = try home.vm(named: "tiny")
        try vm.change([(.find("DISK2"), vm.folder.path + "/disk/gone.vhdx")])
        XCTAssertThrowsError(try vm.clone(as: "New")) { XCTAssertTrue($0.localizedDescription.contains("gone.vhdx")) }
        _ = try write("# Disk DescriptorFile\nRW 1 FLAT \"other-flat.vmdk\"", vm.folder.path + "/disk/split.vmdk"); try vm.change([(.find("DISK2"), vm.folder.path + "/disk/split.vmdk")])
        XCTAssertThrowsError(try vm.clone(as: "New")) { XCTAssertTrue($0.localizedDescription.contains("more than one file")) }
        try files.createSymbolicLink(atPath: vm.folder.path + "/disk/link.vhdx", withDestinationPath: "/etc/hosts"); try vm.change([(.find("DISK2"), vm.folder.path + "/disk/link.vhdx")])
        XCTAssertThrowsError(try vm.clone(as: "New")) { XCTAssertTrue($0.localizedDescription.contains("link")) }
        try vm.change([(.find("DISK2"), "")])
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: vm.firmware.path) // a file in the middle that cannot be read
        if (try? vm.clone(as: "New")) != nil { XCTAssertEqual(try home.vms().count, 2) } else { XCTAssertFalse(files.fileExists(atPath: home.folder.path + "/New")) }
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: vm.firmware.path)
        XCTAssertEqual(text(vm.disk), "disk of Tiny")
    }

    func testDoesNotTouchAVMInUse() throws {
        let vm = try home.vm(named: "tiny"), other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); other.arguments = ["-f", vm.disk.path]; other.standardOutput = FileHandle.nullDevice
        try other.run(); defer { other.terminate() }
        let end = Date().addingTimeInterval(5)
        while !Processes.using(vm.disk.path).contains(other.processIdentifier), Date() < end { usleep(20_000) }
        let before = try state(top)
        XCTAssertThrowsError(try vm.clone(as: "New")); XCTAssertThrowsError(try vm.rename(to: "New")); XCTAssertThrowsError(try vm.move(to: top.appendingPathComponent("Other")))
        XCTAssertEqual(try state(top), before)
    }

    // MARK: Rename and move

    func testRenames() throws {
        let vm = try home.vm(named: "tiny"), other = try write("three", top.path + "/Other/big.vhdx")
        try vm.change([(.find("DISK2"), other), (.find("DISK3"), vm.folder.path + "/disk/data.vhdx"), (.find("INSTALL_CD"), vm.folder.path + "/Setup.iso"), (.find("SHARED_FOLDER"), vm.folder.path + "/Files"), (.find("IMAGE"), vm.folder.path + "/base.vhd")])
        let new = try vm.rename(to: "Windows “11” ‘Oʻzbek’")
        XCTAssertFalse(files.fileExists(atPath: vm.folder.path)); XCTAssertEqual(try home.vms().map(\.folder.path), [new.folder.path])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: new.folder.path).filter { $0.hasSuffix(".wvm") }, [new.name + ".wvm"])
        let settings = try new.settings()
        XCTAssertEqual(settings["DISK2"], other); XCTAssertEqual(settings["DISK3"], new.folder.path + "/disk/data.vhdx"); XCTAssertEqual(settings["INSTALL_CD"], new.folder.path + "/Setup.iso")
        XCTAssertEqual(settings["SHARED_FOLDER"], new.folder.path + "/Files"); XCTAssertEqual(settings["IMAGE"], new.folder.path + "/base.vhd"); XCTAssertTrue(settings.text.hasPrefix("# My VM\nCPU=6\n"))
        XCTAssertEqual(text(new.disk), "disk of Tiny"); XCTAssertEqual(try new.listBackups().count, 1)
        XCTAssertEqual(try new.rename(to: new.name).folder.path, new.folder.path) // nothing to do
    }

    func testRenamesOnlyTheLetters() throws {
        let vm = try home.vm(named: "tiny")
        try vm.change([(.find("DISK2"), vm.folder.path + "/disk/disk.qcow2")])
        let new = try vm.rename(to: "TINY")
        XCTAssertEqual(try files.contentsOfDirectory(atPath: home.folder.path).sorted(), ["Shared", "TINY"])
        XCTAssertEqual(try files.contentsOfDirectory(atPath: new.folder.path).filter { $0.hasSuffix(".wvm") }, ["TINY.wvm"]); XCTAssertEqual(try new.settings()["DISK2"], new.folder.path + "/disk/disk.qcow2")
    }

    func testRenamesAVMOfTheFirstVersion() throws {
        let vm = try home.vm(named: "tiny")
        try files.createDirectory(at: vm.folder.appendingPathComponent("config"), withIntermediateDirectories: true)
        try files.moveItem(at: vm.settingsFile, to: vm.folder.appendingPathComponent("config/settings.conf"))
        let new = try vm.rename(to: "New")
        XCTAssertEqual(new.settingsFile.lastPathComponent, "New.wvm"); XCTAssertEqual(try new.settings()["CPU"], "6"); XCTAssertFalse(files.fileExists(atPath: new.folder.path + "/config"))
    }

    func testTheListFollows() throws {
        let vm = try make("Far", in: top.appendingPathComponent("Other")), third = top.appendingPathComponent("Third"); try files.createDirectory(at: third, withIntermediateDirectories: true)
        let new = try vm.rename(to: "Farther")
        XCTAssertEqual(home.added.map(\.path), [new.folder.path])
        let moved = try new.move(to: third)
        XCTAssertEqual(home.added.map(\.path), [third.path + "/Farther"]); XCTAssertEqual(text(moved.disk), "disk of Far")
        let back = try moved.move(to: home.folder)
        XCTAssertEqual(home.added, []); XCTAssertEqual(try home.vms().map(\.name), ["Farther", "Tiny"]); XCTAssertNil(try back.settings()["SHARED_FOLDER"])
        let gone = try home.vm(named: "tiny").move(to: third)
        XCTAssertEqual(home.added.map(\.path), [gone.folder.path]); XCTAssertEqual(try gone.settings()["SHARED_FOLDER"], home.folder.path + "/Shared")
    }

    func testRefusesWrongPlaces() throws {
        let vm = try home.vm(named: "tiny"); try make("Next")
        _ = try write("x", home.folder.path + "/File"); try files.createDirectory(at: top.appendingPathComponent("Other/tiny"), withIntermediateDirectories: true)
        try files.createSymbolicLink(at: home.folder.appendingPathComponent("Link"), withDestinationURL: vm.folder)
        let before = try state(top)
        for name in ["Next", "NEXT", "File", "Shared", "../x", ""] { XCTAssertThrowsError(try vm.rename(to: name), name) }
        for place in ["VMs", "VMs/Next", "VMs/Tiny/disk", "Other", "Nowhere", "VMs/File"] { XCTAssertThrowsError(try vm.move(to: top.appendingPathComponent(place)), place) }
        XCTAssertThrowsError(try VM(folder: home.folder.appendingPathComponent("Link"), home: home).move(to: top))
        XCTAssertEqual(try state(top), before); XCTAssertEqual(home.added, [])
    }

    func testNamesTheVMsThatWouldBreak() throws {
        let vm = try home.vm(named: "tiny"), base = try write("base", vm.folder.path + "/base.vhd")
        let middle = top.appendingPathComponent("Other/middle.qcow2"); try disk(on: base).write(to: middle)
        let first = try make("By disk"), second = try make("By setting", "DISK4=\"\(base)\"\n"), third = try make("By backup")
        try disk(on: middle.path).write(to: first.disk); try disk(on: "../../Tiny/base.vhd").write(to: third.backups.appendingPathComponent("disk-2026-12-22.qcow2"))
        let before = try state(top)
        for action in [{ _ = try vm.rename(to: "New") }, { _ = try vm.move(to: self.top.appendingPathComponent("Other")) }] {
            XCTAssertThrowsError(try action()) { error in for name in [first, second, third].map(\.name) { XCTAssertTrue(error.localizedDescription.contains("\(name) needs \(base)"), error.localizedDescription) } }
        }
        XCTAssertEqual(try state(top), before)
        XCTAssertNoThrow(try first.rename(to: "Free")) // nobody needs this one
    }

    /// The folder cannot be renamed because the one around it is read-only: every step before that is taken back.
    func testAFailedRenameChangesNothing() throws {
        let vm = try make("Far", "DISK2=\"\(top.path)/Other/Far/disk/disk.qcow2\"\n", in: top.appendingPathComponent("Other")), before = try state(top)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: top.path + "/Other")
        defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: top.path + "/Other") }
        XCTAssertThrowsError(try vm.rename(to: "New")); XCTAssertThrowsError(try vm.rename(to: "FAR")); XCTAssertThrowsError(try vm.move(to: home.folder))
        XCTAssertEqual(try state(top), before); XCTAssertEqual(home.added.map(\.path), [vm.folder.path])
    }

    // MARK: With qemu-img and another drive

    func tool() throws {
        let stage = try runtimeForTests(), bin = home.runtime.appendingPathComponent("bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        try files.copyItem(at: stage.appendingPathComponent("bin/qemu-img"), to: home.imageTool)
        try? files.createSymbolicLink(at: home.runtime.appendingPathComponent("lib"), withDestinationURL: stage.appendingPathComponent("lib"))
    }
    func image(_ arguments: String...) throws { let made = try WVMKit.run(home.imageTool.path, arguments); XCTAssertEqual(made.status, 0, made.output) }

    /// A base image in the folder of its VM: the disks have its path in them, and it changes.
    func testABaseImageInTheFolderGoesAlong() throws {
        try tool()
        let vm = try home.vm(named: "tiny"), base = vm.folder.path + "/base.vhd", backup = vm.backups.path + "/disk-2026-12-22.qcow2"
        try files.removeItem(at: vm.disk); try files.removeItem(atPath: backup)
        try image("create", "-q", "-f", "vpc", base, "64M")
        for file in [vm.disk.path, backup] { try image("create", "-q", "-f", "qcow2", "-b", base, "-F", "vpc", file) }
        try vm.change([(.find("IMAGE"), base)])
        let new = try vm.rename(to: "New"), now = new.folder.path + "/base.vhd"
        XCTAssertEqual(new.baseImage, now); XCTAssertEqual(VM.base(of: URL(fileURLWithPath: new.backups.path + "/disk-2026-12-22.qcow2"))?.path, now); XCTAssertEqual(try new.settings()["IMAGE"], now)
        try image("check", "-q", new.disk.path)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: new.folder.path + "/disk"), ["disk.qcow2"]); XCTAssertEqual(try files.contentsOfDirectory(atPath: new.backups.path), ["disk-2026-12-22.qcow2"])
        // The clone keeps the base image of the first VM, which then has to stay.
        let copy = try new.clone(as: "Copy")
        XCTAssertEqual(copy.baseImage, now); XCTAssertThrowsError(try new.rename(to: "Again")) { XCTAssertTrue($0.localizedDescription.contains("Copy needs \(now)")) }
    }

    func testANameThatCountsFromTheDisk() throws {
        try tool()
        let vm = try home.vm(named: "tiny"), base = top.path + "/Other/base.qcow2"
        try files.removeItem(at: vm.disk); try image("create", "-q", "-f", "qcow2", base, "64M")
        try image("create", "-q", "-f", "qcow2", "-b", "../../../Other/base.qcow2", "-F", "qcow2", vm.disk.path)
        let new = try vm.rename(to: "New"); XCTAssertEqual(VM.base(of: new.disk)?.name, "../../../Other/base.qcow2")
        XCTAssertTrue(try new.status(measure: 0).imageConnected) // the name does not count from the folder of this program
        let deep = top.appendingPathComponent("Other/a/b"); try files.createDirectory(at: deep, withIntermediateDirectories: true)
        XCTAssertEqual(try new.clone(as: "Copy", in: deep).baseImage, base)
        let moved = try new.move(to: deep); XCTAssertEqual(moved.baseImage, base); try image("check", "-q", moved.disk.path)
    }

    /// A small drive in a file, with its own Trash.
    func drive(_ name: String, _ format: String = "APFS", megabytes: Int = 3000) throws -> URL {
        let place = top.appendingPathComponent(name), file = top.appendingPathComponent("\(name).sparseimage")
        try files.createDirectory(at: place, withIntermediateDirectories: true)
        guard try WVMKit.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "\(megabytes)m", "-type", "SPARSE", "-fs", format, "-volname", name, file.path]).status == 0 else { throw XCTSkip("no drive") }
        let made = try WVMKit.run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", place.path, file.path])
        guard made.status == 0 else { throw XCTSkip("no drive: \(made.output)") }
        addTeardownBlock { _ = try? WVMKit.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", place.path]) }
        return place
    }

    func testMovesToAnotherDriveAndBack() throws {
        for format in ["APFS", "ExFAT"] {
            let away = try drive("Drive \(format)", format), vm = try make("Traveller", in: away)
            // 300 MB for Windows, 9 MB on the Mac
            let handle = try FileHandle(forWritingTo: vm.disk); try handle.seek(toOffset: format == "APFS" ? 300 << 20 : 20 << 20); try handle.write(contentsOf: Data((0..<9 << 20).map { UInt8(truncatingIfNeeded: $0 &* 31 >> 3) })); try handle.close()
            try files.createSymbolicLink(atPath: vm.folder.path + "/logs/link", withDestinationPath: "/etc/hosts")
            let hash = try WVMKit.run("/usr/bin/shasum", [vm.disk.path]).output.prefix(40), size = vm.disk.size, before = try files.subpathsOfDirectory(atPath: vm.folder.path).filter { !$0.contains("._") }.sorted(), seen = Seen()
            let new = try vm.move(to: home.folder) { seen.add($0) }
            XCTAssertEqual(new.folder.path, home.folder.path + "/Traveller"); XCTAssertEqual(home.added, []); XCTAssertEqual(try home.vms().map(\.name), ["Tiny", "Traveller"])
            XCTAssertEqual(try files.subpathsOfDirectory(atPath: new.folder.path).sorted(), before); XCTAssertEqual(new.disk.size, size); XCTAssertEqual(try WVMKit.run("/usr/bin/shasum", [new.disk.path]).output.prefix(40), hash)
            if format == "APFS" { XCTAssertLessThan(try XCTUnwrap(VM.info(new.disk)).used, 20 << 20) }
            XCTAssertFalse(files.fileExists(atPath: vm.folder.path)); XCTAssertEqual(seen.all, seen.all.sorted()); XCTAssertEqual(seen.all.last, 1); XCTAssertGreaterThan(seen.all.count, 3)
            XCTAssertTrue(try files.subpathsOfDirectory(atPath: away.path + "/.Trashes/\(getuid())").contains { $0.hasSuffix("Traveller/disk/disk.qcow2") })
            // A clone on the other drive is a real copy.
            let copy = try new.clone(as: "Copy", in: away)
            XCTAssertEqual(try WVMKit.run("/usr/bin/shasum", [copy.disk.path]).output.prefix(40), hash); XCTAssertEqual(try copy.settings()["SHARED_FOLDER"], home.folder.path + "/Shared")
            home.added = []; try files.removeItem(at: new.folder)
        }
    }

    func testStopsWithoutATrace() async throws {
        let away = try drive("Small", megabytes: 1400), vm = try make("Large", in: away)
        try files.removeItem(at: vm.disk); FileManager.default.createFile(atPath: vm.disk.path, contents: Data(count: 200 << 20))
        // Cancelled
        let home = home!, task = Task.detached { () -> String in
            do { _ = try vm.move(to: home.folder) { if $0 > 0.1 { withUnsafeCurrentTask { $0?.cancel() } } }; return "moved" } catch is CancellationError { return "cancelled" } catch { return error.localizedDescription }
        }
        let result = await task.value
        XCTAssertEqual(result, "cancelled"); XCTAssertFalse(files.fileExists(atPath: home.folder.path + "/Large")); XCTAssertEqual(vm.disk.size, 200 << 20); XCTAssertEqual(home.added.map(\.path), [vm.folder.path])
        // No room: 1 GB must stay free
        let tiny = try home.vm(named: "tiny"); try files.removeItem(at: tiny.disk)
        XCTAssertEqual(try WVMKit.run("/usr/sbin/mkfile", ["400m", tiny.disk.path]).status, 0)
        XCTAssertThrowsError(try tiny.clone(as: "New", in: away)) { XCTAssertTrue($0.localizedDescription.contains("free"), $0.localizedDescription) }
        XCTAssertThrowsError(try tiny.move(to: away)); XCTAssertFalse(files.fileExists(atPath: away.path + "/New")); XCTAssertFalse(files.fileExists(atPath: away.path + "/Tiny")); XCTAssertTrue(files.fileExists(atPath: tiny.disk.path))
    }
}

private extension FileManager { func isFolder(_ path: String) -> Bool { var yes: ObjCBool = false; return fileExists(atPath: path, isDirectory: &yes) && yes.boolValue } }
private final class Seen: @unchecked Sendable {
    private let lock = NSLock(); private var list: [Double] = []
    func add(_ value: Double) { lock.withLock { list.append(value) } }
    var all: [Double] { lock.withLock { list } }
}

/// A complete runtime (bin, lib, pc-bios, WVM.app, templates), such as .build/stage of the project.
private func runtimeForTests() throws -> URL {
    guard let path = ProcessInfo.processInfo.environment["WVM_TEST_RUNTIME"], !path.isEmpty else { throw XCTSkip("Set WVM_TEST_RUNTIME to a runtime folder, such as .build/stage") }
    return URL(fileURLWithPath: path)
}

/// What WVM asks of QEMU, with a small server in its place that can be in states which are hard to reach.
final class ControlTests: XCTestCase {
    var folder: URL!, server: Process!
    override func setUpWithError() throws { folder = FileManager.default.temporaryDirectory.appendingPathComponent("w-\(UUID().uuidString.prefix(8))"); try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDownWithError() throws { server?.terminate(); try FileManager.default.removeItem(at: folder) }

    /// Answers with `code`, which sees q (the command), a (its arguments), S (the state) and n (how often it was asked), and writes down every command.
    func serve(_ code: String) throws -> QMP {
        let program = """
        import socket,sys,json,os
        os.chdir(sys.argv[1]); s=socket.socket(socket.AF_UNIX); s.bind('q'); s.listen(1); print('ready',flush=True)
        S={'status':'running'}; n={}; c,_=s.accept(); c.sendall(b'{"QMP": {}}\\r\\n')
        for line in c.makefile():
            m=json.loads(line); q=m['execute']; a=m.get('arguments',{}); n[q]=n.get(q,0)+1; r={'return':{}}
            open('log','a').write(q+(' '+json.dumps(a,sort_keys=True) if a else '')+'\\n')
            if q=='query-status': r={'return':dict(S)}
        \(code.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n"))
            c.sendall((json.dumps(r)+'\\r\\n').encode())
        """
        server = Process(); let out = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); server.arguments = ["-I", "-c", program, folder.path]; server.standardOutput = out
        try server.run()
        _ = out.fileHandleForReading.availableData
        return try QMP(path: folder.appendingPathComponent("q").path, timeout: 5)
    }
    var asked: [String] { ((try? String(contentsOf: folder.appendingPathComponent("log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).filter { $0 != "qmp_capabilities" && $0 != "query-status" } }

    let locked = "r={'error':{'desc':\"Device 'cd' is locked and force was not specified, wait for tray to open and try again\"}}"

    func testAsksWindowsToLetTheCDGo() throws {
        let qmp = try serve("if q=='eject' and not a['force'] and n[q]<3: \(locked)")
        try VM.changeCD(qmp, to: "")
        XCTAssertEqual(asked, Array(repeating: #"eject {"force": false, "id": "cd"}"#, count: 3) + [#"blockdev-close-tray {"id": "cd"}"#])
    }
    func testTakesTheCDWhenWindowsDoesNotLetGo() throws {
        let qmp = try serve("if not a.get('force',True): \(locked)")
        try VM.changeCD(qmp, to: "/a b.iso", patience: 0.6)
        XCTAssertGreaterThan(asked.count, 2); XCTAssertEqual(asked.filter { $0.contains("\"force\": true") }, [#"blockdev-change-medium {"filename": "/a b.iso", "force": true, "format": "raw", "id": "cd", "read-only-mode": "read-only"}"#])
    }
    func testSaysWhenTheCDCannotBeChanged() throws {
        let qmp = try serve("if q=='eject': r={'error':{'desc':\"Device 'cd' not found\"}}\nif q=='blockdev-change-medium': r={'error':{'desc':'Could not open'}}")
        XCTAssertThrowsError(try VM.changeCD(qmp, to: "")) { XCTAssertTrue($0.localizedDescription.contains("older WVM")) }
        XCTAssertThrowsError(try VM.changeCD(qmp, to: "/x.iso")) { XCTAssertTrue($0.localizedDescription.contains("Could not open")) }
    }
    func testResumesFromEveryState() throws {
        let qmp = try serve("S.update({'full':{'status':'io-error'},'sleep':{'status':'suspended'}}.get(a.get('to'),{}))\nif q=='cont' and n[q]>1: S['status']='running'\nif q=='system_wakeup': S['status']='running'")
        try VM.resume(qmp, "Tiny"); XCTAssertEqual(asked, []) // it runs
        try qmp.command("test", ["to": "full"])
        XCTAssertTrue(try VM.activity(qmp).isOutOfSpace); XCTAssertTrue(try VM.activity(qmp).isPaused)
        XCTAssertThrowsError(try VM.resume(qmp, "Tiny", patience: 0)) { XCTAssertTrue($0.localizedDescription.contains("no space")) }
        XCTAssertNoThrow(try VM.resume(qmp, "Tiny", patience: 0))
        try qmp.command("test", ["to": "sleep"]); XCTAssertFalse(try VM.activity(qmp).isPaused)
        try VM.resume(qmp, "Tiny"); XCTAssertEqual(asked.last, "system_wakeup")
    }
    func testCountsDisksOnly() throws {
        let qmp = try serve("if q=='query-blockstats': r={'return':[{'device':d,'stats':{'rd_bytes':b,'wr_bytes':b*2}} for d,b in [('pflash1',7),('system',2**40),('disk3',5),('cd1',100)]]+[{'stats':{}}]}")
        let activity = try VM.activity(qmp)
        XCTAssertEqual(activity.read, 1 << 40 + 5); XCTAssertEqual(activity.written, 2 << 40 + 10); XCTAssertFalse(activity.isPaused)
    }
    /// QEMU without a PC does not feel the power button, like a Windows that asks to save.
    func testSwitchesOffWhileWindowsRefuses() throws {
        let runtime = try runtimeForTests(), vm = VM(folder: folder, home: Home(folder: folder.deletingLastPathComponent(), runtime: runtime))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("cache"), withIntermediateDirectories: true)
        server = Process(); server.executableURL = runtime.appendingPathComponent("WVM.app/Contents/MacOS/WVM"); server.currentDirectoryURL = folder
        server.environment = ["DYLD_LIBRARY_PATH": runtime.appendingPathComponent("lib").path]; server.standardError = FileHandle.nullDevice
        server.arguments = ["-L", runtime.appendingPathComponent("pc-bios").path, "-machine", "none", "-nodefaults", "-display", "none", "-qmp", "unix:cache/vm.qmp,server,nowait"]
        try server.run()
        let end = Date().addingTimeInterval(20)
        while (try? QMP(path: vm.controlSocket, timeout: 1)) == nil, Date() < end { usleep(100_000) }
        let stopped = expectation(description: "stop returns")
        Thread.detachNewThread { XCTAssertEqual(try? vm.stop(timeout: 30), true); stopped.fulfill() }
        Thread.sleep(forTimeInterval: 1); XCTAssertTrue(vm.isRunning)
        XCTAssertTrue(try vm.cutPower())
        wait(for: [stopped], timeout: 5)
    }
}

/// A real VM with an empty disk, which stops where UEFI says that there is no system. Without a window, sound or internet:
/// WVM_TEST_RUNTIME=/path/to/.build/stage swift test --filter LiveTests
final class LiveTests: XCTestCase {
    func testControlsARunningVM() throws {
        let files = FileManager.default, stage = try runtimeForTests(), top = files.temporaryDirectory.appendingPathComponent("wvm-live-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try files.createDirectory(at: top, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: top) }
        // The runtime may be older than the script here.
        let runtime = top.appendingPathComponent("runtime"), app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../app").standardizedFileURL
        XCTAssertEqual(clonefile(stage.path, runtime.path, 0), 0)
        for (file, place) in [("start-vm", "bin/start-vm"), ("settings.conf", "templates/settings.conf")] { try files.removeItem(at: runtime.appendingPathComponent(place)); try files.copyItem(at: app.appendingPathComponent(file), to: runtime.appendingPathComponent(place)) }
        setenv("WVM_DISPLAY", "none", 1); setenv("WVM_PASTEBOARD", "wvm-test", 1)
        let home = Home(folder: top.appendingPathComponent("VMs"), runtime: runtime)
        let vm = try home.create(name: "Tiny, live", from: .empty(.init(gigabytes: 32)), changes: [(.find("RAM_MB"), "2048"), (.find("CPU"), "1"), (.find("NETWORK"), "isolated"), (.find("SOUND"), "off")])
        XCTAssertEqual(truncate(vm.disk.path, 40 << 20), 0) // or WVM takes it for a new PC and presses keys for Windows Setup
        let cds = ["one, a.iso", "two.ISO"].map { top.appendingPathComponent($0) }
        for cd in cds { try Data(count: 1 << 20).write(to: cd) }
        func drive() throws -> String? { // what QEMU has in the drive
            let all = try vm.control().command("query-block") as? [[String: Any]], cd = all?.first { $0["device"] as? String == "cd1" }
            XCTAssertEqual(cd?["tray_open"] as? Bool, false)
            if let inserted = cd?["inserted"] as? [String: Any] { XCTAssertEqual(inserted["ro"] as? Bool, true) }
            return (cd?["inserted"] as? [String: Any])?["file"] as? String
        }

        // Off
        for action in [vm.pause, vm.resume, vm.reset, vm.pressCtrlAltDelete, { try vm.connectNetwork(false) }, { _ = try vm.activity() }] { XCTAssertThrowsError(try action()) { XCTAssertTrue($0.localizedDescription.contains("is off")) } }
        try vm.insertCD(cds[0]); XCTAssertEqual(try vm.settings()["INSTALL_CD"], cds[0].path)
        XCTAssertThrowsError(try vm.insertCD(top.appendingPathComponent("no.iso"))); XCTAssertThrowsError(try vm.insertCD(vm.disk)); XCTAssertEqual(try vm.settings()["INSTALL_CD"], cds[0].path)

        XCTAssertEqual(try vm.start(timeout: 40), .now)
        defer { Processes.using(vm.disk.path).forEach { kill($0, SIGTERM) } } // whatever fails, the VM ends
        let pid = try XCTUnwrap(vm.pid, "VM.pid has to compare with realpath(), or it does not see a VM in a folder under /private")
        XCTAssertEqual(try drive(), cds[0].path)

        // The window of the app, a menu and the command may all ask at once
        let failed = Seen()
        DispatchQueue.concurrentPerform(iterations: 40) { _ in do { _ = try vm.activity() } catch { failed.add(1) } }
        XCTAssertEqual(failed.all.count, 0)

        // Pause and reset
        XCTAssertFalse(try vm.activity().isPaused)
        try vm.pause(); try vm.pause(); XCTAssertTrue(vm.isPaused)
        XCTAssertThrowsError(try vm.pressCtrlAltDelete())
        try vm.screenshot(to: top.appendingPathComponent("paused.png"))
        let still = try XCTUnwrap(vm.use(of: pid)).cpu; Thread.sleep(forTimeInterval: 1); XCTAssertLessThan(try XCTUnwrap(vm.use(of: pid)).cpu - still, 0.3)
        try vm.resume(); try vm.resume(); XCTAssertFalse(vm.isPaused)
        try vm.pause(); try vm.reset(); XCTAssertFalse(vm.isPaused) // it was paused
        try vm.reset(); try vm.pressCtrlAltDelete(); XCTAssertEqual(vm.pid, pid)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertGreaterThan(try vm.activity().read, 0) // UEFI looked for something to start

        // CD: Windows has it at once, so nobody needs to hear about new settings
        Thread.sleep(forTimeInterval: 3)
        try vm.insertCD(cds[1]); XCTAssertEqual(try drive(), cds[1].path); XCTAssertEqual(try vm.settings()["INSTALL_CD"], cds[1].path)
        try vm.insertCD(nil); XCTAssertNil(try drive()); XCTAssertEqual(try vm.settings()["INSTALL_CD"], ""); try vm.insertCD(nil)
        try vm.pause(); try vm.insertCD(cds[0]); XCTAssertEqual(try drive(), cds[0].path); try vm.resume()
        XCTAssertFalse(vm.settingsAreNewer(than: pid))
        try vm.change([(.find("NOTES"), "x")]); try vm.insertCD(cds[1]); XCTAssertTrue(vm.settingsAreNewer(than: pid)) // those do need a restart

        // Network
        XCTAssertTrue(vm.isNetworkConnected); try vm.connectNetwork(false); XCTAssertFalse(vm.isNetworkConnected); try vm.reset(); XCTAssertFalse(vm.isNetworkConnected)
        try vm.connectNetwork(true); XCTAssertTrue(vm.isNetworkConnected); try vm.connectNetwork(false)

        for action in [{ _ = try vm.clone(as: "New") }, { _ = try vm.rename(to: "New") }, { _ = try vm.move(to: top) }] { XCTAssertThrowsError(try action()) { XCTAssertTrue($0.localizedDescription.contains("is running")) } }
        XCTAssertTrue(try vm.cutPower()); XCTAssertTrue(vm.isNetworkConnected)

        // The clone and the renamed VM start as well.
        let copy = try vm.clone(as: "Copy"); let new = try vm.rename(to: "Renamed")
        for one in [copy, new] { XCTAssertEqual(try one.start(timeout: 40), .now, one.name); XCTAssertTrue(try one.cutPower()) }
    }
}
