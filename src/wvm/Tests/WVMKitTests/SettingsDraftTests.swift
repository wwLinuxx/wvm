import XCTest
@testable import WVMKit

final class SettingsDraftTests: XCTestCase {
    let sample = "# RAM in MB\nRAM_MB=8192\nCPU=6 # fast ones\nPORTS=\"3389:3389  2222:22\"\n#SHARED_FOLDER=\"$HOME/Shared\"\nDISK2=\"$HOME/a.vhdx\"\nDISK4=\"/b.vhd\"\n"
    func draft(_ text: String? = nil) -> SettingsDraft { SettingsDraft(Settings(text: text ?? sample)) }
    func written(_ draft: SettingsDraft) -> [String: String] { Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.0.name, $0.1) }) }

    /// What start-vm does without a setting is what the window shows.
    func testUsualValuesAreThoseOfStartVM() throws {
        let script = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../app/start-vm"), encoding: .utf8)
        let lines = script.components(separatedBy: "\n"), first = try XCTUnwrap(lines.firstIndex { $0.range(of: "^(SYSTEM=windows )?IMAGE=", options: .regularExpression) != nil })
        var found: [String: String] = [:]
        for word in lines[first..<first + 4].joined(separator: " ").split(separator: " ") {
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if parts.count == 2 { found[parts[0]] = parts[1].filter { !"\";".contains($0) } }
        }
        XCTAssertNotNil(found.removeValue(forKey: "SHARED_FOLDER")); XCTAssertGreaterThan(found.count, 20)
        for (name, value) in found { XCTAssertEqual(SettingsDraft.usual[name], value, name) }
        XCTAssertEqual(Set(SettingsDraft.usual.keys).union(["SHARED_FOLDER"]), Set(SettingKey.all.map(\.name)))
    }

    func testWritesOnlyWhatChanged() {
        var d = draft()
        for key in SettingKey.all where key.name != "SHARED_FOLDER" { d[key.name] = d[key.name] }
        d.memory = d.memory; d.ports = d.ports
        XCTAssertEqual(written(d), [:])
        d["SOUND"] = "off"; d["CPU"] = "4"; d["FULLSCREEN"] = "on"
        XCTAssertEqual(written(d), ["SOUND": "off", "CPU": "4", "FULLSCREEN": "on"])
        d["CPU"] = "6"; d["FULLSCREEN"] = "off"
        XCTAssertEqual(written(d), ["SOUND": "off"])
        d = draft(); d["CPU_MODEL"] = "ultra9"; XCTAssertEqual(written(d), [:]) // the usual one when the line is missing
        d["CPU_MODEL"] = "i9"; XCTAssertEqual(written(d), ["CPU_MODEL": "i9"])
    }

    func testKeepsTheRestOfTheFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wvm-draft-\(UUID().uuidString)"), vm = VM(folder: folder.appendingPathComponent("A"), home: Home(folder: folder))
        try FileManager.default.createDirectory(at: vm.folder, withIntermediateDirectories: true); defer { try? FileManager.default.removeItem(at: folder) }
        try sample.write(to: vm.settingsFile, atomically: true, encoding: .utf8)
        var d = SettingsDraft(try vm.settings())
        d.memory = "10"; d["DISK2"] = ""
        try vm.change(d.changes)
        XCTAssertEqual(try vm.settings().text, sample.replacingOccurrences(of: "8192", with: "10240").replacingOccurrences(of: "$HOME/a.vhdx", with: ""))
    }

    func testMemoryIsInGigabytes() {
        var d = draft()
        XCTAssertEqual(d.memory, "8")
        d.memory = "4"; XCTAssertEqual(d["RAM_MB"], "4096"); XCTAssertNil(d.problem("RAM_MB"))
        for wrong in ["", "abc", "1", "-4", "99999", "99999999999999999999", "4.5"] {
            d.memory = wrong
            XCTAssertEqual(d.memory, wrong); XCTAssertNotNil(d.problem("RAM_MB"), wrong)
        }
        d = draft("RAM_MB=6500"); XCTAssertEqual(d.memory, "6.3")
        d.memory = "6.3"; XCTAssertEqual(written(d), [:])
    }

    func testPorts() {
        var d = draft()
        XCTAssertEqual(d.ports, [PortRule(mac: "3389", windows: "3389"), PortRule(mac: "2222", windows: "22")])
        d.ports.append(PortRule()); XCTAssertEqual(written(d), [:]) // an empty row, and the two spaces in the file stay
        d.ports = [PortRule(mac: " 0080", windows: "+80"), PortRule()]; XCTAssertEqual(written(d), ["PORTS": "80:80"])
        d.ports = []; XCTAssertEqual(written(d), ["PORTS": ""])
        XCTAssertEqual(PortRule.parse("3389 1:2:3"), [PortRule(mac: "3389"), PortRule(mac: "1", windows: "2:3")])
        d.ports = [PortRule(mac: "80")]; XCTAssertNotNil(d.problem("PORTS"))

        let rules = [("3389", "3389"), ("3389", "22"), ("x", "1"), ("1", ""), ("", ""), ("70000", "1"), ("5", "3389")].map { PortRule(mac: $0.0, windows: $0.1) }
        XCTAssertEqual(rules.indices.map { PortRule.problem(rules, at: $0) != nil }, [true, true, true, true, false, true, false])
        XCTAssertEqual(PortRule.free(to: 3389, besides: [3389, 3390]), PortRule(mac: "3391", windows: "3389"))
        XCTAssertEqual(PortRule.free(to: 22, besides: []).mac, "2222"); XCTAssertEqual(PortRule.free(to: 25, besides: []).mac, "1024")
        XCTAssertEqual(rules[1].name, "SSH"); XCTAssertNil(rules[2].name)
        XCTAssertTrue(PortRule.known.allSatisfy { $0.mac >= 1024 })
    }

    func testNetworks() {
        var d = draft()
        for (network, ports, neighbours) in [("nat", true, false), ("bridged", false, true), ("host", false, true), ("isolated", true, false), ("off", false, false)] {
            d["NETWORK"] = network
            XCTAssertEqual(d.usesPorts, ports, network); XCTAssertEqual(d.hasNeighbours, neighbours, network); XCTAssertNil(d.problem("NETWORK"), network)
        }
        let mac = "MAC=\"52:54:00:AB:34:56\"\n"
        XCTAssertEqual(draft(mac + "NETWORK=host").address, ["host", "52:54:00:ab:34:56"]); XCTAssertNil(draft(mac + "NETWORK=nat").address); XCTAssertNil(draft("NETWORK=bridged").address)
        d["BRIDGE"] = "en7"; XCTAssertEqual(written(d), ["NETWORK": "off", "BRIDGE": "en7"])
        d["BRIDGE"] = "en0; rm"; XCTAssertNotNil(d.problem("BRIDGE"))
        d["BRIDGE"] = ""; d["NETWORK"] = "nat"; XCTAssertEqual(written(d), [:])
    }

    func testDisksKeepTheirPlace() {
        var d = draft()
        XCTAssertEqual(d.disks.map(\.path), [NSHomeDirectory() + "/a.vhdx", "/b.vhd"]); XCTAssertEqual(d.freeDisk, "DISK3")
        d["DISK2"] = ""
        XCTAssertEqual(d.disks.map(\.key), ["DISK4"]); XCTAssertEqual(d.freeDisk, "DISK2")
        for key in SettingsDraft.diskKeys { d[key] = "/x/\(key).vhd" }
        XCTAssertNil(d.freeDisk)
        d["DISK5"] = "/a`b"; XCTAssertNotNil(d.problem("DISK5"))
    }

    func testSharedFolders() {
        var d = draft()
        XCTAssertEqual(d.folders(usual: "/vms/Shared").map(\.path), ["/vms/Shared"]); XCTAssertEqual(d.freeFolder, "SHARED_FOLDER2")
        d["SHARED_FOLDER"] = "" // not the same as a key that is not there
        XCTAssertEqual(written(d), ["SHARED_FOLDER": ""]); XCTAssertEqual(d.folders(usual: "/vms/Shared").count, 0); XCTAssertEqual(d.freeFolder, "SHARED_FOLDER")
        d.forget("SHARED_FOLDER"); XCTAssertEqual(written(d), [:])
        d["SHARED_FOLDER2"] = "/other/shared"
        XCTAssertNotNil(d.folderProblem("SHARED_FOLDER", usual: "/vms/Shared")); XCTAssertNotNil(d.folderProblem("SHARED_FOLDER2", usual: "/vms/Shared"))
        d["SHARED_FOLDER2"] = "/other/a=b"; XCTAssertNotNil(d.folderProblem("SHARED_FOLDER2", usual: "/vms/Shared"))
        d["SHARED_FOLDER2"] = "/other/Work"; XCTAssertNil(d.folderProblem("SHARED_FOLDER2", usual: "/vms/Shared"))
        XCTAssertEqual(draft("SHARED_FOLDER=\"\"").folders(usual: "/s").count, 0)
    }

    func testSaysWhatIsWrong() {
        var d = draft("SOUND=yes\nMAC=\"53:54:00:12:34:56\"")
        XCTAssertTrue(d.problem("SOUND")?.contains("on or off") == true); XCTAssertNotNil(d.problem("MAC")); XCTAssertNil(d.problem("CPU"))
        d["SOUND"] = "on"; d["MAC"] = SettingKey.randomMAC()
        XCTAssertNil(d.problem("SOUND")); XCTAssertNil(d.problem("MAC"))
        d["SCREEN"] = "x1080"; XCTAssertNotNil(d.problem("SCREEN")); d["CPU"] = "0"; XCTAssertNotNil(d.problem("CPU"))
    }

    func testNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wvm-name-\(UUID().uuidString)"), vm = VM(folder: folder.appendingPathComponent("Windows"), home: Home(folder: folder))
        for name in ["Windows", "Other"] { try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["", " ", ".a", "a/b", "a:b", "Shared", "Other", String(repeating: "x", count: 201)] { XCTAssertNotNil(vm.problem(withName: name), name) }
        for name in ["Windows", " Windows ", "windows", "Windows 11 – Oʻzbek"] { XCTAssertNil(vm.problem(withName: name), name) }
    }
}
