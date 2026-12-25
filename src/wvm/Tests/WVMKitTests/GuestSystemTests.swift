import XCTest
@testable import WVMKit

final class GuestSystemTests: XCTestCase {
    /// Names as the projects give them to their files.
    func testGuessesFromTheNameOfAFile() {
        for (file, system, name) in [
            ("debian-13.2.0-amd64-netinst.iso", GuestSystem.linux, "Debian 13.2"), ("debian-live-13.2.0-amd64-gnome.iso", .linux, "Debian 13.2"), ("ubuntu-24.04.3-desktop-amd64.iso", .linux, "Ubuntu 24.04"),
            ("ubuntu-24.04.3-live-server-amd64.iso", .linux, "Ubuntu Server 24.04"), ("Fedora-Server-dvd-x86_64-43-1.6.iso", .linux, "Fedora Server 43"), ("Fedora-Workstation-Live-43-1.6.x86_64.iso", .linux, "Fedora 43"),
            ("Rocky-10.1-x86_64-minimal.iso", .linux, "Rocky Linux 10.1"), ("AlmaLinux-9.6-x86_64-dvd.iso", .linux, "AlmaLinux 9.6"), ("CentOS-Stream-10-latest-x86_64-dvd1.iso", .linux, "CentOS 10"), ("CentOS-7-x86_64-Minimal-2009.iso", .linux, "CentOS 7"),
            ("linuxmint-22.2-cinnamon-64bit.iso", .linux, "Linux Mint 22.2"), ("kali-linux-2025.4-installer-amd64.iso", .linux, "Kali Linux 2025.4"), ("archlinux-2026.12.01-x86_64.iso", .linux, "Arch Linux 2026.12"), ("archlinux-x86_64.iso", .linux, "Arch Linux"),
            ("openSUSE-Leap-16.0-offline-installer-x86_64.install.iso", .linux, "openSUSE 16.0"), ("OracleLinux-R10-U1-x86_64-dvd.iso", .linux, "Oracle Linux"), ("proxmox-ve_9.1-1.iso", .linux, "Proxmox 9.1"), ("alpine-virt-3.23.0-x86_64.iso", .linux, "Alpine Linux 3.23"),
            ("my linux.vdi", .linux, nil), ("Win11_25H2_English_x64.iso", .windows, "Windows 11"), ("windows 10.vhdx", .windows, "Windows 10"), ("Windows_Server_2025.iso", .windows, nil),
        ] as [(String, GuestSystem, String?)] {
            let found = GuestSystem.guess(from: URL(fileURLWithPath: "/ISO, win/debian/" + file)) // the folder says nothing
            XCTAssertEqual(found?.system, system, file); XCTAssertEqual(found?.name, name, file)
        }
        for file in ["26100.1742.240906-0331.ge_release_svc_refresh_CLIENT_x64FRE_en-us.iso", "search.iso", "archive.iso", "winter.iso", "rescue.iso", "data.vhdx"] {
            XCTAssertNil(GuestSystem.guess(from: URL(fileURLWithPath: "/linux/" + file)), file)
        }
    }

    /// A file from before there was a choice is a Windows VM, and nothing in it changes.
    func testAFileWithoutSYSTEMIsForWindows() throws {
        let old = "RAM_MB=8192\nCPU=6\n", settings = Settings(text: old)
        XCTAssertEqual(settings.system, .windows); XCTAssertEqual(Settings(text: "SYSTEM=beos").system, .windows); XCTAssertEqual(Settings(text: "SYSTEM=linux").system, .linux)
        var draft = SettingsDraft(settings)
        XCTAssertEqual(draft.system, .windows); XCTAssertEqual(draft["SYSTEM"], "windows"); XCTAssertEqual(draft["CLOCK"], "local"); XCTAssertEqual(draft["DRIVER_CD"], "on"); XCTAssertNil(draft.problem("SYSTEM"))
        draft.system = .windows
        XCTAssertTrue(draft.changes.isEmpty)
        XCTAssertTrue(draft.problem("CPU") == nil); draft["CPU"] = "0"; XCTAssertTrue(draft.problem("CPU")?.contains("Give Windows") == true)
    }

    func testTheSettingTakesTwoValues() throws {
        let key = try SettingKey.find("system")
        XCTAssertEqual(try key.check("Linux"), "linux"); XCTAssertEqual(try key.check("windows"), "windows")
        for wrong in ["", "macos", "linux "] { XCTAssertThrowsError(try key.check(wrong), wrong) }
        XCTAssertNotNil(SettingsDraft(Settings(text: "SYSTEM=beos")).problem("SYSTEM"))
    }

    /// CLOCK and DRIVER_CD change with the system, but not when the person has set them.
    func testTheClockGoesAlong() {
        func written(_ draft: SettingsDraft) -> [String: String] { Dictionary(uniqueKeysWithValues: draft.changes.map { ($0.0.name, $0.1) }) }
        var draft = SettingsDraft(Settings(text: "CLOCK=local\nDRIVER_CD=on\n"))
        draft.system = .linux
        XCTAssertEqual(written(draft), ["SYSTEM": "linux", "CLOCK": "utc", "DRIVER_CD": "off"])
        draft.system = .windows
        XCTAssertEqual(written(draft), [:])

        draft = SettingsDraft(Settings(text: "CPU=2\n")) // start-vm takes utc when a Linux VM has no CLOCK
        draft.system = .linux
        XCTAssertEqual(draft["CLOCK"], "utc"); XCTAssertEqual(written(draft), ["SYSTEM": "linux", "DRIVER_CD": "off"])
        draft["CLOCK"] = "local"
        XCTAssertEqual(written(draft)["CLOCK"], "local")

        draft = SettingsDraft(Settings(text: "CLOCK=utc\nDRIVER_CD=off\n")) // a Windows VM that somebody set up so
        draft.system = .linux; XCTAssertEqual(written(draft), ["SYSTEM": "linux"])
        draft.system = .windows; XCTAssertEqual(written(draft), [:])

        draft = SettingsDraft(Settings(text: "SYSTEM=linux\n"))
        XCTAssertEqual(draft["CLOCK"], "utc")
        draft["CPU"] = "0"; XCTAssertTrue(draft.problem("CPU")?.contains("Give Linux") == true)
    }

    func testSizesForLinux() {
        XCTAssertEqual([8, 24, 128].map { SettingKey.usualRAM(ofMac: $0 << 30, for: .linux) / 1024 }, [4, 4, 4])
        XCTAssertEqual([4, 8, 12].map { SettingKey.usualCPU(fastCores: $0, for: .linux) }, [4, 4, 4])
        XCTAssertEqual(GuestSystem.linux.usualDisk, 64); XCTAssertEqual(GuestSystem.windows.usualDisk, 128)
    }

    func testPortsForLinux() {
        XCTAssertEqual(PortRule.known(for: .linux).first?.name, "SSH"); XCTAssertEqual(PortRule.known(for: .windows).first?.name, "Remote Desktop")
        XCTAssertFalse(PortRule.known(for: .linux).contains { $0.name.contains("Windows") || $0.name == "Remote Desktop" })
        for system in GuestSystem.allCases { XCTAssertEqual(PortRule.known(for: system).first?.windows, system.remote.port) }
        XCTAssertEqual(PortRule.free(to: GuestSystem.linux.remote.port, besides: []), PortRule(mac: "2222", windows: "22"))
    }
}
