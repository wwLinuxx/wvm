import Foundation

/// Puts the keys for Secure Boot into the UEFI settings of a VM, as the maker of a PC does in the factory: without them the firmware starts everything.
///
/// The settings are a list of variables after two headers. New ones go to its end, so what Windows and the firmware wrote there stays.
public enum SecureBoot {
    /// The variables, and the files with their certificates. "platform" is WVM's own: nobody has its private key, so no program in the VM can
    /// change the list of keys, and only the menu of the firmware can. The others are Microsoft's, those of 2011 and those that replace them.
    static let variables: [(name: String, group: String, certificates: [String])] = [
        ("db", "d719b2cb-3d3a-4596-a3bc-dad00e67656f", ["windows-2011", "windows-2023", "uefi-2011", "uefi-2023", "option-rom-2023"]),
        ("KEK", global, ["kek-2011", "kek-2023"]),
        ("PK", global, ["platform"]), // last: with it the firmware begins to check
    ]
    static let global = "8be4df61-93ca-11d2-aa0d-00e098032b8c"
    static let store = "aaf32c78-947b-439a-a180-2e144ec37792", x509 = "a5c059a1-94e4-4aa7-87b5-ab155c2bf072", microsoft = "77fa9abd-0359-4d32-bd60-28f4e78f784b"
    /// Lasting, for the firmware and for the system, and later changes need a signature.
    static let attributes: UInt32 = 0x27

    /// Writes the missing ones. A VM that has a platform key is left alone.
    public static func enroll(_ file: URL, certificates folder: URL) throws {
        let file = file.resolvingSymlinksInPath()
        guard let old = try? Data(contentsOf: file) else { throw WVMError("Cannot read \(file.path)") }
        let new = try enrolled(old) { name in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(name).crt")) else { throw WVMError("WVM is not complete: \(name).crt is missing. Copy WVM.app to Applications again.") }
            return data
        }
        guard new != old else { return }
        do { try new.write(to: file, options: .atomic) } catch { throw WVMError("Cannot write \(file.path): \(error.localizedDescription)") }
    }

    static func enrolled(_ settings: Data, certificate: (String) throws -> Data) throws -> Data {
        var data = [UInt8](settings)
        let (found, end, limit) = try list(data)
        guard !found.contains(Variable(name: "PK", group: global)) else { return settings }
        var added: [UInt8] = []
        for (name, group, certificates) in variables where !found.contains(Variable(name: name, group: group)) {
            let lists = try certificates.flatMap { file in
                let der = [UInt8](try certificate(file))
                return guid(x509) + bytes(UInt32(28 + 16 + der.count)) + bytes(UInt32(0)) + bytes(UInt32(16 + der.count)) + guid(file == "platform" ? global : microsoft) + der
            }
            let text = (name + "\0").utf16.flatMap { bytes($0) }
            // 2020-01-01: what Microsoft signs later is newer, and only that may replace a key.
            let time = bytes(UInt16(2020)) + [1, 1] + [UInt8](repeating: 0, count: 12)
            let header = [0xaa, 0x55, 0x3f, 0] + bytes(attributes) + [UInt8](repeating: 0, count: 8) + time + bytes(UInt32(0)) + bytes(UInt32(text.count)) + bytes(UInt32(lists.count)) + guid(group)
            added += header + text + lists
            added += [UInt8](repeating: 0xff, count: -added.count & 3)
        }
        guard end + added.count <= limit else { throw WVMError("There is no room for the keys in the UEFI settings.") }
        data.replaceSubrange(end..<end + added.count, with: added)
        return Data(data)
    }

    struct Variable: Hashable { let name: String, group: String }

    /// The variables in use, where the free space begins and where it ends.
    static func list(_ data: [UInt8]) throws -> (found: Set<Variable>, end: Int, limit: Int) {
        let unknown = WVMError("The UEFI settings of the VM are damaged or from another program.")
        func number(_ at: Int, _ size: Int) -> Int { (0..<size).reduce(0) { $0 | Int(data[at + $1]) << (8 * $1) } }
        guard data.count > 0x48 + 28, data[0x28..<0x2c].elementsEqual(Array("_FVH".utf8)) else { throw unknown }
        let start = number(0x30, 2)
        guard start + 28 < data.count, Array(data[start..<start + 16]) == guid(store) else { throw unknown }
        let limit = start + number(start + 16, 4)
        guard limit <= data.count, limit > start + 28 else { throw unknown }
        var at = start + 28, found: Set<Variable> = []
        while at + 60 <= limit, data[at] == 0xaa, data[at + 1] == 0x55 {
            let name = number(at + 36, 4), size = number(at + 40, 4), next = (at + 60 + name + size + 3) & ~3
            guard name <= limit, size <= limit, next <= limit else { throw unknown }
            if data[at + 2] == 0x3f || data[at + 2] == 0x3e { // written completely; 0x3e: the firmware was about to replace it
                let text = stride(from: at + 60, to: at + 60 + name - 2, by: 2).map { UInt16(number($0, 2)) }
                found.insert(Variable(name: String(decoding: text, as: UTF16.self), group: guid(at: at + 44, in: data)))
            }
            at = next
        }
        // The rest must be empty: flash can be written once.
        guard data[at..<limit].allSatisfy({ $0 == 0xff }) else { throw unknown }
        return (found, at, limit)
    }

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
    /// Its first three groups are numbers, with the low byte first.
    static func guid(_ text: String) -> [UInt8] {
        let parts = text.split(separator: "-").map { part in stride(from: 0, to: part.count, by: 2).map { UInt8(part.dropFirst($0).prefix(2), radix: 16)! } }
        return parts[0].reversed() + parts[1].reversed() + parts[2].reversed() + parts[3] + parts[4]
    }
    private static func guid(at place: Int, in data: [UInt8]) -> String {
        let hex = [3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15].map { String(format: "%02x", data[place + $0]) }
        return [hex[0..<4], hex[4..<6], hex[6..<8], hex[8..<10], hex[10..<16]].map { $0.joined() }.joined(separator: "-")
    }
}
