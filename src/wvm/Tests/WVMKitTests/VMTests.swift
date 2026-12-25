import XCTest
@testable import WVMKit

final class VMTests: XCTestCase {
    var home: Home!
    let files = FileManager.default

    override func setUpWithError() throws {
        let folder = files.temporaryDirectory.appendingPathComponent("wvm-test-\(UUID().uuidString)")
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        home = Home(folder: folder)
        for name in ["Windows 11 - Office", "Windows 11 - Test", "O‘zbekcha"] { try make(name) }
        try files.createDirectory(at: folder.appendingPathComponent("source"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try files.removeItem(at: home.folder) }

    func make(_ name: String) throws {
        let vm = VM(folder: home.folder.appendingPathComponent(name), home: home)
        for part in ["disk", "firmware", "logs", "cache"] { try files.createDirectory(at: vm.folder.appendingPathComponent(part), withIntermediateDirectories: true) }
        try "CPU=6\nRAM_MB=8192\n".write(to: vm.settingsFile, atomically: true, encoding: .utf8)
        try Data("disk one".utf8).write(to: vm.disk)
        try Data("uefi one".utf8).write(to: vm.firmware)
    }

    func testFindsVMsByPartOfTheName() throws {
        XCTAssertEqual(try home.vms().count, 3) // "source" is not a VM
        XCTAssertEqual(try home.vm(named: "OFFICE").name, "Windows 11 - Office")
        XCTAssertEqual(try home.vm(named: "windows 11 - test").name, "Windows 11 - Test")
        XCTAssertThrowsError(try home.vm(named: "windows")) { XCTAssertTrue($0.localizedDescription.contains("fits more than one")) }
        XCTAssertThrowsError(try home.vm(named: "linux")); XCTAssertThrowsError(try home.vm(named: nil))
    }

    func testFindsItsHome() {
        XCTAssertEqual(Home.find(environment: ["WVM_HOME": home.folder.path]).folder, home.folder)
        XCTAssertEqual(Home.find(environment: [:], program: home.folder.path + "/runtime/bin/wvm").folder, home.folder)
        XCTAssertEqual(Home.find(environment: [:], program: "/opt/homebrew/bin/other").folder.path, Home(folder: Home.chosenFolder).folder.path)
        XCTAssertEqual(try Home(folder: home.folder.appendingPathComponent("not there")).vms().count, 0)
    }

    /// WVM.app and the wvm inside of it use the runtime of the app, wherever the VMs are.
    func testFindsTheRuntimeInTheApp() throws {
        let contents = home.folder.appendingPathComponent("My Apps/WVM.app/Contents"), runtime = contents.appendingPathComponent("Resources/runtime")
        try files.createDirectory(at: runtime.appendingPathComponent("bin"), withIntermediateDirectories: true)
        for program in ["MacOS/WVM", "Resources/runtime/bin/wvm"] {
            let path = contents.appendingPathComponent(program).path
            XCTAssertEqual(Home.find(environment: [:], program: path).runtime.path, runtime.path, program)
            XCTAssertEqual(Home.find(environment: [:], program: path).folder.path, Home(folder: Home.chosenFolder).folder.path, program)
            let other = Home.find(environment: ["WVM_HOME": home.folder.appendingPathComponent("elsewhere").path], program: path)
            XCTAssertEqual(other.runtime.path, runtime.path, program); XCTAssertEqual(other.folder.lastPathComponent, "elsewhere")
        }
    }

    /// With BitLocker, Windows opens its disk only with the TPM that belongs to it.
    func testTheTPMGoesWithTheDisk() throws {
        let vm = try home.vm(named: "office")
        XCTAssertNoThrow(try vm.restore(vm.backUp().stamp)) // a VM without one
        XCTAssertFalse(files.fileExists(atPath: vm.tpm.path))
        try files.createDirectory(at: vm.tpm.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("key one".utf8).write(to: vm.tpm)
        let first = try vm.backUp()
        try Data("key two".utf8).write(to: vm.tpm)
        XCTAssertEqual(try Data(contentsOf: vm.clone(as: "Copy").tpm), Data("key two".utf8))
        _ = try vm.restore(first.stamp)
        XCTAssertEqual(try Data(contentsOf: vm.tpm), Data("key one".utf8))
    }

    func testBackupAndRestore() throws {
        let vm = try home.vm(named: "office"), time = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try vm.backUp(now: time)
        try Data("disk two".utf8).write(to: vm.disk); try Data("uefi two".utf8).write(to: vm.firmware)
        XCTAssertThrowsError(try vm.restore("2001-01-01"))
        XCTAssertEqual(try Data(contentsOf: vm.disk), Data("disk two".utf8))

        let undo = try vm.restore(first.stamp, now: time) // in the same minute: must not overwrite the first backup
        XCTAssertNotEqual(undo.stamp, first.stamp)
        XCTAssertEqual(try Data(contentsOf: vm.disk), Data("disk one".utf8)); XCTAssertEqual(try Data(contentsOf: vm.firmware), Data("uefi one".utf8))
        XCTAssertEqual(try vm.listBackups().map(\.stamp), [first.stamp, undo.stamp])
        _ = try vm.restore(undo.stamp, now: time.addingTimeInterval(60))
        XCTAssertEqual(try Data(contentsOf: vm.disk), Data("disk two".utf8)); XCTAssertEqual(try Data(contentsOf: vm.firmware), Data("uefi two".utf8))
        XCTAssertFalse(try files.contentsOfDirectory(atPath: vm.folder.appendingPathComponent("disk").path).contains { $0.hasSuffix(".partial") })
    }

    func testReadsBackupsMadeByHand() throws {
        let vm = try home.vm(named: "test")
        try files.createDirectory(at: vm.backups, withIntermediateDirectories: true)
        for name in ["disk-2026-12-22-0712.qcow2", "disk-2026-12-22.qcow2", "disk-before update.qcow2", "uefi-vars-2026-12-22.fd", "notes.txt", "disk-2026-12-23-0100.qcow2.partial"] {
            try Data("x".utf8).write(to: vm.backups.appendingPathComponent(name))
        }
        XCTAssertEqual(try vm.listBackups().map(\.stamp), ["before update", "2026-12-22", "2026-12-22-0712"])
        XCTAssertEqual(try vm.listBackups().map(\.hasFirmware), [false, true, false])
    }

    func testDoesNotTouchADiskInUse() throws {
        let vm = try home.vm(named: "test"), other = Process()
        other.executableURL = URL(fileURLWithPath: "/usr/bin/tail"); other.arguments = ["-f", vm.disk.path]; other.standardOutput = FileHandle.nullDevice
        try other.run(); defer { other.terminate() }
        let end = Date().addingTimeInterval(5)
        while !Processes.using(vm.disk.path).contains(other.processIdentifier), Date() < end { usleep(20_000) }
        XCTAssertThrowsError(try vm.backUp()) { XCTAssertTrue($0.localizedDescription.contains("tail"), $0.localizedDescription) }
        XCTAssertThrowsError(try vm.restore("x")); XCTAssertEqual(try vm.listBackups(), [])
    }

    func testChangesAllSettingsOrNone() throws {
        let vm = try home.vm(named: "test")
        XCTAssertThrowsError(try vm.change([(.find("CPU"), "4"), (.find("SOUND"), "loud")]))
        XCTAssertEqual(try vm.settings()["CPU"], "6")
        try vm.change([(.find("CPU"), "4"), (.find("SOUND"), "off")])
        XCTAssertEqual(try vm.settings()["CPU"], "4"); XCTAssertEqual(try vm.settings()["SOUND"], "off")
    }

    func testSaysWhyItDidNotStart() throws {
        let vm = try home.vm(named: "test")
        XCTAssertThrowsError(try vm.start())
        try files.createDirectory(at: home.starter.deletingLastPathComponent(), withIntermediateDirectories: true)
        func script(_ text: String) throws { try ("#!/bin/zsh\n" + text).write(to: home.starter, atomically: true, encoding: .utf8); try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.starter.path) }
        try script("echo starting; echo 'ERROR: The base image is missing'; exit 1")
        XCTAssertThrowsError(try vm.start()) { XCTAssertEqual($0.localizedDescription, "The base image is missing") }
        try script("echo \"ERROR: $1\"; exit 1")
        XCTAssertThrowsError(try vm.start()) { XCTAssertEqual($0.localizedDescription, vm.folder.path) }
        try script("echo 'WVM: -netdev user: Could not set up host forwarding rule' >&2; exit 1")
        XCTAssertThrowsError(try vm.start()) { XCTAssertEqual($0.localizedDescription, "-netdev user: Could not set up host forwarding rule") }
    }

    /// The app is the parent of the VMs that it starts. Until it asks for their result, macOS keeps an ended VM in the list.
    func testAnEndedChildIsNotAlive() throws {
        var child: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { free(arguments[0]) }
        XCTAssertEqual(posix_spawn(&child, "/usr/bin/true", nil, nil, &arguments, environ), 0)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(kill(child, 0), 0) // still listed
        XCTAssertFalse(Processes.isAlive(child))
        XCTAssertTrue(Processes.isAlive(getpid()))
        var status: Int32 = 0
        waitpid(child, &status, 0)
    }

    func testCountsTheMemoryThatAProcessUses() throws {
        let bytes = 64 << 20, before = try XCTUnwrap(Processes.countMemory(of: getpid()))
        let memory = try XCTUnwrap(mmap(nil, 2 * bytes, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0)) // only half of it is used
        defer { munmap(memory, 2 * bytes) }
        memset(memory, 1, bytes)
        XCTAssertEqual(Double(try XCTUnwrap(Processes.countMemory(of: getpid())) - before), Double(bytes), accuracy: Double(8 << 20))
        let other = Process()
        other.executableURL = URL(fileURLWithPath: "/bin/sleep"); other.arguments = ["60"]
        try other.run()
        XCTAssertGreaterThan(try XCTUnwrap(Processes.use(of: other.processIdentifier)).memory, 0)
        other.terminate(); other.waitUntilExit()
        XCTAssertNil(Processes.countMemory(of: other.processIdentifier)); XCTAssertNil(Processes.use(of: other.processIdentifier))
    }

    func testEmptyFirmwareStore() {
        let data = EmptyFirmwareStore.make()
        XCTAssertEqual(data.count, 540_672)
        let words = stride(from: 0, to: 0x48, by: 2).map { UInt16(data[$0]) | UInt16(data[$0 + 1]) << 8 }
        XCTAssertEqual(words.reduce(0, &+), 0) // the header's checksum
        XCTAssertEqual(data[0x64], 0xff); XCTAssertEqual(data[0x41000], 0x2b); XCTAssertEqual(data[0x83fff], 0xff)
    }

    func testRefusesWrongNewVMs() throws {
        let image = home.folder.appendingPathComponent("a.vhd"); try Data("x".utf8).write(to: image)
        for name in ["", "  ", ".hidden", "a/b", "runtime", "Shared", "Windows 11 - Test"] { XCTAssertThrowsError(try home.create(name: name, from: .image(image)), name) }
        XCTAssertThrowsError(try home.create(name: "New", from: .image(home.folder.appendingPathComponent("missing.vhd"))))
        XCTAssertThrowsError(try Home.format(of: URL(fileURLWithPath: "/a.iso"))); XCTAssertEqual(try Home.format(of: URL(fileURLWithPath: "/a.VHD")), "vpc")
        XCTAssertFalse(files.fileExists(atPath: home.folder.appendingPathComponent("New").path))
    }

    /// The list of VMs outside of the folder, as "Add VM" and "New VM" with another place fill it.
    func testKnowsVMsInOtherFolders() throws {
        let elsewhere = files.temporaryDirectory.appendingPathComponent("wvm-other-\(UUID().uuidString)"), place = elsewhere.appendingPathComponent("Branch, 2")
        defer { try? files.removeItem(at: elsewhere) }
        try files.createDirectory(at: place, withIntermediateDirectories: true)
        XCTAssertThrowsError(try home.add(place)) // nothing in it
        try "CPU=2\n".write(to: place.appendingPathComponent("Office.wvm"), atomically: true, encoding: .utf8)
        let code = place.appendingPathComponent("cache/hvdbt.aot"), shaders = place.appendingPathComponent("cache/pipelines.cache")
        try FileManager.default.createDirectory(at: code.deletingLastPathComponent(), withIntermediateDirectories: true)
        for file in [code, shaders] { try Data("x".utf8).write(to: file) }
        let vm = try home.add(place.appendingPathComponent("Office.wvm"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: code.path)); XCTAssertTrue(FileManager.default.fileExists(atPath: shaders.path))
        try home.add(place) // twice is once
        XCTAssertEqual(vm.name, "Branch, 2"); XCTAssertEqual(try vm.settings()["CPU"], "2")
        XCTAssertEqual(home.added.map(\.lastPathComponent), ["Branch, 2"]); XCTAssertEqual(try home.vms().count, 4)
        XCTAssertEqual(try home.vm(named: "branch").folder.path, vm.folder.path)
        try home.add(home.folder.appendingPathComponent("Windows 11 - Test")) // in the folder already
        XCTAssertEqual(home.added.count, 1)

        try files.moveItem(at: elsewhere, to: elsewhere.appendingPathExtension("away")) // the drive is not connected
        XCTAssertEqual(try home.vms().count, 3); XCTAssertEqual(home.missing.map(\.lastPathComponent), ["Branch, 2"])
        try files.moveItem(at: elsewhere.appendingPathExtension("away"), to: elsewhere)
        XCTAssertEqual(try home.vms().count, 4); XCTAssertTrue(home.missing.isEmpty)
        home.remove(vm.folder)
        XCTAssertEqual(try home.vms().count, 3); XCTAssertTrue(files.fileExists(atPath: place.path))
    }

    /// The first versions kept the settings in config/settings.conf.
    func testMovesOldSettings() throws {
        let vm = VM(folder: home.folder.appendingPathComponent("Old"), home: home), old = vm.folder.appendingPathComponent("config/settings.conf")
        try files.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "# mine\nCPU=6\n".write(to: old, atomically: true, encoding: .utf8)
        XCTAssertEqual(try home.vm(named: "old").settings()["CPU"], "6")
        XCTAssertTrue(files.fileExists(atPath: old.path)) // looking changes nothing
        try vm.change([(.find("CPU"), "2")])
        XCTAssertEqual(try String(contentsOf: vm.folder.appendingPathComponent("Old.wvm"), encoding: .utf8), "# mine\nCPU=2\n")
        XCTAssertFalse(files.fileExists(atPath: old.deletingLastPathComponent().path))
    }

    /// Two VMs with one address would take the network from each other.
    func testBridgedVMsGetAnAddressOfTheirOwn() throws {
        let vm = try home.vm(named: "test"), network = try SettingKey.find("NETWORK")
        try vm.change([(network, "nat")])
        XCTAssertEqual(try vm.settings()["MAC"] ?? "", "") // Windows keeps the adapter that it knows
        try vm.change([(network, "bridged")])
        let mac = try XCTUnwrap(try vm.settings()["MAC"])
        XCTAssertEqual(try SettingKey.find("MAC").check(mac), mac); XCTAssertTrue(mac.hasPrefix("52:54:00:")); XCTAssertNotEqual(mac, SettingKey.randomMAC())
        try vm.change([(network, "host")])
        XCTAssertEqual(try vm.settings()["MAC"], mac)
    }

    func testChecksNewKindsOfSettings() throws {
        XCTAssertEqual(try SettingKey.find("MAC").check("52:54:00:AB:cd:01"), "52:54:00:ab:cd:01"); XCTAssertEqual(try SettingKey.find("MAC").check(""), "")
        for wrong in ["52:54:00:ab:cd", "01:00:5e:00:00:01", "zz:54:00:ab:cd:01", "5254:00:ab:cd:01:"] { XCTAssertThrowsError(try SettingKey.find("MAC").check(wrong), wrong) }
        XCTAssertEqual(try SettingKey.find("BRIDGE").check("en0"), "en0"); XCTAssertEqual(try SettingKey.find("BRIDGE").check(""), "")
        for wrong in ["en0,ifname=en1", "EN0", "en0 ", "$(ls)", String(repeating: "e", count: 16)] { XCTAssertThrowsError(try SettingKey.find("BRIDGE").check(wrong), wrong) }
        var settings = Settings(text: "")
        try settings.set(.find("NOTES"), to: "for \"Anna\"\nport 3390")
        XCTAssertEqual(settings["NOTES"], "for 'Anna' port 3390")
        try settings.set(.find("NOTES"), to: "")
        XCTAssertEqual(settings["NOTES"], "")
    }

    /// A stand-in for qemu-img that writes down what it was asked for, and the template of the app.
    func makeRuntime() throws {
        let bin = home.runtime.appendingPathComponent("bin"), templates = home.runtime.appendingPathComponent("templates")
        for folder in [bin, templates] { try files.createDirectory(at: folder, withIntermediateDirectories: true) }
        try files.copyItem(at: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../app/settings.conf"), to: templates.appendingPathComponent("settings.conf"))
        try "#!/bin/zsh\nfile=$@[-1]; [[ $file == [0-9]##G ]] && file=$@[-2]\nprint -r -- \"$@\" > \"$file\"\n".replacingOccurrences(of: "\nfile", with: "\nsetopt extended_glob; file").write(to: home.imageTool, atomically: true, encoding: .utf8)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.imageTool.path)
    }

    func testCreatesAVMFromAnImage() throws {
        try makeRuntime()
        let image = home.folder.appendingPathComponent("Windows 11.vhd"); try Data("vhd".utf8).write(to: image)
        let elsewhere = home.folder.appendingPathComponent("source/My VMs")
        try files.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let linked = try home.create(name: "Linked", in: elsewhere, from: .image(image))
        XCTAssertEqual(linked.folder.deletingLastPathComponent().path, elsewhere.path); XCTAssertEqual(try home.vm(named: "linked").folder.path, linked.folder.path)
        XCTAssertEqual(try linked.settings()["IMAGE"], image.path)
        XCTAssertTrue(try String(contentsOf: linked.disk, encoding: .utf8).contains("-b \(image.path) -F vpc"))
        XCTAssertThrowsError(try home.create(name: "Linked", in: elsewhere, from: .image(image)))
        let empty = try home.create(name: "Empty", from: .empty(.init(gigabytes: 100, format: .vhdx)))
        XCTAssertEqual(empty.disk.lastPathComponent, "disk.vhdx"); XCTAssertEqual(empty.settingsFile.lastPathComponent, "Empty.wvm")
        XCTAssertEqual(empty.backupDisk("x").lastPathComponent, "disk-x.vhdx")
    }

    /// Copying reads the disk first, so this needs the real qemu-img of a build.
    func testCopiesAnImageIntoANewVM() async throws {
        try makeRuntime()
        var root = URL(fileURLWithPath: #filePath)
        while root.path != "/", !files.isExecutableFile(atPath: root.appendingPathComponent(".build/stage/bin/qemu-img").path) { root.deleteLastPathComponent() }
        guard root.path != "/" else { throw XCTSkip("There is no .build/stage/bin/qemu-img. Build WVM first.") }
        try files.removeItem(at: home.imageTool)
        try files.createSymbolicLink(at: home.imageTool, withDestinationURL: root.appendingPathComponent(".build/stage/bin/qemu-img"))
        let image = home.folder.appendingPathComponent("Windows 11.vhdx"), home = home!
        try DiskImage.create(image, format: .vhdx, gigabytes: 64, with: home)
        let own = try home.create(name: "Own", from: .image(image, copyAs: .vhdx))
        XCTAssertEqual(try own.settings()["IMAGE"], "") // the file is not needed any more
        XCTAssertNil(own.baseImage); XCTAssertEqual(own.disk.lastPathComponent, "disk.vhdx"); XCTAssertGreaterThan(own.disk.size, 0)
    }

    /// Cancel in the sheet "New VM": nothing is left.
    func testCreatesAVMWithoutADiskAndStopsWhenCancelled() async throws {
        try makeRuntime()
        let iso = home.folder.appendingPathComponent("rescue.iso"), home = home!
        try Data("iso".utf8).write(to: iso)
        let vm = try home.create(name: "Rescue", from: .noDisk, changes: [(.find("INSTALL_CD"), iso.path)])
        XCTAssertFalse(files.fileExists(atPath: vm.folder.appendingPathComponent("disk").path)); XCTAssertEqual(try vm.settings()["INSTALL_CD"], iso.path)
        let found = try vm.check() // nothing about a damaged disk or a missing backup
        XCTAssertFalse(found.contains { $0.text.contains("disk") || $0.text.contains("backup") }, found.map(\.text).joined(separator: "; "))
        XCTAssertThrowsError(try vm.backUp()) { XCTAssertTrue("\($0.localizedDescription)".contains("has no disk"), $0.localizedDescription) }
        let work = Task.detached { () -> Bool in
            while !Task.isCancelled { usleep(1000) }
            do { _ = try home.create(name: "Stopped", from: .noDisk); return false } catch { return error is CancellationError }
        }
        work.cancel()
        let stopped = await work.value
        XCTAssertTrue(stopped); XCTAssertFalse(files.fileExists(atPath: home.folder.appendingPathComponent("Stopped").path))
    }

    func testCreatesAVMForWindowsSetup() throws {
        try makeRuntime()
        let iso = home.folder.appendingPathComponent("Win11, x64.iso")
        try Data("iso".utf8).write(to: iso)
        let vm = try home.create(name: " Fresh ", from: .setup(iso: iso, disk: .init(gigabytes: 64), skipHardwareChecks: true), changes: [(.find("SOUND"), "off")])
        XCTAssertEqual(vm.name, "Fresh"); XCTAssertEqual(vm.disk.lastPathComponent, "disk.vhdx"); XCTAssertTrue(try String(contentsOf: vm.disk, encoding: .utf8).hasSuffix("disk.vhdx 64G\n"))
        let settings = try vm.settings()
        XCTAssertEqual(settings["INSTALL_CD"], iso.path); XCTAssertEqual(settings["IMAGE"], ""); XCTAssertEqual(settings["SOUND"], "off")
        XCTAssertEqual(settings["CPU"], String(SettingKey.usualCPU()))
        XCTAssertGreaterThan(vm.setupAnswers.size, 0)
        XCTAssertThrowsError(try home.create(name: "Small", from: .setup(iso: iso, disk: .init(gigabytes: 8), skipHardwareChecks: true)))
        XCTAssertFalse(files.fileExists(atPath: home.folder.appendingPathComponent("Small").path))
        let plain = try home.create(name: "Plain", from: .setup(iso: iso, disk: .init(gigabytes: 64), skipHardwareChecks: false))
        XCTAssertFalse(files.fileExists(atPath: plain.setupAnswers.path))
    }

    /// Linux gets a clock in UTC and less of the Mac, and nothing that is only for Windows: no CD with VMware Tools, no answers for Setup.
    func testCreatesAVMForLinux() throws {
        try makeRuntime()
        let iso = home.folder.appendingPathComponent("debian.iso"), system = try SettingKey.find("SYSTEM"), other = try home.vm(named: "office")
        try Data("iso".utf8).write(to: iso)
        try files.createDirectory(at: other.driverCD.deletingLastPathComponent(), withIntermediateDirectories: true); try Data("tools".utf8).write(to: other.driverCD)
        let vm = try home.create(name: "Server", from: .setup(iso: iso, disk: .init(gigabytes: 8, format: .qcow2), skipHardwareChecks: true), driverCD: other.driverCD, changes: [(system, "Linux")])
        let settings = try vm.settings()
        XCTAssertEqual(vm.system, .linux); XCTAssertEqual(settings["SYSTEM"], "linux"); XCTAssertEqual(settings["CLOCK"], "utc"); XCTAssertEqual(settings["DRIVER_CD"], "off")
        XCTAssertEqual(settings["RAM_MB"], "4096"); XCTAssertEqual(settings["CPU"], String(min(4, SettingKey.cpuLimit)))
        XCTAssertFalse(files.fileExists(atPath: vm.driverCD.path)); XCTAssertFalse(files.fileExists(atPath: vm.setupAnswers.path))
        let own = try home.create(name: "Own", from: .empty(.init(gigabytes: 20)), changes: [(system, "linux"), (.find("CLOCK"), "local"), (.find("CPU"), "2")])
        XCTAssertEqual(try own.settings()["CLOCK"], "local"); XCTAssertEqual(try own.settings()["CPU"], "2")
        XCTAssertThrowsError(try home.create(name: "Tiny", from: .empty(.init(gigabytes: 4)), changes: [(system, "linux")])) { XCTAssertFalse($0.localizedDescription.contains("Windows"), $0.localizedDescription) }
        XCTAssertThrowsError(try home.create(name: "Wrong", from: .empty(.init(gigabytes: 64)), changes: [(system, "beos")]))

        let plain = try home.create(name: "Plain", from: .empty(.init(gigabytes: 64))) // without SYSTEM as before
        XCTAssertEqual(plain.system, .windows); XCTAssertNil(try plain.settings()["CLOCK"]); XCTAssertEqual(try plain.settings()["DRIVER_CD"], "on"); XCTAssertTrue(files.fileExists(atPath: plain.driverCD.path))
    }

    func testAnswersForSetupAreXML() throws {
        let document = try XMLDocument(xmlString: SetupAnswers.text)
        XCTAssertEqual(try document.nodes(forXPath: "//*[local-name()='Path']").count, SetupAnswers.checks.count)
        XCTAssertTrue(SetupAnswers.text.contains(#"reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f"#))
        XCTAssertFalse(SetupAnswers.text.contains("AcceptEula")) // the licence is for the person to read and accept
    }

    func testUsualSizes() {
        XCTAssertEqual([8, 16, 24, 32, 64, 128].map { SettingKey.usualRAM(ofMac: $0 << 30) / 1024 }, [4, 6, 10, 12, 26, 32])
        XCTAssertEqual([4, 6, 8, 10, 12].map { SettingKey.usualCPU(fastCores: $0) }, [4, 6, 8, 8, 8])
    }

    /// The template for new VMs is for everyone: valid values, no path of anybody's Mac.
    func testTemplate() throws {
        let text = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../app/settings.conf"), encoding: .utf8), settings = Settings(text: text)
        for key in SettingKey.all { if let value = settings[key.name] { XCTAssertNoThrow(try key.check(value), key.name) } }
        XCTAssertFalse(text.contains("/Users/") || text.contains("/Volumes/"))
    }

    func testPortsOfANewVM() {
        XCTAssertEqual(Home.free("3389:3389 8080:80", besides: ["3389:3389", "3390:3389 22:22"]), "3391:3389 8080:80")
        XCTAssertEqual(Home.free("", besides: ["1:1"]), "")
    }

    func testReadsTheImageNameInTheDisk() throws {
        let vm = try home.vm(named: "test"), name = "/Volumes/USB disk/Windows 11.vhd"
        XCTAssertNil(vm.baseImage)
        var disk = Data([0x51, 0x46, 0x49, 0xfb, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0x40, 0, 0, 0, UInt8(name.utf8.count)])
        disk += Data(repeating: 0, count: 0x40 - disk.count) + Data(name.utf8) + Data([1, 2, 3])
        try disk.write(to: vm.disk)
        XCTAssertEqual(vm.baseImage, name)
    }

    func testText() {
        XCTAssertEqual(Text.bytes(7_092_174_848), "6.6 GB"); XCTAssertEqual(Text.bytes(5 << 20), "5 MB")
        XCTAssertEqual(Text.duration(59), "59 s"); XCTAssertEqual(Text.duration(3700), "1 h 1 min"); XCTAssertEqual(Text.duration(90000), "1 d 1 h")
    }
}

final class QMPTests: XCTestCase {
    /// A small server that speaks as QEMU does, with an event between question and answer.
    func serve(at path: String) throws -> Process {
        let code = """
        import socket,sys,json
        s=socket.socket(socket.AF_UNIX); import os; os.chdir(os.path.dirname(sys.argv[1])); s.bind(os.path.basename(sys.argv[1])); s.listen(1); print('ready',flush=True)
        while True:
            c,_=s.accept(); c.sendall(b'{"QMP": {"version": {}}}\\r\\n'); f=c.makefile()
            for line in f:
                q=json.loads(line); n=q['execute']
                if n=='slow': continue
                c.sendall(b'{"event": "STOP", "data": {}}\\r\\n')
                a={'error':{'desc':'no such thing'}} if n=='bad' else {'return':{'got':q.get('arguments',{})}}
                b=(json.dumps(a)+'\\r\\n').encode(); c.sendall(b[:5]); c.sendall(b[5:])
        """
        let server = Process(), out = Pipe()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); server.arguments = ["-I", "-c", code, path]; server.standardOutput = out
        try server.run()
        _ = out.fileHandleForReading.availableData
        return server
    }

    func testTalksToQEMU() throws {
        let short = FileManager.default.temporaryDirectory.appendingPathComponent("q-\(UUID().uuidString.prefix(8))")
        for folder in [short, short.appendingPathComponent(String(repeating: "long name ", count: 12))] { // the second is too long for a socket address
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let path = folder.appendingPathComponent("vm.qmp").path, server = try serve(at: path), here = FileManager.default.currentDirectoryPath
            defer { server.terminate() }
            let qmp = try QMP(path: path, timeout: 1)
            XCTAssertEqual(((try qmp.command("echo", ["a": "Oʻzbek"]) as? [String: Any])?["got"] as? [String: String])?["a"], "Oʻzbek")
            XCTAssertThrowsError(try qmp.command("bad")) { XCTAssertTrue($0.localizedDescription.contains("no such thing")) }
            XCTAssertThrowsError(try qmp.command("slow")) { XCTAssertTrue($0.localizedDescription.contains("does not answer")) }
            XCTAssertEqual(FileManager.default.currentDirectoryPath, here)
        }
        XCTAssertThrowsError(try QMP(path: short.appendingPathComponent("none").path))
        try FileManager.default.removeItem(at: short)
    }
}
