import Foundation

/// A copy of the disk, the UEFI settings and what the TPM chip remembers: backup/disk-STAMP.qcow2 (or the format that the disk has),
/// backup/uefi-vars-STAMP.fd and backup/tpm-STAMP.permall. With BitLocker, Windows opens its disk only with the TPM that belongs to it.
public struct Backup: Codable, Sendable, Equatable {
    public let stamp: String, date: Date, diskBytes: Int64, hasFirmware: Bool
}

extension VM {
    func backupDisk(_ stamp: String) -> URL { backups.appendingPathComponent("disk-\(stamp).\(disk.pathExtension)") }
    func backupFirmware(_ stamp: String) -> URL { backups.appendingPathComponent("uefi-vars-\(stamp).fd") }

    func backupTPM(_ stamp: String) -> URL { backups.appendingPathComponent("tpm-\(stamp).permall") }

    /// Oldest first.
    public func listBackups() throws -> [Backup] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: backups.path)) ?? [], ending = "." + disk.pathExtension
        return names.compactMap { name -> Backup? in
            guard name.hasPrefix("disk-"), name.hasSuffix(ending) else { return nil }
            let stamp = String(name.dropFirst(5).dropLast(ending.count)), file = backups.appendingPathComponent(name)
            guard !stamp.isEmpty else { return nil }
            return Backup(stamp: stamp, date: Self.date(of: stamp) ?? .distantPast, diskBytes: file.takenBytes, hasFirmware: FileManager.default.fileExists(atPath: backupFirmware(stamp).path))
        }.sorted { ($0.date, $0.stamp) < ($1.date, $1.stamp) }
    }

    static func format(_ pattern: String) -> DateFormatter {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = pattern
        format.isLenient = false
        return format
    }
    static func date(of stamp: String) -> Date? {
        let parts = stamp.split(separator: "-")
        return parts.count >= 4 ? format("yyyy-MM-dd-HHmm").date(from: parts[0..<4].joined(separator: "-")) : format("yyyy-MM-dd").date(from: stamp)
    }

    /// Copies the disk. macOS clones the file: it is instant, and the copy takes space only as far as the disk changes later.
    @discardableResult
    public func backUp(now: Date = Date()) throws -> Backup {
        let hold = try claim("back it up")
        defer { close(hold) }
        return try saveState(now: now)
    }
    private func saveState(now: Date) throws -> Backup {
        try requireOff("back it up")
        guard FileManager.default.fileExists(atPath: disk.path) else { throw WVMError("\(name) has no disk, so there is nothing to back up.") }
        try requireOneFile(disk, before: "back up the VM")
        let state = Self.info(disk.resolvingSymlinksInPath())
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let base = Self.format("yyyy-MM-dd-HHmm").string(from: now)
        var stamp = base, number = 2
        while FileManager.default.fileExists(atPath: backupDisk(stamp).path) { stamp = "\(base)-\(number)"; number += 1 }
        if FileManager.default.fileExists(atPath: firmware.path) { try Self.copy(firmware, to: backupFirmware(stamp)) }
        if FileManager.default.fileExists(atPath: tpm.path) { try Self.copy(tpm, to: backupTPM(stamp)) }
        try Self.copy(disk, to: backupDisk(stamp)) { // on a drive that cannot clone files this takes minutes
            guard Self.info(disk.resolvingSymlinksInPath()) == state, !isRunning else { throw WVMError("The disk of \(name) was changed while it was copied. Shut \(system.name) down and back it up again.") }
        }
        return Backup(stamp: stamp, date: Self.date(of: stamp) ?? now, diskBytes: backupDisk(stamp).takenBytes, hasFirmware: FileManager.default.fileExists(atPath: backupFirmware(stamp).path))
    }

    /// Puts a backup in place of the disk. The state it replaces is backed up first; its stamp is returned.
    public func restore(_ stamp: String, now: Date = Date()) throws -> Backup {
        let hold = try claim("restore a backup")
        defer { close(hold) }
        try requireOff("restore a backup")
        guard let chosen = try listBackups().first(where: { $0.stamp == stamp }) else { throw WVMError("\(name) has no backup \(stamp). List them with: wvm backups") }
        let before = Self.info(disk) == nil ? chosen : try saveState(now: now) // a disk that is gone cannot be saved, and needs its backup most
        try FileManager.default.createDirectory(at: disk.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.copy(backupDisk(stamp), to: disk) { // the firmware goes first, when nothing can fail any more but the last step
            try requireOff("restore a backup")
            if FileManager.default.fileExists(atPath: backupTPM(stamp).path) {
                try FileManager.default.createDirectory(at: tpm.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Self.copy(backupTPM(stamp), to: tpm)
            }
            if chosen.hasFirmware { try Self.copy(backupFirmware(stamp), to: firmware) }
        }
        return before
    }

    /// The target is either the old file or the complete new one, also when the Mac loses power in between. A link stays, and the file behind it is meant.
    /// `check` runs when the copy is complete, right before it takes its place.
    static func copy(_ source: URL, to target: URL, check: () throws -> Void = {}) throws {
        let source = source.resolvingSymlinksInPath(), target = target.resolvingSymlinksInPath(), partial = target.appendingPathExtension("partial")
        try? FileManager.default.removeItem(at: partial)
        do {
            try FileManager.default.copyItem(at: source, to: partial)
            guard partial.size == source.size else { throw WVMError("The copy is not complete.") }
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: partial.path)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw WVMError("Cannot copy \(source.lastPathComponent): \(error.localizedDescription)")
        }
        do { try check() } catch { try? FileManager.default.removeItem(at: partial); throw error }
        guard Darwin.rename(partial.path, target.path) == 0 else { throw WVMError("Cannot write \(target.path): \(String(cString: strerror(errno)))") }
    }
}
