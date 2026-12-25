import Foundation
import WVMKit

/// What the menus Machine and Devices do in the app.
let liveCommands: [Command] = [
    Command(name: "pause", group: "Every day", arguments: "[VM]", about: "Hold a VM where it is",
            details: ["The VM stands still and uses no CPU, but keeps its memory. Connections to the internet may break\nwhen the pause is long."],
            examples: [("wvm pause", ""), ("wvm resume", "go on")]) { input in
        let vm = try input.vm()
        try vm.pause()
        print("\(vm.name) is paused. To go on: wvm resume")
        return 0
    },
    Command(name: "resume", group: "Every day", arguments: "[VM]", about: "Go on after a pause", examples: [("wvm resume", "")]) { input in
        let vm = try input.vm()
        try vm.resume()
        print("\(vm.name) is running.")
        return 0
    },
    Command(name: "reset", group: "Every day", arguments: "[VM]", about: "Start a VM again at once, without saving", options: [Option(name: "-y, --yes", value: nil, about: "do not ask")],
            details: ["This is the reset button of the PC, for a VM that no longer reacts. Unsaved work is lost.\nThe VM keeps the settings that it was started with; new ones need: wvm stop, wvm start"],
            examples: [("wvm reset", ""), ("wvm reset office --yes", "in a script")]) { input in
        let vm = try input.vm()
        guard vm.isRunning else { throw WVMError("\(vm.name) is off. Start it with: wvm start") }
        guard try ask("Reset \(vm.name)? Unsaved work in \(vm.system.name) is lost.", input) else { print("Nothing was changed."); return 1 }
        try vm.reset()
        print("\(vm.name) starts again.")
        return 0
    },
    Command(name: "cd", group: "Every day", arguments: "[VM] FILE.iso | [VM] --eject", about: "Put a CD into the drive of the VM, or take it out",
            options: [Option(name: "--eject", value: nil, about: "take the CD out")],
            details: ["Works while the VM runs and while it is off. The CD is still in the drive after the next start.\nWVM only reads the file."],
            examples: [("wvm cd ~/Downloads/Drivers.iso", ""), ("wvm cd office Office.iso", "for the VM with \"office\" in its name"), ("wvm cd --eject", "")]) { input in
        if input.has("--eject") {
            guard input.words.last?.lowercased().hasSuffix(".iso") != true else { throw UsageError(message: "cd takes either a file or --eject.", command: "cd") }
            let vm = try input.vm()
            try vm.insertCD(nil)
            print("The CD drive of \(vm.name) is empty.")
            return 0
        }
        guard let file = input.words.last else { throw UsageError(message: "cd needs an ISO file, or --eject.", command: "cd") }
        let iso = path(file)
        guard iso.pathExtension.lowercased() == "iso" else { throw UsageError(message: "\(file) is not an ISO file.", command: "cd") }
        let vm = try input.vm(Array(input.words.dropLast()))
        try vm.insertCD(iso)
        print("\(iso.lastPathComponent) is in the CD drive of \(vm.name).")
        return 0
    },
    Command(name: "clone", group: "More", arguments: "[VM] NEW_NAME [--in FOLDER]", about: "Make a complete copy of a VM that is off",
            options: [Option(name: "--in", value: "FOLDER", about: "where to put it (next to the VM)")],
            details: ["The copy is instant and at first takes no extra space, because macOS shares the data of both until one\nchanges. On another drive it is a real copy, which takes time and space.",
                      "The copy uses the same base image. It gets no backups, and no disks that are outside of the VM's folder.\nThe computer inside has the same name in both; change it in one of them when both are in your network."],
            examples: [("wvm clone \"Windows test\"", "copy the only VM"), ("wvm clone office Second --in /Volumes/USB", "copy the VM with \"office\" in its name to a drive")]) { input in
        guard let name = input.words.last else { throw UsageError(message: "clone needs a name for the copy.", command: "clone") }
        let vm = try input.vm(Array(input.words.dropLast())), place = input.options["--in"].map(path), left = vm.disksOutside
        let copy = try withProgress("Cloning \(vm.name)") { try vm.clone(as: name, in: place, progress: $0) }
        print("Created \(Style.out.bold(copy.name)) in \(short(copy.folder.path)). Start it with: wvm start \(quoted(copy.name))")
        for disk in left { print("Not in the copy, because a disk belongs to one VM: \(short(disk.path))") }
        return 0
    },
    Command(name: "rename", group: "More", arguments: "[VM] NEW_NAME", about: "Give a VM that is off another name",
            details: ["The folder and the settings file get the new name. The name of the computer inside the VM stays."],
            examples: [("wvm rename \"Windows 11 - Work\"", "the only VM"), ("wvm rename office Pro", "the VM with \"office\" in its name")]) { input in
        guard let name = input.words.last else { throw UsageError(message: "rename needs the new name.", command: "rename") }
        let vm = try input.vm(Array(input.words.dropLast())), new = try vm.rename(to: name)
        print("\(vm.name) is now \(Style.out.bold(new.name)), in \(short(new.folder.path)).")
        return 0
    },
    Command(name: "move", group: "More", arguments: "[VM] FOLDER", about: "Move a VM that is off to another folder or drive",
            details: ["FOLDER gets the folder of the VM. On another drive wvm copies everything, checks it and then puts the old\nfolder into the Trash. Empty the Trash to get the space back.",
                      "Backups share their data with the disk. On another drive each of them takes its full space.\nDisks outside of the VM's folder and the base image stay where they are."],
            examples: [("wvm move /Volumes/USB", "the only VM"), ("wvm move office ~/VMs", "the VM with \"office\" in its name")]) { input in
        guard let folder = input.words.last else { throw UsageError(message: "move needs a folder.", command: "move") }
        let vm = try input.vm(Array(input.words.dropLast())), place = path(folder)
        let moved = try withProgress("Moving \(vm.name)") { try vm.move(to: place, progress: $0) }
        print("\(Style.out.bold(moved.name)) is now in \(short(moved.folder.path)).")
        return 0
    },
    Command(name: "add", group: "More", arguments: "FILE.wvm", about: "Put a VM from another folder on the list",
            details: ["FILE.wvm is in the folder of each VM. The folder itself will do as well. Nothing is copied or moved."],
            examples: [("wvm add \"/Volumes/USB/Windows 11/Windows 11.wvm\"", ""), ("wvm add ~/Downloads/Test", "")]) { input in
        guard input.words.count == 1, let file = input.words.first else { throw UsageError(message: "add needs one file. Put quotes around a name with spaces.", command: "add") }
        let vm = try Home.find().add(path(file))
        print("\(Style.out.bold(vm.name)) is on the list. Start it with: wvm start \(quoted(vm.name))")
        if !vm.reaches.isEmpty { print("Its settings let \(vm.system.name) open this on your Mac. If the VM is from somebody else, look at it before the first start:\n" + vm.reaches.map { "  " + short($0) }.joined(separator: "\n")) }
        return 0
    },
    Command(name: "remove", group: "More", arguments: "[VM]", about: "Take a VM off the list. Its files stay",
            details: ["Only for a VM from another folder that was put on the list. The VMs in the usual folder are always on it;\nto delete one, put its folder into the Trash. The command also removes a VM whose drive is not connected."],
            examples: [("wvm remove test", "")]) { input in
        let home = Home.find(), text = input.words.joined(separator: " ")
        if let gone = home.missing.first(where: { $0.lastPathComponent.caseInsensitiveCompare(text) == .orderedSame }) {
            home.remove(gone)
            print("\(gone.lastPathComponent) is off the list. It was in \(short(gone.path)).")
            return 0
        }
        let vm = try input.vm()
        guard home.added.contains(where: { $0.path == vm.folder.path }) else {
            throw WVMError("\(vm.name) is in \(short(home.folder.path)), so it is always on the list. To delete it, shut it down and put its folder into the Trash:\n\(short(vm.folder.path))")
        }
        guard !vm.isRunning else { throw WVMError("\(vm.name) is running. Shut it down first: wvm stop \(quoted(vm.name))") }
        home.remove(vm.folder)
        print("\(vm.name) is off the list. Its files are still in \(short(vm.folder.path)). Put it back with: wvm add \(quoted(vm.folder.path))")
        return 0
    },
]

private func path(_ typed: String) -> URL { URL(fileURLWithPath: (typed as NSString).expandingTildeInPath) }

/// As a shell needs it.
private func quoted(_ text: String) -> String {
    text.range(of: "^[A-Za-z0-9_./+-]+$", options: .regularExpression) != nil ? text : "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// Shows how far a long copy is while a person is looking. Control-C stops the work and lets it clean up.
private func withProgress<T: Sendable>(_ title: String, _ work: @escaping @Sendable (@escaping DiskImage.Progress) throws -> T) throws -> T {
    let isWatched = isatty(STDOUT_FILENO) == 1, begin = Date(), result = Answer<T>(), done = DispatchSemaphore(value: 0)
    let task = Task.detached {
        result.value = Result { try work { part in
            if isWatched, Date().timeIntervalSince(begin) > 0.5 { print("\r\(title) ... \(Int(part * 100)) %", terminator: ""); fflush(stdout) }
        } }
        done.signal()
    }
    signal(SIGINT, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
    stop.setEventHandler { task.cancel() }
    stop.resume()
    done.wait()
    stop.cancel()
    signal(SIGINT, SIG_DFL)
    if isWatched { print("\r\u{1B}[K", terminator: ""); fflush(stdout) }
    do { return try result.value!.get() } catch is CancellationError { throw WVMError("Stopped. Nothing was changed.") }
}
private final class Answer<T>: @unchecked Sendable { var value: Result<T, Error>? }
