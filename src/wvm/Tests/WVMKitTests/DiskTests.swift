import XCTest
@testable import WVMKit

/// With the real qemu-img of the last build (.build/stage), on small disks in a folder with a difficult name.
final class DiskTests: XCTestCase {
    var home: Home!, place: URL!
    let files = FileManager.default

    override func setUpWithError() throws {
        var folder = URL(fileURLWithPath: #filePath)
        while folder.path != "/", !files.isExecutableFile(atPath: folder.appendingPathComponent(".build/stage/bin/qemu-img").path) { folder.deleteLastPathComponent() }
        guard folder.path != "/" else { throw XCTSkip("There is no .build/stage/bin/qemu-img. Build WVM first.") }
        home = Home(folder: files.temporaryDirectory.appendingPathComponent("wvm-disks-\(UUID().uuidString)"), runtime: folder.appendingPathComponent(".build/stage"))
        place = home.folder.appendingPathComponent("Disks, o‘zim 'va' G‘ulom")
        try files.createDirectory(at: place, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { if let home { try files.removeItem(at: home.folder) } }

    // MARK: Helpers

    @discardableResult
    func image(_ arguments: String..., line: UInt = #line) throws -> String {
        let done = try WVMKit.run(home.imageTool.path, arguments)
        XCTAssertEqual(done.status, 0, done.output, line: line)
        return done.output
    }
    func file(_ name: String) -> URL { place.appendingPathComponent(name) }
    /// 40 MB with random data at the start, in the middle and at the very end.
    func source(_ name: String = "source.img", megabytes: Int = 40) throws -> URL {
        let url = file(name)
        files.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(megabytes) << 20)
        for (offset, count) in [(0, 100_000), (9 << 20, 3 << 20), ((megabytes << 20) - 70_000, 70_000)] {
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data((0..<count).map { _ in UInt8.random(in: 1...255) }))
        }
        return url
    }
    func same(_ a: URL, _ b: URL, line: UInt = #line) throws {
        let done = try WVMKit.run(home.imageTool.path, ["compare", "-f", DiskFormat(file: a)!.tool, "-F", DiskFormat(file: b)!.tool, a.path, b.path])
        XCTAssertEqual(done.status, 0, "\(a.lastPathComponent) and \(b.lastPathComponent): \(done.output)", line: line)
    }
    func disk(_ format: DiskFormat, from raw: URL, _ name: String = "disk one") throws -> URL {
        let url = file("\(name).\(format.rawValue)")
        try image("convert", "-f", "raw", "-O", format.tool, raw.path, url.path)
        return url
    }
    func makeVM(_ name: String, disk source: URL? = nil, base: URL? = nil, settings: String = "") throws -> VM {
        let vm = VM(folder: home.folder.appendingPathComponent(name), home: home)
        for part in ["disk", "backup", "cache", "firmware"] { try files.createDirectory(at: vm.folder.appendingPathComponent(part), withIntermediateDirectories: true) }
        try "CPU=2\n\(settings)".write(to: vm.settingsFile, atomically: true, encoding: .utf8)
        if let base { try image("create", "-q", "-f", "qcow2", "-b", base.path, "-F", DiskFormat(file: base)!.tool, vm.disk.path) }
        else if let source { try files.copyItem(at: source, to: vm.folder.appendingPathComponent("disk/disk.\(source.pathExtension)")) }
        else { try image("create", "-q", "-f", "qcow2", vm.disk.path, "40M") }
        return vm
    }
    func fails(_ text: String, line: UInt = #line, _ work: () throws -> Void) {
        XCTAssertThrowsError(try work(), line: line) { XCTAssertTrue($0.localizedDescription.contains(text), $0.localizedDescription, line: line) }
    }
    func noLeftovers(line: UInt = #line) throws {
        let all = (files.enumerator(atPath: home.folder.path)?.allObjects as? [String]) ?? []
        XCTAssertEqual(all.filter { $0.hasSuffix(".partial") }, [], line: line)
    }

    // MARK: Create

    func testCreatesEveryFormat() throws {
        let empty = file("empty.img")
        try image("create", "-q", "-f", "raw", empty.path, "1G")
        for format in DiskFormat.allCases {
            for fixed in [false, true] {
                let url = file("\(format) \(fixed ? "fixed" : "grows").\(format.rawValue)")
                try DiskImage.create(url, format: format, gigabytes: 1, fixed: fixed, with: home)
                let made = try DiskImage.read(url, with: home)
                XCTAssertEqual(made.size, 1 << 30, url.lastPathComponent); XCTAssertEqual(made.format, format); XCTAssertNil(made.base); XCTAssertFalse(made.isDamaged)
                if fixed { XCTAssertGreaterThanOrEqual(url.used, 1 << 30, url.lastPathComponent) } else { XCTAssertLessThan(url.used, 32 << 20, url.lastPathComponent) }
                XCTAssertEqual(made.isFixed, fixed && [.vhd, .vhdx, .vdi].contains(format), url.lastPathComponent)
                XCTAssertNil(try made.damage(with: home), url.lastPathComponent)
                try same(empty, url)
                fails("already exists") { try DiskImage.create(url, format: format, gigabytes: 2, with: home) }
                XCTAssertEqual(try DiskImage.read(url, with: home).size, 1 << 30)
                try files.removeItem(at: url)
            }
        }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: place.path), ["empty.img"]) // a disk is one file
    }

    func testRefusesWrongNewDisks() throws {
        fails("must end in .vhdx") { try DiskImage.create(file("a.vhd"), format: .vhdx, gigabytes: 1, with: home) }
        fails("1 to 2040") { try DiskImage.create(file("a.vhd"), format: .vhd, gigabytes: 2041, with: home) }
        for size in [0, -1, 65537, Int.max] { XCTAssertThrowsError(try DiskImage.create(file("a.qcow2"), format: .qcow2, gigabytes: size, with: home)) }
        fails("no folder") { try DiskImage.create(file("none/a.vhd"), format: .vhd, gigabytes: 1, with: home) }
        fails("is missing") { try DiskImage.create(file("a.vhd"), format: .vhd, gigabytes: 2040, fixed: true, with: home) }
        let vm = try makeVM("Test")
        fails("Test starts from") { try DiskImage.create(vm.folder.appendingPathComponent("disk/disk.img"), format: .img, gigabytes: 1, with: home) }
        XCTAssertEqual(try files.contentsOfDirectory(atPath: place.path), [])
    }

    /// Windows reads the size from the footer and wants its checksum right.
    func testVHDFooter() throws {
        for (fixed, kind) in [(false, UInt8(3)), (true, 2)] {
            let url = file("f\(fixed).vhd")
            try DiskImage.create(url, format: .vhd, gigabytes: 3, fixed: fixed, with: home)
            let handle = try FileHandle(forReadingFrom: url)
            try handle.seek(toOffset: UInt64(url.size - 512))
            let footer = [UInt8](try XCTUnwrap(try handle.readToEnd()))
            func number(_ range: Range<Int>) -> UInt64 { footer[range].reduce(0) { $0 << 8 | UInt64($1) } }
            XCTAssertEqual(String(decoding: footer[0..<8], as: UTF8.self), "conectix"); XCTAssertEqual(number(48..<56), 3 << 30); XCTAssertEqual(footer[63], kind)
            let sum = footer.enumerated().filter { !(64..<68).contains($0.offset) }.reduce(UInt32(0)) { $0 &+ UInt32($1.element) }
            XCTAssertEqual(UInt32(number(64..<68)), ~sum)
            if fixed { XCTAssertEqual(url.size, 3 << 30 + 512) }
        }
    }

    func testAVMDKKnowsItsName() throws {
        let raw = try source(), url = file("for vmware.vmdk")
        try DiskImage.read(raw, with: home).convert(to: url, format: .vmdk, with: home)
        let start = String(decoding: try FileHandle(forReadingFrom: url).read(upToCount: 8192) ?? Data(), as: UTF8.self)
        XCTAssertTrue(start.contains("SPARSE \"for vmware.vmdk\"")); XCTAssertFalse(start.contains(".partial"))
        try same(raw, url)
    }

    // MARK: Grow

    func testGrowsEveryFormat() throws {
        let raw = try source()
        for format in DiskFormat.allCases {
            let url = try disk(format, from: raw), before = try DiskImage.read(url, with: home)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            XCTAssertEqual(setxattr(url.path, "test.mark", "x", 1, 0, 0), 0)
            let last = Box(0)
            try before.grow(to: 1, with: home) { XCTAssertGreaterThanOrEqual($0, last.value); last.value = $0 }
            XCTAssertEqual(last.value, 1)
            let after = try DiskImage.read(url, with: home)
            XCTAssertEqual(after.size, 1 << 30, "\(format)"); XCTAssertLessThan(after.used, 100 << 20, "\(format)"); XCTAssertNil(try after.damage(with: home))
            XCTAssertEqual(try files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600); XCTAssertEqual(getxattr(url.path, "test.mark", nil, 0, 0, 0), 1)
            try same(raw, url)
            fails("only be made larger") { try after.grow(to: 1, with: home) }
            fails("only be made larger") { try before.grow(to: 1, with: home) } // knows an old size
            XCTAssertEqual(try DiskImage.read(url, with: home), after)
        }
        try noLeftovers()
    }

    func testAFixedDiskStaysFixed() throws {
        let raw = try source()
        for format in [DiskFormat.vhd, .vhdx, .vdi] {
            let url = file("fixed.\(format.rawValue)")
            try DiskImage.read(raw, with: home).convert(to: url, format: format, fixed: true, with: home)
            let before = try DiskImage.read(url, with: home)
            XCTAssertTrue(before.isFixed); XCTAssertGreaterThanOrEqual(before.used, 40 << 20)
            fails("fixed size") { try before.compact(with: home) }
            try before.grow(to: 1, with: home)
            let after = try DiskImage.read(url, with: home)
            XCTAssertTrue(after.isFixed); XCTAssertEqual(after.size, 1 << 30); XCTAssertGreaterThanOrEqual(after.used, 1 << 30)
            try same(raw, url)
        }
    }

    // MARK: Convert

    /// From two formats to all, and from all to VHDX. The other pairs work the same way and would only take time.
    func testConvertsBetweenFormats() throws {
        let raw = try source()
        for from in DiskFormat.allCases {
            let url = try disk(from, from: raw), disk = try DiskImage.read(url, with: home)
            for to in from == .qcow2 || from == .vhd ? DiskFormat.allCases : [.vhdx] {
                let target = file("\(from) to.\(to.rawValue)"), fixed = from == .qcow2
                try disk.convert(to: target, format: to, fixed: fixed, with: home)
                try same(raw, target)
                let made = try DiskImage.read(target, with: home)
                XCTAssertEqual(made.size, disk.size, "\(from) to \(to)"); XCTAssertNil(try made.damage(with: home))
                if fixed { XCTAssertGreaterThanOrEqual(target.used, 40 << 20, "\(to)") } else { XCTAssertLessThan(target.used, 34 << 20, "\(to)") }
            }
            try same(raw, url)
        }
        try noLeftovers()
    }

    /// A drive for Windows has no sparse files, so the empty parts of a VHDX would take space there.
    func testAVHDXIsShortOnADriveForWindows() throws {
        let drive = file("exFAT"), image = file("exFAT.sparseimage")
        try files.createDirectory(at: drive, withIntermediateDirectories: true)
        guard try WVMKit.run("/usr/bin/hdiutil", ["create", "-quiet", "-size", "600m", "-type", "SPARSE", "-fs", "ExFAT", "-volname", "WVMTEST", image.path]).status == 0,
              try WVMKit.run("/usr/bin/hdiutil", ["attach", "-quiet", "-nobrowse", "-mountpoint", drive.path, image.path]).status == 0 else { throw XCTSkip("no drive") }
        defer { _ = try? WVMKit.run("/usr/bin/hdiutil", ["detach", "-quiet", "-force", drive.path]) }
        let disk = file("scattered.img"), handle = try { files.createFile(atPath: disk.path, contents: nil); return try FileHandle(forWritingTo: disk) }()
        try handle.truncate(atOffset: 400 << 20)
        for megabyte in stride(from: 0, to: 400, by: 20) { try handle.seek(toOffset: UInt64(megabyte) << 20); try handle.write(contentsOf: Data(repeating: 7, count: 4096)) }
        try handle.close()
        let source = try DiskImage.read(disk, with: home), onMac = file("mac.vhdx"), away = drive.appendingPathComponent("away.vhdx")
        try source.convert(to: onMac, format: .vhdx, with: home); try source.convert(to: away, format: .vhdx, with: home)
        XCTAssertGreaterThan(onMac.size, 160 << 20) /* 20 blocks of 8 MB; a larger disk has 32 MB */; XCTAssertLessThan(away.size, 40 << 20)
        for one in [onMac, away] { try self.image("compare", "-f", "raw", "-F", "vhdx", disk.path, one.path) }
    }

    func testConvertNeverOverwrites() throws {
        let raw = try source(), disk = try DiskImage.read(raw, with: home), target = file("there.vhdx")
        try Data("mine".utf8).write(to: target)
        fails("already exists") { try disk.convert(to: target, format: .vhdx, with: home) }
        fails("already exists") { try disk.convert(to: raw, format: .img, with: home) }
        let late = file("late.vhdx") // appears while the copy is made
        fails("already exists") { try disk.convert(to: late, format: .vhdx, with: home) { _ in try? Data("mine".utf8).write(to: late) } }
        for url in [target, late] { XCTAssertEqual(try Data(contentsOf: url), Data("mine".utf8)) }
        fails("must end in .vdi") { try disk.convert(to: file("x.vhdx"), format: .vdi, with: home) }
        try noLeftovers()
    }

    func testStopsWhenItsTaskIsCancelled() async throws {
        let raw = file("large.img"), piece = Data((0..<(4 << 20)).map { _ in UInt8.random(in: 1...255) }), home = home!
        files.createFile(atPath: raw.path, contents: nil)
        let handle = try FileHandle(forWritingTo: raw)
        for _ in 0..<150 { try handle.write(contentsOf: piece) }
        try handle.close()
        let vhd = file("large.vhd"), target = file("copy.vhdx"), disk = try DiskImage.read(raw, with: home)
        try image("convert", "-f", "raw", "-O", "vpc", raw.path, vhd.path)
        let before = try files.attributesOfItem(atPath: vhd.path)[.systemFileNumber] as? Int, old = try DiskImage.read(vhd, with: home)
        for work in [{ @Sendable (step: @escaping DiskImage.Progress) in try disk.convert(to: target, format: .vhdx, with: home, progress: step) },
                     { @Sendable (step: @escaping DiskImage.Progress) in try old.grow(to: 5, with: home, progress: step) }] {
            let began = expectation(description: "began")
            began.assertForOverFulfill = false
            let task = Task.detached { try work { if $0 > 0.05 { began.fulfill() } } }
            await fulfillment(of: [began], timeout: 30)
            let stop = Date()
            task.cancel()
            do { try await task.value; XCTFail("It was not stopped") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
            XCTAssertLessThan(Date().timeIntervalSince(stop), 2)
            try noLeftovers()
        }
        XCTAssertFalse(files.fileExists(atPath: target.path))
        XCTAssertEqual(try files.attributesOfItem(atPath: vhd.path)[.systemFileNumber] as? Int, before); XCTAssertEqual(try DiskImage.read(vhd, with: home), old)
    }

    // MARK: Compact

    func testCompactGivesSpaceBack() throws {
        let raw = try source()
        for format in DiskFormat.allCases {
            let url = file("full.\(format.rawValue)")
            try image("convert", "-S", "0", "-f", "raw", "-O", format.tool, raw.path, url.path) // zeros take space too
            let before = try DiskImage.read(url, with: home)
            XCTAssertGreaterThanOrEqual(before.used, 40 << 20, "\(format)")
            try before.compact(with: home)
            let after = try DiskImage.read(url, with: home)
            XCTAssertLessThan(after.used, 34 << 20, "\(format)"); XCTAssertEqual(after.size, before.size)
            try same(raw, url)
            let number = try files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int
            try after.compact(with: home) // nothing to gain: the file stays
            XCTAssertEqual(try files.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int, number, "\(format)")
        }
        try noLeftovers()
    }

    func testKeepsSnapshotsOfOtherPrograms() throws {
        let url = try disk(.qcow2, from: source())
        try image("snapshot", "-c", "before", url.path)
        fails("snapshots") { try DiskImage.read(url, with: home).compact(with: home) }
        try DiskImage.read(url, with: home).grow(to: 1, with: home)
        XCTAssertTrue(try image("snapshot", "-l", url.path).contains("before"))
    }

    // MARK: Disks on a base image

    func testADiskOnABaseImage() throws {
        let raw = try source(), base = try disk(.vhd, from: raw, "Windows 11"), vm = try makeVM("Office", base: base), kept = try Data(contentsOf: base)
        // What Windows changed: the overlay holds only that.
        let changed = file("changed.img")
        try files.copyItem(at: raw, to: changed)
        let handle = try FileHandle(forWritingTo: changed)
        try handle.seek(toOffset: 20 << 20); try handle.write(contentsOf: Data((0..<(2 << 20)).map { _ in UInt8.random(in: 1...255) }))
        try handle.seek(toOffset: 10 << 20); try handle.write(contentsOf: Data(count: 1 << 20)) // zeros over data of the base
        try handle.close()
        try files.removeItem(at: vm.disk)
        try image("convert", "-f", "raw", "-O", "qcow2", changed.path, vm.disk.path)
        try image("rebase", "-f", "qcow2", "-b", base.path, "-F", "vpc", vm.disk.path)
        let backup = try vm.backUp(), saved = try Data(contentsOf: vm.backupDisk(backup.stamp))

        try DiskImage.read(vm.disk, with: home).grow(to: 1, with: home)
        var now = try DiskImage.read(vm.disk, with: home)
        XCTAssertEqual(now.size, 1 << 30); XCTAssertEqual(now.base, base.path); try same(changed, vm.disk)
        try now.compact(with: home)
        now = try DiskImage.read(vm.disk, with: home)
        XCTAssertEqual(now.size, 1 << 30); XCTAssertEqual(now.base, base.path); XCTAssertEqual(vm.baseImage, base.path); try same(changed, vm.disk)

        let whole = file("whole.vhdx")
        try now.convert(to: whole, format: .vhdx, with: home)
        XCTAssertNil(try DiskImage.read(whole, with: home).base); try same(changed, whole)

        XCTAssertEqual(try home.users(of: base).map(\.name), ["Office"]); XCTAssertEqual(try home.users(of: whole).count, 0)
        for work in [{ try DiskImage.read(base, with: self.home).grow(to: 2, with: self.home) }, { try DiskImage.read(base, with: self.home).compact(with: self.home) }] { fails("base image of Office", work) }
        fails("backup of Office") { try DiskImage.read(vm.backupDisk(backup.stamp), with: home).grow(to: 2, with: home) }
        XCTAssertEqual(try Data(contentsOf: vm.backupDisk(backup.stamp)), saved); XCTAssertEqual(try Data(contentsOf: base), kept)

        // The backup still needs the base when the disk does not.
        try files.removeItem(at: vm.disk)
        try image("create", "-q", "-f", "qcow2", vm.disk.path, "40M")
        XCTAssertEqual(try home.users(of: base).map(\.name), ["Office"])

        _ = try vm.restore(backup.stamp)
        try files.moveItem(at: base, to: file("moved.vhd"))
        XCTAssertEqual(try DiskImage.read(vm.disk, with: home).base, base.path)
        for work in [{ try DiskImage.read(vm.disk, with: self.home).grow(to: 2, with: self.home) }, { _ = try DiskImage.read(vm.disk, with: self.home).damage(with: self.home) },
                     { try DiskImage.read(vm.disk, with: self.home).convert(to: self.file("n.vhd"), format: .vhd, with: self.home) }] { fails("base image of disk.qcow2 is missing", work) }
        try noLeftovers()
    }

    func testABaseWithARelativeName() throws {
        let raw = try source(), base = try disk(.vhd, from: raw, "base"), url = file("top.qcow2")
        try image("convert", "-S", "0", "-f", "raw", "-O", "qcow2", raw.path, url.path)
        try image("rebase", "-u", "-f", "qcow2", "-b", base.lastPathComponent, "-F", "vpc", url.path)
        XCTAssertEqual(DiskImage.bases(of: url).map(\.path), [base.path])
        try DiskImage.read(url, with: home).compact(with: home)
        XCTAssertEqual(DiskImage.baseName(of: url), "base.vhd"); XCTAssertLessThan(url.used, 34 << 20); try same(raw, url)
    }

    func testKnowsAFileByAllOfItsNames() throws {
        let raw = try source(), base = try disk(.vhd, from: raw, "Base"), vm = try makeVM("A", base: base), link = file("link.vhd"), hard = file("hard.vhd")
        try files.createSymbolicLink(at: link, withDestinationURL: base); try files.linkItem(at: base, to: hard)
        var names = [link, hard, URL(fileURLWithPath: base.path.uppercased().hasPrefix("/PRIVATE") ? base.path : "/private" + base.path), place.appendingPathComponent("../\(place.lastPathComponent)/Base.vhd")]
        if files.fileExists(atPath: file("BASE.VHD").path) { names.append(file("BASE.VHD")) }
        for name in names where files.fileExists(atPath: name.path) { XCTAssertEqual(try home.users(of: name).map(\.name), [vm.name], name.path); fails("base image of A") { try DiskImage.read(name, with: home).grow(to: 1, with: home) } }
    }

    /// Growing through a symlink changes the disk, not the link.
    func testGrowsBehindASymlink() throws {
        let raw = try source(), url = try disk(.vhdx, from: raw), link = file("link.vhdx")
        try files.createSymbolicLink(at: link, withDestinationURL: url)
        try DiskImage.read(link, with: home).grow(to: 1, with: home)
        XCTAssertEqual(try files.destinationOfSymbolicLink(atPath: link.path), url.path); XCTAssertEqual(try DiskImage.read(url, with: home).size, 1 << 30)
    }

    // MARK: Disks that must not be touched

    func testLeavesTheOldFileWhenSomethingComesBetween() throws {
        let raw = try source(), url = try disk(.vhdx, from: raw), before = try DiskImage.read(url, with: home)
        fails("in the meantime") { try before.grow(to: 1, with: home) { _ in utimes(url.path, nil) } }
        XCTAssertEqual(try DiskImage.read(url, with: home), before)
        let home = home!, other = home.folder.appendingPathComponent("New/New.wvm") // a VM that is made from this disk while it grows
        fails("base image of New") {
            try before.grow(to: 1, with: home) { _ in
                try? FileManager.default.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? "IMAGE=\"\(url.path)\"".write(to: other, atomically: true, encoding: .utf8)
            }
        }
        XCTAssertEqual(try DiskImage.read(url, with: home), before); try same(raw, url); try noLeftovers()
    }

    func testRefusesFilesThatCannotBeWritten() throws {
        let raw = try source()
        for format in [DiskFormat.vhd, .qcow2] {
            let url = try disk(format, from: raw), before = try DiskImage.read(url, with: home)
            try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
            fails("read-only") { try before.grow(to: 1, with: home) }; fails("read-only") { try before.compact(with: home) }
            XCTAssertNil(try before.damage(with: home))
            try before.convert(to: file("copy of \(format).vdi"), format: .vdi, with: home)
            XCTAssertEqual(try DiskImage.read(url, with: home).size, before.size)
        }
    }

    func testCleansUpAfterACrash() throws {
        let raw = try source(), url = try disk(.vhd, from: raw), left = url.appendingPathExtension("partial")
        try Data("half".utf8).write(to: left)
        let other = try FileHandle(forReadingFrom: left) // somebody is still busy with it
        fails("already working") { try DiskImage.read(url, with: home).grow(to: 1, with: home) }
        XCTAssertEqual(try Data(contentsOf: left), Data("half".utf8))
        try other.close()
        try DiskImage.read(url, with: home).grow(to: 1, with: home)
        try same(raw, url); try noLeftovers()
    }

    /// An empty PC without Windows, in the folder of the VM as WVM starts it.
    func testADiskOfARunningVM() throws {
        let engine = home.runtime.appendingPathComponent("WVM.app/Contents/MacOS/WVM")
        guard files.isExecutableFile(atPath: engine.path) else { throw XCTSkip("There is no engine in .build/stage") }
        let raw = try source(), base = try disk(.vhd, from: raw, "base"), extra = try disk(.vhdx, from: raw, "extra")
        let vm = try makeVM("Running", base: base, settings: "DISK2=\"\(extra.path)\"\n"), free = try makeVM("Off")
        let pc = Process()
        pc.executableURL = engine; pc.currentDirectoryURL = vm.folder
        pc.environment = ProcessInfo.processInfo.environment.merging(["DYLD_LIBRARY_PATH": home.runtime.appendingPathComponent("lib").path]) { $1 }
        pc.arguments = ["-L", home.runtime.appendingPathComponent("pc-bios").path, "-machine", "q35", "-accel", "tcg", "-m", "64", "-S", "-nodefaults", "-display", "none", "-qmp", "unix:cache/vm.qmp,server,nowait",
                        "-drive", "id=a,if=none,format=qcow2,file=disk/disk.qcow2", "-device", "ide-hd,drive=a", "-drive", "id=b,if=none,format=vhdx,file=\(extra.path.replacingOccurrences(of: ",", with: ",,"))", "-device", "ide-hd,drive=b,bus=ide.1"]
        pc.standardOutput = FileHandle.nullDevice; pc.standardError = FileHandle.nullDevice
        try pc.run()
        defer { pc.terminate(); pc.waitUntilExit() }
        let end = Date().addingTimeInterval(20)
        while (try? QMP(path: vm.controlSocket, timeout: 1)) == nil, Date() < end { usleep(100_000) }
        // VM.isRunning does not know a folder in /private/var, where tests are. Then the open file is what protects the disk.
        let reason = vm.isRunning ? "Running is running" : "Another program is using"
        for (url, size) in [(vm.disk, raw.size), (extra, raw.size)] {
            let disk = try DiskImage.read(url, with: home)
            XCTAssertGreaterThanOrEqual(disk.size, size)
            fails(reason) { try disk.grow(to: 1, with: home) }; fails(reason) { try disk.compact(with: home) }
            fails(reason) { _ = try disk.damage(with: home) }; fails(reason) { try disk.convert(to: file("no.vdi"), format: .vdi, with: home) }
        }
        XCTAssertEqual(try home.disks().filter(\.isDamaged), [])
        XCTAssertNil(try DiskImage.read(base, with: home).damage(with: home)) // a base image is only read
        try DiskImage.read(base, with: home).convert(to: file("yes.vdi"), format: .vdi, with: home); try same(raw, file("yes.vdi"))
        fails(reason) { try vm.attach(raw) }; fails(reason) { try vm.detach(extra) }; fails("belongs to Running") { try free.attach(extra) }
        try noLeftovers()
    }

    func testRefusesADiskThatAnotherProgramUses() throws {
        let url = try disk(.vdi, from: source()), handle = try FileHandle(forReadingFrom: url), disk = try DiskImage.read(url, with: home)
        fails("Another program") { try disk.grow(to: 1, with: home) }; fails("Another program") { try disk.convert(to: file("x.vhd"), format: .vhd, with: home) }
        try handle.close()
    }

    // MARK: Read, check and list

    func testReadsAndRefuses() throws {
        let raw = try source(), vhdx = try disk(.vhdx, from: raw)
        fails("no file") { _ = try DiskImage.read(file("none.vhd"), with: home) }; fails("not a disk that WVM knows") { _ = try DiskImage.read(file("a.iso"), with: home) }; fails("no file") { _ = try DiskImage.read(place.appendingPathExtension("vhd"), with: home) }
        for wrong in ["wrong.vhd", "wrong.img"] {
            try files.copyItem(at: vhdx, to: file(wrong))
            fails("Rename it to wrong.vhdx") { _ = try DiskImage.read(file(wrong), with: home) }
        }
        try Data("not a disk".utf8).write(to: file("text.vmdk"))
        fails("cannot be read") { _ = try DiskImage.read(file("text.vmdk"), with: home) }
        let old = file("old style.RAW")
        try files.copyItem(at: raw, to: old)
        XCTAssertEqual(try DiskImage.read(old, with: home).format, .img)
        XCTAssertTrue(DiskImage.reason("qemu-img: Could not open '/a': VHDX image file '/a' opened read-only, but contains a log that needs to be replayed.").contains("not closed properly"))
        XCTAssertEqual(DiskImage.reason("qemu-img: Could not open '/it's/a.vhd': invalid VPC image"), "invalid VPC image")
    }

    func testFindsDamage() throws {
        let raw = try source(), good = try disk(.qcow2, from: raw), vhd = try disk(.vhd, from: raw)
        XCTAssertNil(try DiskImage.read(good, with: home).damage(with: home))
        func damage(_ url: URL, at offset: UInt64, _ data: Data) throws { let handle = try FileHandle(forWritingTo: url); try handle.seek(toOffset: offset); try handle.write(contentsOf: data); try handle.close() }
        try damage(good, at: 0x20000, Data(repeating: 0, count: 64)) // the numbers of users of each part of the file
        XCTAssertTrue(try XCTUnwrap(DiskImage.read(good, with: home).damage(with: home)).contains("error"))
        let whole = try DiskImage.read(vhd, with: home)
        for missing in [Int64(100), 2 << 20] {
            let handle = try FileHandle(forWritingTo: vhd)
            try handle.truncate(atOffset: UInt64(vhd.size - missing)); try handle.close()
            XCTAssertTrue(try XCTUnwrap(whole.damage(with: home)).contains("not finished"), "\(missing)")
        }
        try Data("text".utf8).write(to: file("text.vdi"))
        XCTAssertTrue(try XCTUnwrap(DiskImage.damage(of: file("text.vdi"), with: home)).contains("cannot be read"))
        let broken = DiskImage(file: file("text.vdi"), format: .vdi, size: 0, used: 0, base: nil, isDamaged: true)
        fails("cannot be read") { try broken.grow(to: 1, with: home) }
    }

    func testListsAllDisks() throws {
        let raw = try source(), base = try disk(.vhd, from: raw, "base"), extra = try disk(.vdi, from: raw, "extra")
        let a = try makeVM("A", base: base, settings: "DISK3=\"\(extra.path)\"\nDISK4=\"/not/connected.vhd\"\n"), b = try makeVM("B", base: base)
        _ = try a.backUp()
        let left = b.folder.appendingPathComponent("disk/old copy.vmdk"), broken = b.folder.appendingPathComponent("broken.vhdx")
        try files.copyItem(at: disk(.vmdk, from: raw), to: left); try Data("x".utf8).write(to: broken); try Data("x".utf8).write(to: b.folder.appendingPathComponent("disk/x-flat.vmdk"))
        let new = home.folder.appendingPathComponent("new.vhd") // directly in the folder of the VMs; "extra" in a folder next to them is found through its VM
        try DiskImage.create(new, format: .vhd, gigabytes: 1, with: home)
        _ = try disk(.vdi, from: raw, "of somebody else")
        let all = try home.disks()
        XCTAssertEqual(all.map { $0.file.real.path }.sorted(), [a.disk, base, extra, b.disk, left, broken, new].map { $0.real.path }.sorted())
        XCTAssertEqual(all.filter(\.isDamaged).map { $0.file.lastPathComponent }, ["broken.vhdx"])
        XCTAssertEqual(try home.users(of: base).map(\.name), ["A", "B"]); XCTAssertEqual(try home.users(of: extra).map(\.name), ["A"]); XCTAssertEqual(try home.users(of: left).count, 0)
    }

    // MARK: Attach

    func testAttachesAndDetaches() throws {
        let raw = try source(), base = try disk(.vhd, from: raw, "base"), vm = try makeVM("A", base: base), other = try makeVM("B")
        let disks = try (1...5).map { number in try disk(.vhdx, from: raw, "D: №\(number), o‘zim's") }
        for one in disks.prefix(4) { try vm.attach(one) }
        XCTAssertEqual(vm.extraDisks.map(\.path), disks.prefix(4).map(\.path))
        fails("four more disks") { try vm.attach(disks[4]) }; fails("has D: №1, o‘zim's.vhdx already") { try vm.attach(disks[0]) }; fails("belongs to A") { try other.attach(disks[0]) }
        try vm.detach(disks[1])
        XCTAssertEqual(vm.extraDisks.map(\.path), [0, 2, 3].map { disks[$0].path }); XCTAssertTrue(files.fileExists(atPath: disks[1].path))
        try vm.attach(disks[4]) // takes the free place, and the others keep theirs
        XCTAssertEqual(try vm.settings()["DISK3"], disks[4].path)
        fails("not attached") { try vm.detach(disks[1]) }; fails("starts from") { try vm.detach(vm.disk) }
        fails("base image of A") { try other.attach(base) }; fails("belongs to A") { try other.attach(vm.disk) }; fails("no file") { try other.attach(file("none.vhd")) }; fails("not a disk") { try other.attach(place) }
        let stamp = try vm.backUp().stamp
        fails("backup of A") { try other.attach(vm.backupDisk(stamp)) }
        try image("convert", "-f", "raw", "-O", "vmdk", "-o", "subformat=streamOptimized", raw.path, file("stream.vmdk").path)
        fails("for transport") { try other.attach(file("stream.vmdk")) }
        try files.removeItem(at: disks[0]); try vm.detach(disks[0]) // its drive is gone
        XCTAssertEqual(vm.extraDisks.count, 3)
    }
}

private final class Box: @unchecked Sendable { var value: Double; init(_ value: Double) { self.value = value } }
