import XCTest
@testable import WVMKit

final class SettingsTests: XCTestCase {
    let sample = "# RAM in MB\nRAM_MB=10240\n\nCPU=6\nPORTS=\"3389:3389\"   # RDP\n#SHARED_FOLDER=\"$HOME/Shared\"\nIMAGE='/Volumes/My Disk/a.vhd'\n"

    func testReads() {
        let s = Settings(text: sample)
        XCTAssertEqual(s["RAM_MB"], "10240"); XCTAssertEqual(s["PORTS"], "3389:3389"); XCTAssertEqual(s["IMAGE"], "/Volumes/My Disk/a.vhd")
        XCTAssertNil(s["SHARED_FOLDER"]); XCTAssertNil(s["SOUND"])
        XCTAssertEqual(Settings(text: "CPU=4\nCPU=8")["CPU"], "8")
    }

    func testChangesOneLineAndKeepsTheRest() throws {
        var s = Settings(text: sample)
        try s.set(.find("cpu"), to: "4")
        XCTAssertEqual(s.text, sample.replacingOccurrences(of: "CPU=6", with: "CPU=4"))
        try s.set(.find("shared"), to: "/tmp/a b")
        XCTAssertTrue(s.text.contains("\nSHARED_FOLDER=\"/tmp/a b\"\n")); XCTAssertFalse(s.text.contains("#SHARED"))
        try s.set(.find("SOUND"), to: "OFF")
        XCTAssertTrue(s.text.hasSuffix("\n# Sound\nSOUND=off\n"))
    }

    func testRefusesWrongValues() throws {
        for (name, value) in [("CPU", "0"), ("CPU", "six"), ("RAM_MB", "1G"), ("RAM_MB", "9999999"), ("SCREEN", "10x10"), ("SCREEN", "1920"), ("SOUND", "yes"),
                              ("PORTS", "3389"), ("PORTS", "1:2 70000:1"), ("PORTS", "80:80"), ("IMAGE", "/a\"; rm x"), ("SHARED_FOLDER", "/a`id`")] {
            XCTAssertThrowsError(try SettingKey.find(name).check(value), "\(name)=\(value)")
        }
        XCTAssertThrowsError(try SettingKey.find("COLOR"))
        XCTAssertEqual(try SettingKey.find("RAM").check("4G"), "4096"); XCTAssertEqual(try SettingKey.find("SCREEN").check("1920X1080"), "1920x1080")
        XCTAssertEqual(try SettingKey.find("PORTS").check(""), "")
    }

    /// The shell that starts the VM must read exactly what was written, also when the value looks like code.
    func testShellReadsTheSameValue() throws {
        var s = Settings(text: ""); let folder = "/tmp/$(touch x)'s $HOME"
        XCTAssertThrowsError(try s.set(.find("SHARED_FOLDER"), to: folder))
        try s.set(.find("SHARED_FOLDER"), to: "/tmp/it's here")
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-fc", s.text + "\nprint -rn -- $SHARED_FOLDER"]; p.standardOutput = out
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self), "/tmp/it's here")
    }
}
