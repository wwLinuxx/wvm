import XCTest
@testable import WVMKit

/// What must not happen to somebody's data: two things at once, a step that fails, a file from somebody else.
extension MoveTests {
    /// A program that has the disk open, as a VM does that was started a moment ago.
    private func open(_ disk: URL) throws -> Process {
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); other.arguments = ["-f", disk.path]; other.standardOutput = FileHandle.nullDevice
        try other.run()
        let end = Date().addingTimeInterval(5)
        while !Processes.using(disk.path).contains(other.processIdentifier), Date() < end { usleep(5_000) }
        return other
    }
    private func starter(_ script: String) throws {
        try files.createDirectory(at: home.starter.deletingLastPathComponent(), withIntermediateDirectories: true)
        try ("#!/bin/zsh\ncd $1\n" + script).write(to: home.starter, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.starter.path)
    }
    /// Runs `work` when the file is there, in a thread of its own.
    private func when(_ file: URL, _ work: @escaping @Sendable () -> Void) -> DispatchSemaphore {
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            let end = Date().addingTimeInterval(20)
            while access(file.path, F_OK) != 0, Date() < end { usleep(500) }
            work(); done.signal()
        }
        return done
    }

    // MARK: Backups

    func testABackupOfALinkedDiskIsACopy() throws {
        let vm = try home.vm(named: "tiny"), far = top.appendingPathComponent("Other/far.qcow2")
        try files.moveItem(at: vm.disk, to: far); try files.createSymbolicLink(at: vm.disk, withDestinationURL: far)
        let made = try vm.backUp()
        try Data("broken by an update".utf8).write(to: far)
        _ = try vm.restore(made.stamp)
        XCTAssertEqual(text(vm.disk), "disk of Tiny"); XCTAssertEqual(text(far), "disk of Tiny") // it stays on the other drive
    }

    func testABackupNeedsTheWholeDisk() throws {
        let vm = try home.vm(named: "tiny"); try files.removeItem(at: vm.disk)
        _ = try write("# Disk DescriptorFile\nRW 1 FLAT \"disk-flat.vmdk\"", vm.folder.path + "/disk/disk.vmdk"); _ = try write("data", vm.folder.path + "/disk/disk-flat.vmdk")
        XCTAssertThrowsError(try vm.backUp()) { XCTAssertTrue($0.localizedDescription.contains("more than one file"), $0.localizedDescription) }
        XCTAssertEqual(try vm.listBackups(), [])
    }

    func testRestoresWhenTheDiskIsGone() throws {
        let vm = try home.vm(named: "tiny"); try files.removeItem(at: vm.disk)
        XCTAssertNoThrow(try vm.restore("2026-12-22")); XCTAssertEqual(text(vm.disk), "backup")
        // In another format, with its folder
        try files.moveItem(at: vm.disk, to: vm.folder.appendingPathComponent("disk/disk.vhdx")); try files.removeItem(at: vm.backupDisk("2026-12-22").deletingPathExtension().appendingPathExtension("qcow2"))
        let made = try vm.backUp(); try files.removeItem(at: vm.disk.deletingLastPathComponent())
        XCTAssertEqual(try vm.listBackups().map(\.stamp), [made.stamp]); XCTAssertNoThrow(try vm.restore(made.stamp)); XCTAssertEqual(text(vm.folder.appendingPathComponent("disk/disk.vhdx")), "backup")
    }

    func testAFailedRestoreChangesNothing() throws {
        let vm = try home.vm(named: "tiny"), made = try vm.backUp()
        try Data("new disk".utf8).write(to: vm.disk); try Data("new uefi".utf8).write(to: vm.firmware)
        let folder = vm.folder.path + "/disk"
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder); defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        XCTAssertThrowsError(try vm.restore(made.stamp))
        XCTAssertEqual(text(vm.disk), "new disk"); XCTAssertEqual(text(vm.firmware), "new uefi") // not one of each
    }

    /// On a drive that cannot clone files a copy takes minutes, and a VM can start in them.
    func testCopiesOnASlowDriveSeeAStart() throws {
        let away = try drive("Slow", "ExFAT"), vm = try make("Large", in: away)
        try files.removeItem(at: vm.disk); XCTAssertEqual(try WVMKit.run("/usr/sbin/mkfile", ["500m", vm.disk.path]).status, 0)
        let disk = vm.disk, backups = vm.backups
        let writes = when(backups.appendingPathComponent("disk-2027-01-15-0800.qcow2.partial")) { let file = try? FileHandle(forWritingTo: disk); try? file?.write(contentsOf: Data("Windows".utf8)); try? file?.close() }
        let time = VM.date(of: "2027-01-15-0800")!
        XCTAssertThrowsError(try vm.backUp(now: time), "Half of this backup is from before Windows wrote, half from after") { XCTAssertTrue($0.localizedDescription.contains("changed"), $0.localizedDescription) }
        writes.wait(); XCTAssertEqual(try vm.listBackups().map(\.stamp), ["2026-12-22"])

        let made = try vm.backUp(now: time), other = Mutex()
        let starts = when(disk.appendingPathExtension("partial")) { other.process = try? self.open(disk) }
        XCTAssertThrowsError(try vm.restore(made.stamp), "Windows would go on writing to a file that is gone") { XCTAssertTrue($0.localizedDescription.contains("using"), $0.localizedDescription) }
        starts.wait(); defer { other.process?.terminate() }
        XCTAssertTrue(Processes.using(disk.path).contains(try XCTUnwrap(other.process).processIdentifier))
    }

    // MARK: A base image in the folder

    /// Its disks find it before the folder has the new name and after that, so a crash in between does no harm.
    func testTheDisksFindTheirBaseAtEveryMomentOfARename() throws {
        try tool()
        let vm = try make("Far", in: top.appendingPathComponent("Other")), base = vm.folder.path + "/base.vhd", backup = vm.backupDisk("2026-12-22"), around = top.path + "/Other"
        try image("create", "-q", "-f", "vpc", base, "64M")
        for file in [vm.disk, backup] { try files.removeItem(at: file); try image("create", "-q", "-f", "qcow2", "-b", base, "-F", "vpc", file.path) }
        // The folder is locked: the rename stops after the disks, as in a crash.
        try files.setAttributes([.immutable: true], ofItemAtPath: vm.folder.path); XCTAssertThrowsError(try vm.rename(to: "New")); try files.setAttributes([.immutable: false], ofItemAtPath: vm.folder.path)
        func check(_ folder: String) throws {
            for file in ["disk/disk.qcow2", "backup/disk-2026-12-22.qcow2"] { try image("check", "-q", "\(folder)/\(file)"); XCTAssertEqual(VM.base(of: URL(fileURLWithPath: "\(folder)/\(file)"))?.path, folder + "/base.vhd") }
            XCTAssertEqual(try files.contentsOfDirectory(atPath: folder + "/disk") + files.contentsOfDirectory(atPath: folder + "/backup"), ["disk.qcow2", "disk-2026-12-22.qcow2"])
        }
        try check(vm.folder.path); XCTAssertEqual(rename(vm.folder.path, around + "/By hand"), 0); try check(around + "/By hand"); XCTAssertEqual(rename(around + "/By hand", vm.folder.path), 0)
        let new = try vm.rename(to: "New"); try check(new.folder.path)
        // A backup is right in the folder of the disk, too.
        let made = try new.backUp(); _ = try new.restore(made.stamp); _ = try new.restore("2026-12-22"); try image("check", "-q", new.disk.path); XCTAssertEqual(new.baseImage, new.folder.path + "/base.vhd")
        let copy = try new.clone(as: "Copy"); try image("check", "-q", copy.disk.path); XCTAssertEqual(copy.baseImage, new.folder.path + "/base.vhd")
    }

    // MARK: Two at once

    func testTwoNewVMsWithOneName() throws {
        try files.createDirectory(at: home.runtime.appendingPathComponent("templates"), withIntermediateDirectories: true)
        try "CPU=6\n".write(to: home.runtime.appendingPathComponent("templates/settings.conf"), atomically: true, encoding: .utf8)
        let home = home!
        for round in 0..<20 {
            let made = Mutex()
            DispatchQueue.concurrentPerform(iterations: 4) { _ in if (try? home.create(name: "New \(round)", from: .noDisk)) != nil { made.add() } }
            XCTAssertEqual(made.count, 1, "round \(round)"); XCTAssertNoThrow(try home.vm(named: "New \(round)").settings(), "round \(round)")
        }
    }

    func testKnowsAnExtraDiskWithoutASlash() throws {
        let vm = try home.vm(named: "tiny"), disk = vm.folder.appendingPathComponent("data.qcow2")
        try "x".write(to: disk, atomically: true, encoding: .utf8)
        try (vm.settings().text + "\nDISK2=data.qcow2\n").write(to: vm.settingsFile, atomically: true, encoding: .utf8)
        XCTAssertEqual(vm.extraDisks.map(\.path), [disk.path]); XCTAssertEqual(try home.users(of: disk).map(\.name), [vm.name])
    }

    /// From the small drive and not to it: the old folder goes to the Trash, which must be the one of that drive.
    func testTheListKeepsWhatIsAddedDuringAMove() throws {
        let away = try drive("Away"), vm = try make("Traveller", in: away), stays = try make("Stays", in: away), late = VM(folder: top.appendingPathComponent("Other/Late"), home: home), home = home!
        try files.createDirectory(at: late.folder, withIntermediateDirectories: true); try "CPU=2\n".write(to: late.settingsFile, atomically: true, encoding: .utf8)
        let moved = try vm.move(to: top.appendingPathComponent("Other")) { part in if part > 0 { _ = try? home.add(late.folder) } }
        XCTAssertEqual(Set(home.added.map(\.path)), [late.folder.path, moved.folder.path, stays.folder.path])
        // The same when the move fails.
        home.remove(late.folder)
        try files.setAttributes([.posixPermissions: 0o555], ofItemAtPath: away.path); defer { try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: away.path) }
        XCTAssertThrowsError(try stays.move(to: home.folder) { part in if part > 0 { _ = try? home.add(late.folder) } })
        XCTAssertEqual(Set(home.added.map(\.path)), [late.folder.path, moved.folder.path, stays.folder.path]); XCTAssertEqual(text(stays.disk), "disk of Stays")
    }

    /// The script needs a moment before QEMU is there, and longer when a drive sleeps.
    func testStartsOnce() throws {
        let vm = try home.vm(named: "tiny")
        try starter("mkdir cache/busy || echo x >> cache/twice; sleep 0.6; rmdir cache/busy; echo 'ERROR: enough'; exit 1")
        DispatchQueue.concurrentPerform(iterations: 3) { _ in do { _ = try vm.start(); XCTFail("it cannot start") } catch { XCTAssertEqual(error.localizedDescription, "enough") } }
        XCTAssertNil(text(vm.folder.appendingPathComponent("cache/twice")))
    }

    func testNothingElseWhileItStarts() throws {
        let vm = try home.vm(named: "tiny"), other = top.appendingPathComponent("Other"), busy = vm.folder.appendingPathComponent("cache/busy")
        try starter("mkdir cache/busy; sleep 3; echo 'ERROR: enough'; exit 1")
        let started = expectation(description: "start"); Thread.detachNewThread { _ = try? vm.start(); started.fulfill() }
        let end = Date().addingTimeInterval(5); while access(busy.path, F_OK) != 0, Date() < end { usleep(1_000) }
        for (name, action) in ["clone": { _ = try vm.clone(as: "New") }, "rename": { _ = try vm.rename(to: "New") }, "move": { _ = try vm.move(to: other) }, "back up": { try vm.backUp() }, "restore": { _ = try vm.restore("2026-12-22") }] as [String: () throws -> Void] {
            XCTAssertThrowsError(try action(), name) { XCTAssertTrue($0.localizedDescription.contains("busy"), "\(name): \($0.localizedDescription)") }
        }
        wait(for: [started], timeout: 10)
        XCTAssertEqual(text(vm.disk), "disk of Tiny"); XCTAssertNoThrow(try vm.backUp())
    }

    // MARK: Disks of others

    func testDoesNotStartWithADiskThatAnotherVMNeeds() throws {
        let vm = try home.vm(named: "tiny"), base = try write("base", top.path + "/Other/base.vhd"), other = try make("Other", "DISK2=\"\(top.path)/Other/data.vhdx\"\n"); _ = try write("data", top.path + "/Other/data.vhdx")
        try disk(on: base).write(to: other.disk); try starter("touch cache/ran; echo 'ERROR: enough'; exit 1")
        let ran = vm.folder.appendingPathComponent("cache/ran")
        for (file, word) in [(base, "base image of Other"), (other.backups.path + "/disk-2026-12-22.qcow2", "backup of Other")] {
            try vm.change([(.find("DISK3"), file)])
            XCTAssertThrowsError(try vm.start(), file) { XCTAssertTrue($0.localizedDescription.contains(word), $0.localizedDescription) }
            XCTAssertNil(text(ran), file)
        }
        // One after the other, two VMs can use a disk. QEMU's lock keeps them from doing it at once.
        for file in [other.disk.path, top.path + "/Other/data.vhdx"] { try vm.change([(.find("DISK3"), file)]); XCTAssertThrowsError(try vm.start()) { XCTAssertEqual($0.localizedDescription, "enough") } }
        try files.removeItem(at: ran)
        // A VM from which another one was made
        try vm.change([(.find("DISK3"), "")]); try disk(on: vm.disk.path).write(to: other.disk)
        XCTAssertThrowsError(try vm.start()) { XCTAssertTrue($0.localizedDescription.contains("base image of Other"), $0.localizedDescription) }
        XCTAssertNil(text(ran)); try disk(on: base).write(to: other.disk)
        XCTAssertThrowsError(try vm.start()) { XCTAssertEqual($0.localizedDescription, "enough") }; XCTAssertNotNil(text(ran))
        XCTAssertThrowsError(try other.start()) { XCTAssertEqual($0.localizedDescription, "enough") }
    }

    func testNoNewVMOnADiskThatChanges() throws {
        try files.createDirectory(at: home.runtime.appendingPathComponent("templates"), withIntermediateDirectories: true); try files.createDirectory(at: home.runtime.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try "CPU=6\n".write(to: home.runtime.appendingPathComponent("templates/settings.conf"), atomically: true, encoding: .utf8)
        try "#!/bin/sh\nfor f; do :; done; echo made > \"$f\"\n".write(to: home.imageTool, atomically: true, encoding: .utf8); try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.imageTool.path)
        let vm = try home.vm(named: "tiny")
        XCTAssertThrowsError(try home.create(name: "New", from: .image(vm.disk))) { XCTAssertTrue($0.localizedDescription.contains("Tiny"), $0.localizedDescription) }
        XCTAssertFalse(files.fileExists(atPath: home.folder.path + "/New"))
        XCTAssertNoThrow(try home.create(name: "New", from: .image(URL(fileURLWithPath: write("base", top.path + "/Other/base.vhd")))))
    }

    // MARK: Names and settings

    func testAsksWhichOfTwoVMsWithOneName() throws {
        let far = try make("Tiny", in: top.appendingPathComponent("Other")), near = VM(folder: home.folder.appendingPathComponent("Tiny"), home: home)
        XCTAssertThrowsError(try home.vm(named: "tiny")) { error in for vm in [near, far] { XCTAssertTrue(error.localizedDescription.contains(vm.folder.path), error.localizedDescription) } }
        for vm in [near, far] { XCTAssertEqual(try home.vm(named: vm.folder.path).folder.path, vm.folder.path) }
    }

    func testKeepsACommentBehindAValue() throws {
        var settings = Settings(text: "CPU=4   # more makes the fan loud\nIMAGE=\"/a b.vhd\"\t# from the office\nSOUND=on #\nBOOT=disk")
        try settings.set(.find("CPU"), to: "6"); try settings.set(.find("IMAGE"), to: "/c #1.vhd"); try settings.set(.find("SOUND"), to: "off"); try settings.set(.find("BOOT"), to: "cd")
        XCTAssertEqual(settings.text, "CPU=6   # more makes the fan loud\nIMAGE=\"/c #1.vhd\"\t# from the office\nSOUND=off #\nBOOT=cd")
        XCTAssertEqual(settings["IMAGE"], "/c #1.vhd")
    }

    /// The shell compares bytes. An accent behind a quote must not hide a path from WVM that the shell sees.
    func testReadsQuotesAsTheShellDoes() {
        XCTAssertEqual(Settings(text: "DISK2=\"/x/base.vhd\"\u{301}\"")["DISK2"], "/x/base.vhd"); XCTAssertEqual(Settings(text: "DISK2=\u{301}/x")["DISK2"], "\u{301}/x")
        XCTAssertThrowsError(try SettingKey.find("INSTALL_CD").check("/x\r\nDISK2=/y.iso")); XCTAssertThrowsError(try SettingKey.find("INSTALL_CD").check("/x\"\u{301}.iso"))
    }

    /// What a VM from somebody else opens on this Mac. The person hears of it before the first start.
    func testNamesWhatAVMReaches() throws {
        let vm = try home.vm(named: "tiny"); XCTAssertEqual(vm.reaches, [])
        try vm.change([(.find("SHARED_FOLDER"), "$HOME/"), (.find("SHARED_FOLDER2"), vm.folder.path + "/Files"), (.find("DISK3"), "../../Other/x.img"), (.find("INSTALL_CD"), "/etc/hosts"), (.find("DISK2"), "disk/data.vhdx")])
        try disk(on: "/etc/passwd").write(to: vm.disk)
        XCTAssertEqual(vm.reaches.map { URL(fileURLWithPath: $0).standardizedFileURL.path }, [NSHomeDirectory(), top.path + "/Other/x.img", "/etc/hosts", "/etc/passwd"])
    }

    /// WVM.app was thrown away while Windows runs.
    func testSeesARunningVMWithoutItsProgram() throws {
        let vm = try home.vm(named: "tiny"), program = home.runtime.appendingPathComponent("WVM.app/Contents/MacOS/WVM"), process = Process()
        try files.createDirectory(at: program.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Not a copy of /bin/sleep: macOS refuses a system program in another place and tells the person that "WVM" is damaged.
        let source = top.appendingPathComponent("wait.c"), cc = Process()
        try "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc"); cc.arguments = ["-o", program.path, source.path]; try cc.run(); cc.waitUntilExit(); XCTAssertEqual(cc.terminationStatus, 0)
        process.executableURL = program; process.currentDirectoryURL = vm.folder
        try process.run(); defer { process.terminate() }
        usleep(200_000)
        XCTAssertTrue(process.isRunning)
        XCTAssertEqual(vm.pid, process.processIdentifier)
        try files.removeItem(at: home.runtime)
        XCTAssertEqual(vm.pid, process.processIdentifier); XCTAssertTrue(Processes.isAlive(process.processIdentifier))
    }
}

/// With the real QEMU, as LiveTests: WVM_TEST_RUNTIME=/path/to/.build/stage
extension LiveTests {
    /// Two starts at nearly the same time gave a running Windows that nobody could shut down any more: the second QEMU took its control socket away.
    /// The VM has its base image in its folder and was renamed, so its disk names the image as "../base.qcow2".
    func testTwoStartsGiveOneVM() throws {
        guard let stage = ProcessInfo.processInfo.environment["WVM_TEST_RUNTIME"], !stage.isEmpty else { throw XCTSkip("Set WVM_TEST_RUNTIME to a runtime folder, such as .build/stage") }
        let files = FileManager.default, top = files.temporaryDirectory.appendingPathComponent("wvm-twice-\(UUID().uuidString.prefix(8))").resolvingSymlinksInPath()
        try files.createDirectory(at: top, withIntermediateDirectories: true); defer { try? files.removeItem(at: top) }
        XCTAssertEqual(clonefile(stage, top.path + "/runtime", 0), 0); setenv("WVM_DISPLAY", "none", 1); setenv("WVM_PASTEBOARD", "wvm-test", 1)
        let home = Home(folder: top.appendingPathComponent("VMs"), runtime: top.appendingPathComponent("runtime")), base = top.appendingPathComponent("base.qcow2")
        try DiskImage.create(base, format: .qcow2, gigabytes: 1, with: home)
        let made = try home.create(name: "First", from: .image(base), changes: [(.find("RAM_MB"), "2048"), (.find("CPU"), "1"), (.find("NETWORK"), "off"), (.find("SOUND"), "off")]), own = made.folder.path + "/base.qcow2"
        try files.copyItem(atPath: base.path, toPath: own); XCTAssertEqual(try WVMKit.run(home.imageTool.path, ["rebase", "-u", "-f", "qcow2", "-F", "qcow2", "-b", own, made.disk.path]).status, 0); try made.change([(.find("IMAGE"), own)])
        let vm = try made.rename(to: "Second"); XCTAssertEqual(VM.base(of: vm.disk)?.name, "../base.qcow2")
        defer { Processes.using(vm.disk.path).forEach { kill($0, SIGTERM) } }
        for delay in [10_000, 60_000] as [UInt32] { // while the script runs, and when QEMU is there but does not answer yet
            DispatchQueue.concurrentPerform(iterations: 2) { i in
                usleep(UInt32(i) * delay)
                do { _ = try vm.start(timeout: 30) } catch { XCTFail(error.localizedDescription) }
            }
            XCTAssertNoThrow(try vm.activity()); XCTAssertThrowsError(try vm.backUp()); XCTAssertTrue(try vm.cutPower())
        }
    }
}

private final class Mutex: @unchecked Sendable {
    private let lock = NSLock(); private var number = 0, held: Process?
    func add() { lock.withLock { number += 1 } }
    var count: Int { lock.withLock { number } }
    var process: Process? { get { lock.withLock { held } } set { lock.withLock { held = newValue } } }
}
