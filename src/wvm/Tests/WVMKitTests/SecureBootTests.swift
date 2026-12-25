import XCTest
@testable import WVMKit

final class SecureBootTests: XCTestCase {
    let certificate: (String) throws -> Data = { Data("certificate \($0)".utf8) }

    func testPutsTheKeysIntoEmptySettings() throws {
        let empty = EmptyFirmwareStore.make(), full = try SecureBoot.enrolled(empty, certificate: certificate)
        XCTAssertEqual(full.count, empty.count)
        let (found, end, limit) = try SecureBoot.list([UInt8](full))
        XCTAssertEqual(Set(found.map(\.name)), ["db", "KEK", "PK"])
        XCTAssertTrue(end % 4 == 0 && end < limit)
        XCTAssertEqual(full[limit...], empty[limit...]) // the part for unfinished changes
        for name in ["windows-2011", "windows-2023", "uefi-2011", "uefi-2023", "option-rom-2023", "kek-2011", "kek-2023", "platform"] {
            XCTAssertNotNil(full.range(of: Data("certificate \(name)".utf8)), name)
        }
        XCTAssertEqual(try SecureBoot.enrolled(full) { _ in XCTFail("a VM with keys is left alone"); return Data() }, full)
    }

    /// The numbers of a list as the firmware reads them: one certificate with its owner in a list of its own.
    func testWritesTheListsOfTheStandard() throws {
        let full = [UInt8](try SecureBoot.enrolled(EmptyFirmwareStore.make(), certificate: certificate)), text = Array("certificate platform".utf8)
        let at = try XCTUnwrap(Data(full).range(of: Data(text))).lowerBound - 44
        XCTAssertEqual(Array(full[at..<at + 16]), [0xa1, 0x59, 0xc0, 0xa5, 0xe4, 0x94, 0xa7, 0x4a, 0x87, 0xb5, 0xab, 0x15, 0x5c, 0x2b, 0xf0, 0x72])
        XCTAssertEqual(Array(full[at + 16..<at + 28]), [UInt8(44 + text.count), 0, 0, 0, 0, 0, 0, 0, UInt8(16 + text.count), 0, 0, 0])
    }

    func testKeepsWhatIsThere() throws {
        var settings = [UInt8](EmptyFirmwareStore.make())
        let start = 0x48 + 28, name = Array("Boot0000\0".utf16).flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }
        let boot = [0xaa, 0x55, 0x3f, 0, 7, 0, 0, 0] + [UInt8](repeating: 0, count: 28) + [UInt8(name.count), 0, 0, 0, 5, 0, 0, 0] + SecureBoot.guid(SecureBoot.global) + name + Array("Linux".utf8)
        settings.replaceSubrange(start..<start + boot.count, with: boot)
        let full = [UInt8](try SecureBoot.enrolled(Data(settings), certificate: certificate))
        XCTAssertEqual(Array(full[..<(start + boot.count)]), Array(settings[..<(start + boot.count)]))
        XCTAssertEqual(try SecureBoot.list(full).found.map(\.name).sorted(), ["Boot0000", "KEK", "PK", "db"])

        // One that was deleted does not count, and its place stays as it is.
        settings[start + 2] = 0x3c
        XCTAssertEqual(try SecureBoot.list([UInt8](SecureBoot.enrolled(Data(settings), certificate: certificate))).found.map(\.name).sorted(), ["KEK", "PK", "db"])
    }

    func testRefusesWhatItDoesNotKnow() throws {
        XCTAssertThrowsError(try SecureBoot.enrolled(Data("uefi".utf8), certificate: certificate))
        XCTAssertThrowsError(try SecureBoot.enrolled(Data(count: 0x84000), certificate: certificate))
        var settings = [UInt8](EmptyFirmwareStore.make())
        settings[0x200] = 0 // something in the free space
        XCTAssertThrowsError(try SecureBoot.enrolled(Data(settings), certificate: certificate))
        XCTAssertThrowsError(try SecureBoot.enrolled(EmptyFirmwareStore.make()) { _ in Data(count: 60000) }) { XCTAssertTrue($0.localizedDescription.contains("no room")) }
    }

    func testAMissingCertificateChangesNothing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("wvm-test-\(UUID().uuidString)"), file = folder.appendingPathComponent("uefi-vars.fd")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try EmptyFirmwareStore.make().write(to: file)
        XCTAssertThrowsError(try SecureBoot.enroll(file, certificates: folder)) { XCTAssertTrue($0.localizedDescription.contains("is missing")) }
        XCTAssertEqual(try Data(contentsOf: file), EmptyFirmwareStore.make())
    }
}
