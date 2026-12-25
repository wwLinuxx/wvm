import Foundation
import WVMKit

private let json = Option(name: "--json", value: nil, about: "print the answer as JSON, for scripts")
private let kinds = DiskFormat.allCases.map { "." + $0.rawValue }.joined(separator: ", ")

/// `disk` has commands of its own, so its words begin with one of these.
private let parts = ["create": 1, "grow": 1, "convert": 2, "compact": 1, "check": 1]

private func file(_ text: String) -> URL { URL(fileURLWithPath: (text as NSString).expandingTildeInPath).standardizedFileURL }

/// 256, 256G or 1T.
func gigabytes(_ text: String?, _ option: String) throws -> Int {
    var digits = (text ?? "").uppercased(), unit = 1
    if digits.hasSuffix("B") { digits.removeLast() }
    if digits.hasSuffix("T") { unit = 1024; digits.removeLast() } else if digits.hasSuffix("G") { digits.removeLast() }
    guard let number = Int(digits), (1...1_000_000).contains(number) else { throw UsageError(message: "\(option) needs a size in GB, such as \(option) 256.", command: "disk") }
    return number * unit
}

/// Runs the work with a percentage behind the text. Control-C stops it and leaves no half file behind.
private func work(_ text: String, _ job: @escaping @Sendable (@escaping DiskImage.Progress) throws -> Void) throws {
    let isSeen = isatty(STDOUT_FILENO) == 1
    print(text + " ...", terminator: "")
    fflush(stdout)
    let task = Task.detached { try job { if isSeen { print("\r\(text) ... \(Int($0 * 100)) %", terminator: ""); fflush(stdout) } } }
    let signals = [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
        source.setEventHandler { task.cancel() }
        source.resume()
        return source
    }
    defer { signals.forEach { $0.cancel() }; for number in [SIGINT, SIGTERM, SIGHUP] { signal(number, SIG_DFL) } }
    let end = DispatchSemaphore(value: 0), result = Result_()
    Task.detached { result.value = await task.result; end.signal() }
    end.wait()
    let before = isSeen ? "\r\(text) ... " : " "
    switch result.value {
    case .success: print(before + Style.out.green("done") + "  ")
    case .failure(let error):
        print(before + Style.out.red(error is CancellationError ? "stopped" : "failed"))
        throw error is CancellationError ? WVMError("You stopped it. The unfinished file was removed, and nothing else was changed.") : error
    case nil: break
    }
}
private final class Result_: @unchecked Sendable { var value: Result<Void, any Error>? }

private struct Line: Encodable {
    let file: String, format: String, sizeBytes: Int64, usedBytes: Int64, base: String?, fixed: Bool, damaged: Bool, vms: [String]
}

let diskCommands: [Command] = [
    Command(name: "disks", group: "Disks", arguments: "[--json]", about: "List the disks of all VMs, and disk files that belong to none", options: [json],
            details: ["SIZE is what the VM sees, USED what the file takes on the Mac. Backups are not in the list; see: wvm backups"], examples: [("wvm disks", ""), ("wvm disks --json", "")]) { input in
        guard input.words.isEmpty else { throw UsageError(message: "disks takes no name.", command: "disks") }
        let home = Home.find(), s = Style.out
        let all = try home.disks().map { disk in
            Line(file: disk.file.path, format: disk.format.rawValue, sizeBytes: disk.size, usedBytes: disk.used, base: disk.base, fixed: disk.isFixed, damaged: disk.isDamaged, vms: try home.users(of: disk.file).map(\.name))
        }
        if input.has("--json") { try printJSON(all); return 0 }
        guard !all.isEmpty else { print("There are no disks yet. Create a VM with wvm new, or a disk with wvm disk create."); return 0 }
        var table = Table()
        table.add(["SIZE", "USED", "VM", "FILE"], s.dim)
        for disk in all {
            table.add([(disk.sizeBytes == 0 ? "unreadable" : disk.damaged ? "damaged" : Text.bytes(disk.sizeBytes), disk.damaged ? s.red : { $0 }), (Text.bytes(disk.usedBytes), { $0 }),
                       (disk.vms.isEmpty ? "none" : disk.vms.joined(separator: ", "), disk.vms.isEmpty ? s.dim : s.bold), (short(disk.file), { $0 })])
        }
        table.show()
        return 0
    },
    Command(name: "disk", group: "Disks", arguments: "create FILE | grow FILE | convert FILE TO | compact FILE | check FILE", about: "Create, enlarge, convert, compact or check a disk file",
            options: [Option(name: "--size", value: "GB", about: "create: size of the disk, such as 128 or 1T"), Option(name: "--to", value: "GB", about: "grow: the new size"),
                      Option(name: "--format", value: "FORMAT", about: "create: \(DiskFormat.allCases.map(\.rawValue).joined(separator: ", ")). Usually the ending of FILE says it"),
                      Option(name: "--fixed", value: nil, about: "create, convert: take all of the space on the Mac at once")],
            details: ["create   makes a new, empty disk. Attach it to a VM with wvm attach and set it up there; see: wvm help attach",
                      "grow     makes a disk larger. It cannot be made smaller again. The VM sees the new space behind the last\n         partition. In Windows, extend that in Disk Management; in Linux, with growpart and resize2fs.",
                      "convert  writes a copy in the format that the ending of TO says (\(kinds)).\n         The copy is complete in itself: it has what comes from a base image as well.",
                      "compact  makes the file smaller when parts of the disk are empty. Backups keep the space that they share with it.",
                      "check    looks for damage and changes nothing.",
                      "The VM that has the disk must be off. grow and compact write a new file, compare it with the old one and only then\nreplace it. Control-C stops them without harm."],
            examples: [("wvm disk create ~/WVM/data.vhdx --size 256", "a disk that grows as the VM fills it"), ("wvm disk grow ~/WVM/data.vhdx --to 512", ""), ("wvm disk convert old.vmdk new.vhdx", ""),
                       ("wvm disk compact data.qcow2", ""), ("wvm disk check data.qcow2", "")]) { input in
        func wrong(_ text: String) -> UsageError { UsageError(message: text, command: "disk") }
        guard let part = input.words.first, let count = parts[part] else { throw wrong(input.words.isEmpty ? "disk needs one of: create, grow, convert, compact, check." : "disk cannot \(input.words[0]). It can create, grow, convert, compact and check.") }
        let files = input.words.dropFirst().map(file)
        guard files.count == count else { throw wrong(files.count > count ? "disk \(part) got too many words. Put quotes around a name with spaces." : part == "convert" ? "disk convert needs a file and the name of the new one." : "disk \(part) needs a file.") }
        let allowed = ["create": ["--size", "--format", "--fixed"], "grow": ["--to"], "convert": ["--fixed"]][part] ?? []
        if let other = input.options.keys.sorted().first(where: { !allowed.contains($0) }) { throw wrong("disk \(part) does not take \(other).") }
        let home = Home.find(), fixed = input.has("--fixed"), first = files[0], name = first.lastPathComponent
        func format(of url: URL) throws -> DiskFormat {
            guard let format = DiskFormat(file: url) else { throw WVMError("The name of a disk must end in one of \(kinds), not \(url.lastPathComponent).") }
            return format
        }
        switch part {
        case "create":
            var target = first
            if let wanted = input.options["--format"] {
                guard let format = DiskFormat(file: URL(fileURLWithPath: "/x.\(wanted)")) else { throw wrong("There is no format \(wanted). Formats: \(DiskFormat.allCases.map(\.rawValue).joined(separator: ", ")).") }
                if DiskFormat(file: target) == nil { target.appendPathExtension(format.rawValue) }
                guard DiskFormat(file: target) == format else { throw wrong("\(name) is the name of another format than \(wanted).") }
            }
            let size = try gigabytes(input.options["--size"], "--size"), kind = try format(of: target), url = target
            try work("Creating \(url.lastPathComponent)") { try DiskImage.create(url, format: kind, gigabytes: size, fixed: fixed, with: home, progress: $0) }
            print("\(short(url.path)) has \(size) GB. Give it to a VM with: wvm attach")
        case "grow":
            let size = try gigabytes(input.options["--to"], "--to"), disk = try DiskImage.read(first, with: home)
            try work("Making \(name) larger") { try disk.grow(to: size, with: home, progress: $0) }
            print("\(name) had \(Text.bytes(disk.size)) and has \(size) GB now. The partition in it is still as large as before; see: wvm help disk")
        case "convert":
            let kind = try format(of: files[1]), target = files[1], disk = try DiskImage.read(first, with: home)
            try work("Copying \(name)") { try disk.convert(to: target, format: kind, fixed: fixed, with: home, progress: $0) }
            print("\(short(target.path)) takes \(Text.bytes(try DiskImage.read(target, with: home).used)).")
        case "compact":
            let disk = try DiskImage.read(first, with: home)
            try work("Compacting \(name)") { try disk.compact(with: home, progress: $0) }
            let now = try DiskImage.read(first, with: home).used
            print(now < disk.used ? "\(name) took \(Text.bytes(disk.used)) and takes \(Text.bytes(now)) now." : "\(name) has no empty parts, so it stays as it is: \(Text.bytes(now)).")
        default:
            if let found = try DiskImage.damage(of: first, with: home) { print(Style.out.red("x  ") + found); return 1 }
            print(Style.out.green("ok ") + (DiskFormat(file: first) == .img ? "\(name) can be read. A raw image has nothing more to check." : "\(name) has no damage."))
        }
        return 0
    },
    Command(name: "attach", group: "Disks", arguments: "[VM] FILE", about: "Give a VM one more disk",
            details: ["A VM can have four disks besides the one that it starts from, and a disk can belong to one VM only. The VM must be off.\nA new disk is empty. In Windows, open Disk Management, initialize it and create a volume. In Linux, find it with lsblk,\nthen make a partition (fdisk) and a file system (mkfs.ext4)."],
            examples: [("wvm attach ~/WVM/data.vhdx", ""), ("wvm attach office ~/WVM/data.vhdx", "when there is more than one VM")]) { input in
        guard let last = input.words.last else { throw UsageError(message: "attach needs a file.", command: "attach") }
        let vm = try input.vm(Array(input.words.dropLast())), disk = file(last)
        try vm.attach(disk)
        print("\(vm.name) has \(disk.lastPathComponent) from the next start on.")
        return 0
    },
    Command(name: "detach", group: "Disks", arguments: "[VM] FILE", about: "Take a disk out of a VM; the file stays",
            details: ["The VM must be off."], examples: [("wvm detach ~/WVM/data.vhdx", "")]) { input in
        guard let last = input.words.last else { throw UsageError(message: "detach needs a file. List the disks with: wvm disks", command: "detach") }
        let vm = try input.vm(Array(input.words.dropLast())), disk = file(last)
        try vm.detach(disk)
        print("\(vm.name) no longer has \(disk.lastPathComponent). The file is still there.")
        return 0
    },
]
