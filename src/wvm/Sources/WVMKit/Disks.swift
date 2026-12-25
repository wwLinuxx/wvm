import Darwin
import Foundation

/// The file formats for disks. The raw value is the ending of the file.
public enum DiskFormat: String, CaseIterable, Codable, Sendable {
    case qcow2, vhdx, vhd, vmdk, vdi, img
    public init?(file: URL) {
        let ending = file.pathExtension.lowercased()
        if let format = DiskFormat(rawValue: ending == "raw" ? "img" : ending) { self = format } else { return nil }
    }
    /// The name that qemu-img and QEMU have for it.
    var tool: String { switch self { case .vhd: "vpc"; case .img: "raw"; default: rawValue } }
    public var title: String {
        switch self { case .qcow2: "QCOW2 (WVM, QEMU)"; case .vhdx: "VHDX (Hyper-V, Windows)"; case .vhd: "VHD (Virtual PC, Windows)"; case .vmdk: "VMDK (VMware)"; case .vdi: "VDI (VirtualBox)"; case .img: "Raw image" }
    }
    /// The largest disk in GB. A VHD ends there by its definition; a VMDK in one file has no numbers for places behind 2 TB.
    public var largest: Int { self == .vhd || self == .vmdk ? 2040 : 65536 }

    func check(gigabytes: Int) throws {
        guard gigabytes > 0, gigabytes <= largest else {
            throw WVMError("A \(rawValue.uppercased()) disk can have 1 to \(largest) GB, not \(gigabytes)." + (largest < 65536 && gigabytes > largest ? " Choose VHDX or QCOW2 for a larger one." : ""))
        }
    }
}

/// A disk file: what it holds, and what can be done with it.
public struct DiskImage: Sendable, Equatable, Identifiable {
    public let file: URL, format: DiskFormat
    /// `size` is what the VM sees, `used` what the file takes on the Mac.
    public let size: Int64, used: Int64
    /// The file that this disk is based on.
    public let base: String?
    public let isDamaged: Bool
    /// The file has its full size from the start. Only VHD, VHDX and VDI say so.
    public var isFixed = false
    /// WVM could not read it. That says nothing about the disk itself: the file may be locked, or of a kind that WVM does not know.
    public var isUnreadable: Bool { size == 0 }
    public var id: String { file.path }
}

/// Every one of these runs qemu-img and takes a while for a large disk, so call them away from the main thread. None of them
/// writes to a disk that a running VM uses, or to a base image that a VM depends on. When the Task that calls them is
/// cancelled, they stop, remove what is not finished and throw CancellationError.
extension DiskImage {
    /// `progress` gets values from 0 to 1.
    public typealias Progress = @Sendable (Double) -> Void

    public static func read(_ file: URL, with home: Home) throws -> DiskImage { try look(at: file, with: home).image }

    /// A new, empty disk. `fixed` takes all of its space on the Mac at once.
    public static func create(_ file: URL, format: DiskFormat, gigabytes: Int, fixed: Bool = false, with home: Home, progress: Progress = { _ in }) throws {
        try format.check(gigabytes: gigabytes)
        try home.requireNew(file, format: format)
        if fixed { try requireSpace(Int64(gigabytes) << 30, for: file) }
        let fd = try claim(file)
        defer { close(fd) }
        do {
            try makeBlank(file, fd, format: format, size: "\(gigabytes)G", fixed: fixed, with: home)
            try Task.checkCancellation()
        } catch { unlink(file.path); throw error }
        progress(1)
    }

    /// Makes the disk larger. The VM sees free space behind the last partition.
    public func grow(to gigabytes: Int, with home: Home, progress: Progress = { _ in }) throws {
        let file = file.real, action = "make \(file.lastPathComponent) larger"
        try home.requireFree(file, to: action)
        let (now, details) = try Self.look(at: file, with: home)
        try now.format.check(gigabytes: gigabytes)
        let size = Int64(gigabytes) << 30
        guard size > now.size else { throw WVMError("A disk can only be made larger. \(file.lastPathComponent) already has \(Text.bytes(now.size)).") }
        try now.requireOneFile(details)
        try Self.requireBases(of: file)
        // These two only get a new end. macOS clones the file, so the data is neither read nor written.
        if now.format == .qcow2 || now.format == .img, let draft = try Draft.clone(of: file) {
            defer { draft.discard() }
            let done = try Self.tool(home, ["resize", "-q", "-f", now.format.tool, draft.file.path, String(size)])
            guard done.status == 0 else { throw WVMError("Cannot \(action): \(Self.reason(done.output))") }
            try Self.verify(draft.file, now.format, size: size, with: home)
            try draft.finish { try home.requireFree(file, to: action) }
            progress(1)
            return
        }
        try now.rewrite(details, size: size, to: action, with: home, progress: progress)
    }

    /// A copy in any format, complete in itself: what comes from a base image is in it as well.
    public func convert(to target: URL, format: DiskFormat, fixed: Bool = false, with home: Home, progress: Progress = { _ in }) throws {
        let source = file.real, target = target.standardizedFileURL
        try home.requireNew(target, format: format)
        try home.requireStill(source, to: "copy \(source.lastPathComponent)")
        let now = try Self.read(source, with: home)
        guard now.size <= Int64(format.largest) << 30 else { throw WVMError("\(source.lastPathComponent) has \(Text.bytes(now.size)), and a \(format.rawValue.uppercased()) disk ends at \(format.largest) GB. Choose VHDX or QCOW2.") }
        try Self.requireBases(of: source)
        let data = Self.bases(of: source).reduce(now.used) { $0 + $1.used }
        try Self.requireSpace(fixed || format == .img && !target.isOnSparseVolume ? now.size : min(data, now.size), for: target)
        let draft = try Draft(for: target)
        defer { draft.discard() }
        try Self.makeBlank(draft.file, draft.fd, format: format, size: String((now.size + 511) / 512 * 512), fixed: fixed, short: !target.isOnSparseVolume && now.size <= 2 << 40, with: home)
        let done = try Self.tool(home, ["convert", "-p", "-n", "--target-is-zero", "-f", now.format.tool, "-O", format.tool, source.path, draft.file.path], progress: progress)
        guard done.status == 0 else { throw WVMError("Cannot copy \(source.lastPathComponent): \(Self.reason(done.output))") }
        try Self.verify(draft.file, format, size: (now.size + 511) / 512 * 512, with: home)
        try draft.finish()
        progress(1)
    }

    /// Gives space back that the file takes and the VM does not use any more.
    public func compact(with home: Home, progress: Progress = { _ in }) throws {
        let file = file.real, action = "compact \(file.lastPathComponent)"
        try home.requireFree(file, to: action)
        let (now, details) = try Self.look(at: file, with: home)
        guard !now.isFixed else { throw WVMError("\(file.lastPathComponent) has a fixed size, so its file always takes all of its space. Convert it to a disk that grows instead.") }
        try now.requireOneFile(details)
        try Self.requireBases(of: file)
        try now.rewrite(details, size: now.size, to: action, onlyIfSmaller: true, with: home, progress: progress)
    }

    /// Looks for damage. Nil: there is none.
    public func damage(with home: Home) throws -> String? { try Self.damage(of: file, with: home) }
    /// Also for a file that is too damaged to be read.
    public static func damage(of file: URL, with home: Home) throws -> String? {
        let file = file.real, name = file.lastPathComponent
        guard DiskFormat(file: file) != nil else { throw WVMError("\(name) is not a disk that WVM knows.") }
        try requireReadable(file)
        try home.requireStill(file, to: "check \(name)")
        try requireBases(of: file)
        let now: DiskImage
        do { now = try read(file, with: home) } catch let error as WVMError { return error.message }
        if now.isDamaged { return "\(name) is marked as damaged. Copy your files out of the VM." }
        if now.format == .vhd, !hasWholeFooter(file) { return "The end of \(name) is missing or damaged. It may be a copy that was not finished." }
        let done = try tool(home, ["check", "-f", now.format.tool, "--output=json", file.path])
        if [0, 3, 63].contains(done.status) { return nil } // 3: only space that nothing uses. 63: the format has nothing to check.
        let found = json(done.output), errors = (found?["corruptions"] as? NSNumber)?.intValue ?? 0
        return errors > 0 ? "\(name) has \(errors) error\(errors == 1 ? "" : "s"). Copy your files out of the VM." : "\(name) cannot be checked: \(reason(done.output))"
    }
}

// MARK: How it is done

extension DiskImage {
    private static func requireReadable(_ file: URL) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { throw WVMError("There is no file \(Text.path(file.path))") }
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw WVMError("Cannot read \(Text.path(file.path))") }
    }

    private static func look(at file: URL, with home: Home) throws -> (image: DiskImage, details: [String: Any]) {
        let name = file.lastPathComponent
        guard let format = DiskFormat(file: file) else { throw WVMError("\(name) is not a disk that WVM knows. It takes \(DiskFormat.allCases.map { "." + $0.rawValue }.joined(separator: ", ")).") }
        try requireReadable(file)
        if format == .vhd, bytes(of: file, at: 60, count: 4) == Data([0, 0, 0, 4]) { throw WVMError("\(name) holds only the changes to another VHD. Merge the two in Hyper-V first.") }
        // -U: a running VM may have it open. A raw image has no mark of its own, so there the tool looks for the marks of the others.
        func info(_ format: DiskFormat?) throws -> (json: [String: Any]?, output: String) {
            let done = try tool(home, ["info", "-U", "--output=json"] + (format.map { ["-f", $0.tool] } ?? []) + [file.path])
            return (done.status == 0 ? json(done.output) : nil, done.output)
        }
        let asked = try info(format == .img ? nil : format)
        let found = (format == .img ? asked.json : asked.json == nil ? try info(nil).json : nil)?["format"] as? String ?? "raw"
        if found != "raw", found != format.tool {
            guard let real = DiskFormat.allCases.first(where: { $0.tool == found }) else { throw WVMError("\(name) is not a raw image. It holds the format \(found).") }
            throw WVMError("\(name) is a \(real.rawValue.uppercased()) disk with the wrong ending. Rename it to \(file.deletingPathExtension().lastPathComponent).\(real.rawValue)")
        }
        guard let details = asked.json, let size = (details["virtual-size"] as? NSNumber)?.int64Value else { throw WVMError("\(name) cannot be read: \(reason(asked.output))") }
        let base = details["full-backing-filename"] as? String ?? details["backing-filename"] as? String
        let image = DiskImage(file: file, format: format, size: size, used: (details["actual-size"] as? NSNumber)?.int64Value ?? file.used, base: base,
                              isDamaged: specific(details)["corrupt"] as? Bool ?? false, isFixed: hasFixedSize(file, format))
        return (image, details)
    }
    private static func specific(_ details: [String: Any]) -> [String: Any] { (details["format-specific"] as? [String: Any])?["data"] as? [String: Any] ?? [:] }

    /// A new file can only take the place of a disk that is complete in one file.
    private func requireOneFile(_ details: [String: Any]) throws {
        let kind = Self.specific(details)["create-type"] as? String ?? "monolithicSparse"
        guard ["monolithicSparse", "streamOptimized"].contains(kind), Self.specific(details)["data-file"] == nil, format != .vmdk || base == nil else {
            throw WVMError("\(file.lastPathComponent) consists of several files. Convert it to a new disk first.")
        }
    }

    /// The same disk in a new file, which is compared with the old one before it takes its place. A base image stays the base.
    private func rewrite(_ details: [String: Any], size: Int64, to action: String, onlyIfSmaller: Bool = false, with home: Home, progress: Progress) throws {
        guard (details["snapshots"] as? [Any] ?? []).isEmpty else { throw WVMError("Another program made snapshots in \(file.lastPathComponent), and they would be lost. Convert it to a new disk instead.") }
        try Self.requireSpace(isFixed || format == .img && !file.isOnSparseVolume ? size : min(used, size), for: file)
        let draft = try Draft(for: file, replacing: true)
        defer { draft.discard() }
        // The name as it is in the disk: it may be relative, and the new file is in the same folder.
        let base = (details["backing-filename"] as? String).map { (name: $0, format: details["backing-filename-format"] as? String ?? DiskFormat(file: URL(fileURLWithPath: $0))?.tool ?? "raw") }
        try Self.makeBlank(draft.file, draft.fd, format: format, size: String(size), fixed: isFixed, base: base, with: home)
        let arguments = ["convert", "-p", "-n"] + (base.map { ["-B", $0.name, "-F", $0.format] } ?? ["--target-is-zero"]) + ["-f", format.tool, "-O", format.tool, file.path, draft.file.path]
        let copied = try Self.tool(home, arguments) { progress($0 * 0.6) }
        guard copied.status == 0 else { throw WVMError("Cannot \(action): \(Self.reason(copied.output))") }
        fsync(draft.fd) // macOS counts the space only when the data is on the drive
        if onlyIfSmaller, draft.file.used > used - (1 << 20) { progress(1); return }
        try Self.verify(draft.file, format, size: size, with: home)
        let compared = try Self.tool(home, ["compare", "-p", "-f", format.tool, "-F", format.tool, file.path, draft.file.path]) { progress(0.6 + $0 * 0.4) }
        guard compared.status == 0 else { throw WVMError("Cannot \(action): the new file is not the same as the old one. The old one is still in place.") }
        try draft.finish { try home.requireFree(file, to: action) }
        progress(1)
    }

    private static func verify(_ file: URL, _ format: DiskFormat, size: Int64, with home: Home) throws {
        let info = try tool(home, ["info", "-f", format.tool, "--output=json", file.path])
        let found = (json(info.output)?["virtual-size"] as? NSNumber)?.int64Value
        guard info.status == 0, found == size else { throw WVMError("The new disk is not complete, so it was removed: \(found.map { "it has \($0) bytes, not \(size)" } ?? reason(info.output))") }
        let check = try tool(home, ["check", "-f", format.tool, file.path])
        guard [0, 3, 63].contains(check.status) else { throw WVMError("The new disk has errors, so it was removed: \(reason(check.output))") }
    }

    /// `fd` is the same file, which the caller has created.
    private static func makeBlank(_ file: URL, _ fd: Int32, format: DiskFormat, size: String, fixed: Bool, short: Bool = false, base: (name: String, format: String)? = nil, with home: Home) throws {
        var options: [String] = []
        switch format {
        case .vhd: options = ["force_size=on"] + (fixed ? ["subformat=fixed"] : []) // otherwise the size is rounded to whole cylinders
        // Usually blocks of 32 MB, as in Hyper-V. Most of them have empty places, which take no space on the Mac, but do on a drive without
        // sparse files: blocks of 1 MB make that file much shorter.
        case .vhdx: options = fixed ? ["subformat=fixed"] : short ? ["block_size=1M"] : []
        case .vdi: options = fixed ? ["static=on"] : []
        case .qcow2: options = fixed ? ["preallocation=metadata"] : []
        case .vmdk, .img: break
        }
        let made = try tool(home, ["create", "-q", "-f", format.tool] + (options.isEmpty ? [] : ["-o", options.joined(separator: ",")]) + (base.map { ["-b", $0.name, "-F", $0.format] } ?? []) + [file.path, size])
        guard made.status == 0 else { throw WVMError("Cannot create the disk: \(reason(made.output))") }
        guard fixed else { return }
        if format == .vmdk { try layOut(vmdk: fd) }
        try allocate(fd)
    }

    /// Takes the space for all holes in a new disk. macOS does that only behind the end of a file, so the little that is in it, headers
    /// and tables, is put aside for a moment.
    private static func allocate(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw failure("Cannot create the disk") }
        guard Int64(info.st_blocks) * 512 < info.st_size else { return } // a drive without sparse files gave the space already
        var parts: [(at: Int64, data: Data)] = [], at: Int64 = 0
        while at < info.st_size {
            let start = lseek(fd, at, SEEK_DATA)
            if start < 0, errno == ENXIO { break } // only a hole is left
            let end = start < 0 ? -1 : lseek(fd, start, SEEK_HOLE)
            guard end > start else { throw failure("Cannot create the disk") }
            parts.append((start, try get(fd, at: start, count: Int(end - start))))
            at = end
        }
        var space = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: F_PEOFPOSMODE, fst_offset: 0, fst_length: info.st_size, fst_bytesalloc: 0)
        guard ftruncate(fd, 0) == 0, fcntl(fd, F_PREALLOCATE, &space) == 0, ftruncate(fd, info.st_size) == 0 else { throw failure("Cannot take the space for the disk") }
        for part in parts { try put(part.data, fd, at: part.at) }
    }

    /// Gives every part of a new VMDK its place, in order. The other way to a fixed VMDK is a second file with the data, which a backup or a move of the disk would miss.
    private static func layOut(vmdk fd: Int32) throws {
        let header = try get(fd, at: 0, count: 512)
        let capacity = header.number(at: 12, 8), grain = header.number(at: 20, 8), perTable = header.number(at: 44, 4), start = header.number(at: 64, 8)
        guard header.prefix(4) == Data("KDMV".utf8), grain > 0, perTable > 0 else { throw WVMError("Cannot create the disk: the new VMDK has an unknown header.") }
        let grains = (capacity + grain - 1) / grain, tables = (grains + perTable - 1) / perTable
        for directory in [48, 56].map({ header.number(at: $0, 8) }) {
            let places = try get(fd, at: Int64(directory) * 512, count: tables * 4)
            for table in 0..<tables {
                let first = table * perTable, entries = (first..<min(first + perTable, grains)).map { UInt32(start + $0 * grain).littleEndian }
                try put(entries.withUnsafeBytes { Data($0) }, fd, at: Int64(places.number(at: table * 4, 4)) * 512)
            }
        }
        guard ftruncate(fd, Int64(start + grains * grain) * 512) == 0 else { throw failure("Cannot create the disk") }
    }

    /// Runs qemu-img, which writes "(12.34/100%)" again and again.
    private static func tool(_ home: Home, _ arguments: [String], progress: Progress = { _ in }) throws -> (status: Int32, output: String) {
        try Task.checkCancellation()
        let process = Process(), pipe = Pipe()
        process.executableURL = home.imageTool
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { throw WVMError("WVM is not complete: \(home.imageTool.path) does not run. Copy WVM.app to Applications again.") }
        let fd = pipe.fileHandleForReading.fileDescriptor
        var output = Data(), buffer = [UInt8](repeating: 0, count: 65536), last = -1.0
        while true {
            if Task.isCancelled { // its file is thrown away, so there is nothing that it should finish
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw CancellationError()
            }
            var wait = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&wait, 1, 100) > 0 else { continue }
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            output += buffer[..<count]
            let text = String(decoding: buffer[..<count], as: UTF8.self)
            if let end = text.range(of: "/100%", options: .backwards), let start = text[..<end.lowerBound].lastIndex(of: "("),
               let percent = Double(text[text.index(after: start)..<end.lowerBound].trimmingCharacters(in: .whitespaces)), percent > last { last = percent; progress(min(1, percent / 100)) }
        }
        process.waitUntilExit()
        let text = String(decoding: output, as: UTF8.self).replacingOccurrences(of: #"\s*\(\s*[0-9.]+/100%\)\r?"#, with: "", options: .regularExpression)
        return (process.terminationStatus, text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    /// The answer without warnings around it.
    private static func json(_ output: String) -> [String: Any]? {
        guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"), start < end else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(output[start...end].utf8)) as? [String: Any]
    }
    /// What qemu-img said, for a person.
    static func reason(_ output: String) -> String {
        if output.contains("needs to be replayed") { return "it was not closed properly. Start a VM from it and shut it down, or open it once in Windows." }
        if output.contains("\" lock") { return "another program is using it." }
        if output.contains("has been truncated") { return "the end of the file is missing. It may be a copy that was not finished." }
        if output.contains("No space left on device") { return "the drive is full." }
        let line = output.split(separator: "\n").first.map(String.init) ?? "qemu-img gave no reason."
        return line.replacingOccurrences(of: "^qemu-img: |Could not open '.*?': ", with: "", options: .regularExpression)
    }

    private static func requireSpace(_ bytes: Int64, for file: URL) throws {
        let folder = URL(fileURLWithPath: file.deletingLastPathComponent().path) // a new URL, which has no old answer in it
        guard let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeLocalizedNameKey]) else { return }
        let free = max(Int64(values.volumeAvailableCapacity ?? 0), values.volumeAvailableCapacityForImportantUsage ?? 0), needed = bytes + (16 << 20) // a little for the tables of the new file
        guard free < needed else { return }
        throw WVMError("There is not enough space on \(values.volumeLocalizedName ?? "the drive"). The disk needs \(Text.bytes(needed)) and \(Text.bytes(free)) is free, so \(Text.bytes(needed - free + (1 << 20))) is missing.")
    }

    /// The files under a disk: its base image, the base of that, and so on.
    static func bases(of file: URL) -> [URL] {
        var found: [URL] = [], next = file
        while found.count < 32, let name = baseName(of: next) {
            next = name.hasPrefix("/") ? URL(fileURLWithPath: name) : next.deletingLastPathComponent().appendingPathComponent(name)
            found.append(next)
        }
        return found
    }
    /// Read without qemu-img, because this is asked for every disk of every VM. QCOW2 has the offset of the name at byte 8 and its length at 16.
    static func baseName(of file: URL) -> String? {
        if let header = bytes(of: file, at: 0, count: 20), header.prefix(4) == Data([0x51, 0x46, 0x49, 0xfb]) {
            let offset = header[8..<16].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }, length = header[16..<20].reduce(0) { $0 << 8 | Int($1) }
            guard offset > 0, offset < 1 << 40, (1...1023).contains(length), let name = bytes(of: file, at: Int64(offset), count: length) else { return nil }
            return String(data: name, encoding: .utf8)
        }
        guard file.pathExtension.lowercased() == "vmdk", let start = bytes(of: file, at: 0, count: 1 << 16, orLess: true), let hint = start.range(of: Data("parentFileNameHint=\"".utf8)),
              let end = start[hint.upperBound...].firstIndex(of: UInt8(ascii: "\"")) else { return nil }
        return String(data: start[hint.upperBound..<end], encoding: .utf8)
    }
    private static func requireBases(of file: URL) throws {
        if let gone = bases(of: file).first(where: { !FileManager.default.fileExists(atPath: $0.path) }) { throw WVMError("The base image of \(file.lastPathComponent) is missing. Connect its drive: \(gone.path)") }
    }

    /// What VHD, VDI and VHDX say in their headers.
    private static func hasFixedSize(_ file: URL, _ format: DiskFormat) -> Bool {
        switch format {
        case .vhd: return bytes(of: file, at: file.size - 512 + 60, count: 4) == Data([0, 0, 0, 2])
        case .vdi: return bytes(of: file, at: 76, count: 4)?.number(at: 0, 4) == 2
        case .vhdx: // the table of regions has the place of the metadata, and that the place of the file parameters: block size, then flags
            let metadata = Data([0x06, 0xa2, 0x7c, 0x8b, 0x90, 0x47, 0x9a, 0x4b, 0xb8, 0xfe, 0x57, 0x5f, 0x05, 0x0f, 0x88, 0x6e])
            let parameters = Data([0x37, 0x67, 0xa1, 0xca, 0x36, 0xfa, 0x43, 0x4d, 0xb3, 0xb6, 0x33, 0xf0, 0xaa, 0x44, 0xe7, 0x6b])
            guard let regions = bytes(of: file, at: 192 << 10, count: 64 << 10), let region = regions.range(of: metadata), region.upperBound + 8 <= regions.count else { return false }
            let start = Int64(regions.number(at: region.upperBound, 6))
            guard let table = bytes(of: file, at: start, count: 64 << 10), let entry = table.range(of: parameters), entry.upperBound + 4 <= table.count,
                  let flags = bytes(of: file, at: start + Int64(table.number(at: entry.upperBound, 4)) + 4, count: 4) else { return false }
            return flags.number(at: 0, 4) & 1 == 1
        default: return false
        }
    }
    /// The last 512 bytes of a VHD have a mark and a checksum. A copy that stopped halfway does not have them.
    private static func hasWholeFooter(_ file: URL) -> Bool {
        guard let footer = bytes(of: file, at: file.size - 512, count: 512), footer.prefix(8) == Data("conectix".utf8) else { return false }
        let sum = footer.enumerated().reduce(UInt32(0)) { (64..<68).contains($1.offset) ? $0 : $0 &+ UInt32($1.element) }
        return ~sum == footer[64..<68].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    // MARK: Bytes

    private static func bytes(of file: URL, at offset: Int64, count: Int, orLess: Bool = false) -> Data? {
        guard offset >= 0, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: UInt64(offset))) != nil, let data = try? handle.read(upToCount: count), orLess || data.count == count else { return nil }
        return data
    }
    private static func get(_ fd: Int32, at offset: Int64, count: Int) throws -> Data {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, min(count - done, 1 << 30), offset + Int64(done)) }
            guard got > 0 else { throw failure("Cannot read the new disk") }
            done += got
        }
        return data
    }
    private static func put(_ data: Data, _ fd: Int32, at offset: Int64) throws {
        var done = 0
        while done < data.count {
            let written = data.withUnsafeBytes { pwrite(fd, $0.baseAddress! + done, min(data.count - done, 1 << 30), offset + Int64(done)) }
            guard written > 0 else { throw failure("Cannot write the new disk") }
            done += written
        }
    }
    private static func failure(_ text: String) -> WVMError { WVMError("\(text): \(errno == ENOSPC ? "the drive is full." : String(cString: strerror(errno)))") }

    /// Creates the file. It fails when there is one, also when two programs try at the same moment.
    private static func claim(_ file: URL) throws -> Int32 {
        let fd = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o644)
        guard fd >= 0 else { throw errno == EEXIST ? WVMError("\(file.lastPathComponent) already exists. Choose another name.") : failure("Cannot write \(Text.path(file.path))") }
        return fd
    }

    /// A new file next to its target. It gets the name of the target when it is complete and on the drive. Until then the target stays
    /// as it is, also when the power goes. The open file tells other programs that somebody is working here.
    private final class Draft {
        let file: URL, target: URL, fd: Int32
        private let old: stat?
        private var isDone = false

        convenience init(for target: URL, replacing: Bool = false) throws {
            let old = replacing ? try Self.state(of: target) : nil, file = try Self.place(for: target)
            self.init(file: file, target: target, fd: try DiskImage.claim(file), old: old)
        }
        private init(file: URL, target: URL, fd: Int32, old: stat?) { (self.file, self.target, self.fd, self.old) = (file, target, fd, old) }

        /// Starts as a clone of the target. Nil when the drive cannot clone files.
        static func clone(of target: URL) throws -> Draft? {
            let old = try state(of: target), file = try place(for: target)
            guard clonefile(target.path, file.path, 0) == 0 else {
                if errno == ENOTSUP { return nil }
                throw DiskImage.failure("Cannot write \(Text.path(file.path))")
            }
            let fd = open(file.path, O_RDWR | O_CLOEXEC)
            guard fd >= 0 else { throw DiskImage.failure("Cannot write \(Text.path(file.path))") }
            return Draft(file: file, target: target, fd: fd, old: old)
        }

        /// What a crash or a power cut left there is removed, unless a program is still busy with it.
        private static func place(for target: URL) throws -> URL {
            let file = target.appendingPathExtension("partial")
            if FileManager.default.fileExists(atPath: file.path) {
                guard Processes.using(file.path).isEmpty else { throw WVMError("WVM is already working on \(target.lastPathComponent). Wait until that is done.") }
                unlink(file.path)
            }
            return file
        }
        private static func state(of file: URL) throws -> stat {
            var state = stat()
            guard stat(file.path, &state) == 0 else { throw DiskImage.failure("Cannot read \(Text.path(file.path))") }
            return state
        }
        private var isMine: Bool {
            var open = stat(), named = stat()
            return fstat(fd, &open) == 0 && lstat(file.path, &named) == 0 && open.st_ino == named.st_ino && open.st_dev == named.st_dev
        }

        /// `check` runs right before the old file is replaced: a VM may have been started or created in the meantime.
        func finish(check: () throws -> Void = {}) throws {
            guard isMine else { throw WVMError("Another program replaced \(file.lastPathComponent). \(target.lastPathComponent) was not changed.") }
            if target.pathExtension.lowercased() == "vmdk" { try correctName() }
            if let old { // Finder tags, and the mark that keeps a disk out of Time Machine
                copyfile(target.path, file.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
                chmod(file.path, old.st_mode & 0o7777)
            }
            guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw DiskImage.failure("Cannot write \(Text.path(file.path))") }
            try Task.checkCancellation()
            if let old {
                try check()
                let now = try Self.state(of: target)
                guard now.st_ino == old.st_ino, now.st_size == old.st_size, now.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec, now.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec else {
                    throw WVMError("Another program changed \(target.lastPathComponent) in the meantime. Nothing was replaced. Try again.")
                }
                guard rename(file.path, target.path) == 0 else { throw DiskImage.failure("Cannot write \(Text.path(target.path))") }
            } else if renamex_np(file.path, target.path, UInt32(RENAME_EXCL)) != 0 {
                let reason = errno
                guard reason == ENOTSUP || reason == EINVAL, !FileManager.default.fileExists(atPath: target.path), rename(file.path, target.path) == 0 else {
                    throw reason == EEXIST || FileManager.default.fileExists(atPath: target.path) ? WVMError("\(target.lastPathComponent) already exists. Choose another name.") : DiskImage.failure("Cannot write \(Text.path(target.path))")
                }
            }
            isDone = true
            let folder = open(target.deletingLastPathComponent().path, O_RDONLY)
            if folder >= 0 { fsync(folder); close(folder) }
        }

        /// A VMDK has its own file name in it.
        private func correctName() throws {
            var text = try DiskImage.get(fd, at: 512, count: 20 * 512)
            guard let name = text.range(of: Data("\"\(file.lastPathComponent)\"".utf8)) else { return }
            let count = text.count
            text.replaceSubrange(name, with: Data("\"\(target.lastPathComponent)\"".utf8))
            text.append(Data(count: count - text.count))
            try DiskImage.put(text, fd, at: 512)
        }

        func discard() {
            if !isDone, isMine { unlink(file.path) }
            close(fd)
        }
    }
}

private extension Data {
    /// A little-endian number. The caller knows that the bytes are there.
    func number(at offset: Int, _ count: Int) -> Int { (0..<count).reversed().reduce(0) { $0 << 8 | Int(self[startIndex + offset + $1]) } }
}

extension URL {
    /// Without symlinks, and without the /private in front of some folders of macOS.
    var real: URL { standardizedFileURL.resolvingSymlinksInPath() }
    /// Two ways to write one file: symlinks, upper and lower case, hard links.
    func isSameFile(as other: URL) -> Bool {
        if real.path == other.real.path { return true }
        var a = stat(), b = stat()
        return stat(path, &a) == 0 && stat(other.path, &b) == 0 && a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size > 0
    }
    /// The space that the file takes on the drive.
    var used: Int64 { var state = stat(); return stat(path, &state) == 0 ? Int64(state.st_blocks) * 512 : 0 }
    fileprivate var isOnSparseVolume: Bool { (try? URL(fileURLWithPath: deletingLastPathComponent().path).resourceValues(forKeys: [.volumeSupportsSparseFilesKey]))?.volumeSupportsSparseFiles ?? true }
}

// MARK: Disks and VMs

extension Home {
    /// The disks and base images of all VMs, and disk files next to them that belong to no VM.
    public func disks() throws -> [DiskImage] {
        let vms = try vms(), files = FileManager.default
        guard files.isExecutableFile(atPath: imageTool.path) else { throw WVMError("WVM is not complete: \(imageTool.path) is missing. Copy WVM.app to Applications again.") }
        var found: [URL] = []
        func add(_ file: URL) { if files.fileExists(atPath: file.path), !found.contains(where: { $0.isSameFile(as: file) }) { found.append(file) } }
        for vm in vms { for disk in [vm.disk] + vm.extraDisks { add(disk); DiskImage.bases(of: disk).forEach(add) } }
        // Of the folder of the VMs only the files directly in it: that is where a new disk is before it belongs to a VM.
        for (place, levels, backups) in vms.map({ ($0.folder, 3, $0.backups) }) + [(folder, 1, folder)] {
            guard let all = files.enumerator(at: place, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let file as URL in all {
                if all.level >= levels || file.isSameFile(as: backups) { all.skipDescendants() }
                if file.isSameFile(as: backups) { continue }
                // The data files of a VMDK in parts are not disks of their own.
                guard DiskFormat(file: file) != nil, file.lastPathComponent.range(of: #"-(flat|delta|[sf][0-9]{3})\.vmdk$"#, options: [.regularExpression, .caseInsensitive]) == nil,
                      (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
                add(file)
            }
        }
        return found.compactMap { file in
            if let image = try? DiskImage.read(file, with: self) { return image }
            return DiskFormat(file: file).map { DiskImage(file: file, format: $0, size: 0, used: file.used, base: nil, isDamaged: true) }
        }
    }

    /// The VMs that need this file: as their disk, as one more disk (DISK2 to DISK5) or as a base image.
    public func users(of file: URL) throws -> [VM] { try vms().filter { $0.use(of: file) != nil } }

    /// A backup, a base image and the disk of a running VM stay as they are.
    func requireFree(_ file: URL, to action: String) throws {
        let name = file.lastPathComponent
        for vm in try vms() {
            if vm.hasBackup(file) { throw WVMError("\(name) is a backup of \(vm.name), and backups are never changed. Convert it to a new disk instead.") }
            if vm.use(of: file) == .base { throw WVMError("\(name) is the base image of \(vm.name). A change to it would destroy that VM. Convert it to a new disk instead.") }
        }
        try requireStill(file, to: action)
        guard FileManager.default.isWritableFile(atPath: file.path), FileManager.default.isWritableFile(atPath: file.deletingLastPathComponent().path) else {
            guard FileManager.default.fileExists(atPath: file.path) else { throw WVMError("There is no file \(Text.path(file.path))") }
            throw WVMError("\(name) is read-only. Change that in Finder with File > Get Info before you \(action).")
        }
    }
    /// Nobody may write to a disk while it is read. A base image is only read, also by a running VM.
    func requireStill(_ file: URL, to action: String) throws {
        let users = try vms().compactMap { vm in vm.use(of: file).map { (vm: vm, use: $0) } }
        if let vm = users.first(where: { $0.use == .disk && $0.vm.isRunning })?.vm { throw WVMError("\(vm.name) is running and uses \(file.lastPathComponent). Shut it down before you \(action).") }
        if !users.contains(where: { $0.use == .base }), let other = Processes.using(file.path).first {
            throw WVMError("Another program is using \(file.lastPathComponent): \(Processes.path(of: other) ?? "process \(other)"). Close it before you \(action).")
        }
    }
    func requireNew(_ file: URL, format: DiskFormat) throws {
        let name = file.lastPathComponent, folder = file.deletingLastPathComponent(), files = FileManager.default
        guard DiskFormat(file: file) == format else { throw WVMError("The name of a \(format.rawValue.uppercased()) disk must end in .\(format.rawValue), not \(name).") }
        guard !files.fileExists(atPath: file.path) else { throw WVMError("\(name) already exists. Choose another name.") }
        guard files.fileExists(atPath: folder.path) else { throw WVMError("There is no folder \(Text.path(folder.path))") }
        guard files.isWritableFile(atPath: folder.path) else { throw WVMError("Cannot write to \(Text.path(folder.path))") }
        // A VM starts from the file "disk" in this folder, whatever its format is. With two of them it could start from the wrong one.
        if file.deletingPathExtension().lastPathComponent.lowercased() == "disk", let vm = try vms().first(where: { $0.folder.appendingPathComponent("disk").isSameFile(as: folder) }) {
            throw WVMError("\(vm.name) starts from the file named \"disk\" in this folder. Choose another name.")
        }
    }
}

extension VM {
    /// The settings DISK2 to DISK5 that are in use, in this order. A path without "/" in front counts from the folder of the VM, as in start-vm.
    public var extraDisks: [URL] { ((try? settings()).map { files(SettingKey.extraDisks, in: $0) } ?? []).map { URL(fileURLWithPath: $0) } }

    enum DiskUse { case disk, base }
    /// The backups count too: they are worth nothing without their base image.
    func use(of file: URL) -> DiskUse? {
        let own = [disk] + extraDisks
        let saved = ((try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? []).map { backups.appendingPathComponent($0) }.filter { DiskFormat(file: $0) != nil }
        let image = (try? settings())?.path("IMAGE").flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        if ((own + saved).flatMap(DiskImage.bases) + [image].compactMap { $0 }).contains(where: { $0.isSameFile(as: file) }) { return .base }
        return own.contains { $0.isSameFile(as: file) } ? .disk : nil
    }
    func hasBackup(_ file: URL) -> Bool { file.deletingLastPathComponent().isSameFile(as: backups) }

    /// Works while the VM is off. A disk can belong to one VM only.
    public func attach(_ file: URL) throws {
        let file = file.standardizedFileURL, name = file.lastPathComponent
        try requireOff("attach a disk")
        let settings = try settings()
        for vm in try home.vms() {
            if vm.hasBackup(file) { throw WVMError("\(name) is a backup of \(vm.name). \(system.name) would write to it. Convert it to a new disk and attach that.") }
            switch vm.use(of: file) {
            case .base: throw WVMError("\(name) is the base image of \(vm.name). \(system.name) would write to it and destroy that VM. Convert it to a new disk and attach that.")
            case .disk: throw WVMError(vm.folder.isSameFile(as: folder) ? "\(self.name) has \(name) already." : "\(name) belongs to \(vm.name). A disk can belong to one VM only.")
            case nil: break
            }
        }
        guard let place = SettingKey.extraDisks.first(where: { (settings[$0] ?? "").isEmpty }) else { throw WVMError("\(self.name) has four more disks already. Detach one first.") }
        let (image, details) = try DiskImage.lookForAttach(file, with: home)
        try home.requireFree(file, to: "attach it")
        if image.isDamaged { throw WVMError("\(name) is marked as damaged. Check it first.") }
        if details == "streamOptimized" { throw WVMError("\(name) is a VMDK for transport, which a VM cannot write to. Convert it to a new disk and attach that.") }
        try change([(.find(place), file.path)])
    }

    /// Takes it out of the VM; the file stays.
    public func detach(_ file: URL) throws {
        let settings = try settings(), key = SettingKey.extraDisks.first { settings.path($0).map { !$0.isEmpty && URL(fileURLWithPath: $0).isSameFile(as: file) } ?? false }
        guard let key else {
            throw WVMError(disk.isSameFile(as: file) ? "\(name) starts from \(file.lastPathComponent), so it cannot be detached." : "\(file.lastPathComponent) is not attached to \(name).")
        }
        try requireOff("detach a disk")
        try change([(.find(key), "")])
    }
}

extension DiskImage {
    /// The disk, and for a VMDK its kind.
    fileprivate static func lookForAttach(_ file: URL, with home: Home) throws -> (DiskImage, String?) {
        let (image, details) = try look(at: file, with: home)
        return (image, specific(details)["create-type"] as? String)
    }
}

extension SettingKey { static let extraDisks = ["DISK2", "DISK3", "DISK4", "DISK5"] }
