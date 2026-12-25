import XCTest
@testable import WVMKit

final class LogsTests: XCTestCase {
    var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("wvm-logs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func write(_ text: String, to name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: file) // the same file, as a shell's > does it
        return file
    }
    func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
    func vm() throws -> VM {
        let home = Home(folder: folder.appendingPathComponent("home")), vm = VM(folder: home.folder.appendingPathComponent("Windows 11"), home: home)
        try FileManager.default.createDirectory(at: vm.logs, withIntermediateDirectories: true)
        return vm
    }

    func testReadsTheEndOnLineBorders() throws {
        let file = try write("first\nsecond\nthird\nfourth\n", to: "a.log")
        for (limit, expected) in [(100, ["first", "second", "third", "fourth"]), (26, ["first", "second", "third", "fourth"]), (25, ["second", "third", "fourth"]),
                                  (13, ["third", "fourth"]), (12, ["fourth"]), (7, ["fourth"])] {
            var tail = LogTail(file, limit: limit)
            XCTAssertTrue(tail.update())
            XCTAssertEqual(tail.lines.map(\.text), expected, "\(limit)")
            XCTAssertEqual(tail.isCut, limit < 26, "\(limit)")
            XCTAssertFalse(tail.update(), "\(limit)")
        }
    }

    func testFollowsAFileThatGrows() throws {
        let file = try write("one\ntw", to: "a.log")
        var tail = LogTail(file, limit: 100)
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines.map(\.text), ["one", "tw"])
        XCTAssertFalse(tail.update())
        try append("o\n", to: file)
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines.map(\.text), ["one", "two"])
        try append("three\n\nfour\n", to: file)
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines.map(\.text), ["one", "two", "three", "", "four"])
        // It never keeps more than twice the limit.
        for number in 0..<200 { try append("line \(number)\n", to: file); _ = tail.update(); XCTAssertLessThan(tail.lines.count, 60) }
        XCTAssertEqual(tail.lines.last?.text, "line 199"); XCTAssertTrue(tail.isCut)
        try append(String(repeating: "much at once\n", count: 1000), to: file)
        XCTAssertTrue(tail.update()); XCTAssertEqual(Set(tail.lines.map(\.text)), ["much at once"])
    }

    func testNoticesANewRun() throws {
        let file = try write("old one\nold two\n", to: "a.log")
        var tail = LogTail(file, limit: 1000)
        _ = tail.update()
        try write("new one\nnew two\nnew three\n", to: "a.log").checkIsFile() // longer than the old text
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines.map(\.text), ["new one", "new two", "new three"])
        try write("short\n", to: "a.log").checkIsFile()
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines.map(\.text), ["short"])
        try write("", to: "a.log").checkIsFile()
        XCTAssertTrue(tail.update()); XCTAssertEqual(tail.lines, [])
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(tail.update())
    }

    func testStrangeBytes() throws {
        let file = folder.appendingPathComponent("a.log")
        try (Data("dos\r\n\u{1b}[31mred\n".utf8) + Data([0xff, 0xfe, 10]) + Data(repeating: 65, count: 9000)).write(to: file)
        var tail = LogTail(file, limit: 1 << 20)
        _ = tail.update()
        XCTAssertEqual(tail.lines.count, 4)
        XCTAssertEqual(tail.lines[0].text, "dos"); XCTAssertEqual(tail.lines[1].text, "[31mred"); XCTAssertEqual(tail.lines[3].text.count, 4001)
    }

    func testLevels() {
        let expected: [(LogLine.Level, [String])] = [
            (.noise, ["[hvdbt-ring-evict] victim=0 gen=1->5 evictions=1 slot_cc=62020976/63963136", "[hvdbt-flush] all=0 p0(cc=215591028/260046848)",
                      "VMVGA-HANDOFF end site=vmware_vga_gmr.c:1488", "VMVGA-RENDER-THREAD enabled", "warn:  AERO-PIPELINE-COMPILE 21 ms (async)",
                      "WVM: info: hvdbt: vCPU 6 joins at rip 0x7ed8f066", "warn:  Failed to open D3DKMT adapter",
                      "warn:  D3DKMTOpenAdapterFromLuid: Not available on this platform."]),
            (.normal, ["VMVGA: SVGA3D initialized (DXVK D3D9 ready, D3D11=ready, vgpu=11, gbobjects=on)", "WVM: info: hvdbt: the engine takes over at rip 0x7e8f6ef4, cr3 0x7fa01000",
                       "17:16:49 wvm-tools: connected, Tools: toolbox, Windows screen 640x480", "17:15:51 wvm-tools: sharing /tmp/error reports as \\\\vmware-host\\Shared Folders\\x", ""]),
            (.warning, ["warn:  Something new", "WVM: warning: hvdbt: idle vCPU 3 had lost a timer (timers 0x1), recovered", "VMVGA-DRAW-DROP n=4 cid=1 stage=state",
                        "WVM: terminating on signal 15 from pid 812"]),
            (.problem, ["ERROR: The base image is missing. Connect its drive: /Volumes/A/a.vhd", "err:   D3D11CreateDevice: Failed to create swap chain",
                        "WVM: hvdbt: engine_run returned -4", "WVM: -drive file=disk/disk.qcow2: Could not open 'disk/disk.qcow2': Permission denied",
                        "hvdbt: no progress for 5 s. Last off the engine because: halt", "17:15:51 wvm-tools: cannot start: no socket", "VMVGA-ZERO-COPY swapchain 10x10 failed 0x80004005"]),
        ]
        for (level, lines) in expected { for line in lines { XCTAssertEqual(LogLine(line).level, level, line) } }
    }

    func testShown() {
        let lines = [LogLine("WVM_a.log", .file), LogLine("VMVGA-HANDOFF end"), LogLine("WVM_b.log", .file), LogLine("hello"), LogLine("warn:  Größe"), LogLine("VMVGA-HANDOFF end"), LogLine("err:   x")]
        XCTAssertEqual(LogLine.shown(lines, .useful).map(\.text), ["WVM_b.log", "hello", "warn:  Größe", "err:   x"])
        XCTAssertEqual(LogLine.shown(lines, .problems).map(\.text), ["WVM_b.log", "warn:  Größe", "err:   x"])
        XCTAssertEqual(LogLine.shown(lines, .everything), lines)
        XCTAssertEqual(LogLine.shown(lines, .useful, search: "GRÖSSE").map(\.text), ["WVM_b.log", "warn:  Größe"])
        XCTAssertEqual(LogLine.shown(lines, .useful, search: "handoff"), [])
    }

    func testReaderPutsTheGraphicsFilesTogether() throws {
        let vm = try vm()
        var reader = LogReader(vm, .graphics)
        XCTAssertFalse(reader.update()); XCTAssertEqual(reader.lines, [])
        try Data("warn:  a\n".utf8).write(to: vm.logs.appendingPathComponent("WVM_dxgi.log"))
        try Data("not graphics\n".utf8).write(to: vm.logs.appendingPathComponent("engine.log"))
        XCTAssertTrue(reader.update()); XCTAssertEqual(reader.lines.map(\.text), ["warn:  a"])
        try Data("warn:  b\n".utf8).write(to: vm.logs.appendingPathComponent("WVM_d3d9.log"))
        XCTAssertTrue(reader.update()); XCTAssertEqual(reader.lines.map(\.text), ["WVM_d3d9.log", "warn:  b", "WVM_dxgi.log", "warn:  a"])
        XCTAssertFalse(reader.update())
    }

    func testPrivacy() {
        let privacy = LogPrivacy(home: "/Users/al.b", names: ["al.b", "Al Baker"])
        for (text, clean) in [("sharing /Users/al.b/WVM/Shared as x", "sharing ~/WVM/Shared as x"), ("/Users/al.b", "~"), ("file=/Users/AL.B/a,b", "file=~/a,b"),
                              ("/Users/al.better/x", "/Users/user/x"), ("/Volumes/al.b/a.vhd", "/Volumes/user/a.vhd"), ("Al Baker's Mac", "user's Mac"), ("al.bert calls alxb", "al.bert calls alxb"),
                              ("/Users/Shared/x and /Users/eve/y", "/Users/Shared/x and /Users/user/y")] {
            XCTAssertEqual(privacy.clean(text), clean)
        }
        XCTAssertEqual(LogPrivacy(home: "/Users/a", names: ["a", ""]).clean("a disk in /Users/a/b"), "a disk in ~/b")
    }

    func testReport() throws {
        let vm = try vm(), home = NSHomeDirectory(), user = NSUserName()
        try Data("RAM_MB=8192\nCPU=6\nSHARED_FOLDER=\"\(home)/Private\"\n".utf8).write(to: vm.settingsFile)
        try Data("ERROR: The base image is missing. Connect its drive: \(home)/x.vhd\n".utf8).write(to: vm.logs.appendingPathComponent("start.log"))
        try Data("[hvdbt-ring-evict] victim=0\nno line end by \(user)".utf8).write(to: vm.logs.appendingPathComponent("engine.log"))
        let report = vm.logReport()
        for part in ["RAM_MB=8192 CPU=6", "===== start.log =====\nERROR: The base image is missing. Connect its drive: ~/x.vhd\n", "[hvdbt-ring-evict]", "no line end by user\n", "===== tools.log =====\n(empty)"] {
            XCTAssertTrue(report.contains(part), part)
        }
        XCTAssertFalse(report.contains(home)); XCTAssertFalse(report.contains("Private"))
        XCTAssertNil(report.range(of: "\\b\(NSRegularExpression.escapedPattern(for: user))\\b", options: .regularExpression))
    }
}

private extension URL {
    func checkIsFile() { XCTAssertTrue(FileManager.default.fileExists(atPath: path)) }
}
