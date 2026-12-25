import AppKit
import Foundation
import WVMKit

private let json = Option(name: "--json", value: nil, about: "print the answer as JSON, for scripts")
private let yes = Option(name: "-y, --yes", value: nil, about: "do not ask")

func ask(_ question: String, _ input: Input) throws -> Bool {
    if input.has("--yes") { return true }
    guard isatty(STDIN_FILENO) == 1 else { throw WVMError("\(question) Add --yes to answer yes in a script.") }
    print("\(question) [y/N] ", terminator: "")
    fflush(stdout)
    return ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased())
}

/// NAME=VALUE, as it is typed.
private func setting(_ change: String) throws -> (SettingKey, String) {
    let parts = change.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init), key = try SettingKey.find(parts[0])
    return (key, try key.value(typed: parts[1]))
}

/// The disks come before what is for trouble.
let commands: [Command] = {
    let place = basicCommands.firstIndex { $0.group == "When something is wrong" } ?? basicCommands.count
    return basicCommands[..<place] + diskCommands + basicCommands[place...]
}()

private let basicCommands: [Command] = [
    Command(name: "start", group: "Every day", arguments: "[VM]", about: "Start a VM, or bring its window to the front",
            details: ["The VM keeps running when you close the terminal. The first start after an update of WVM is slower,\nbecause WVM translates the code of the VM again."],
            examples: [("wvm start", "start the only VM"), ("wvm start office", "start the VM with \"office\" in its name")]) { input in
        let vm = try input.vm()
        if vm.isRunning { _ = try vm.start(); print("\(vm.name) is already running. Its window is in front now."); return 0 }
        let waiting = Waiting("Starting \(vm.name) ...")
        do { _ = try vm.start() } catch { waiting.end(Style.out.red("failed")); throw error }
        waiting.end(Style.out.green("done"))
        return 0
    },
    Command(name: "stop", group: "Every day", arguments: "[VM] [--force]", about: "Shut a VM down",
            options: [Option(name: "--force", value: nil, about: "switch the VM off at once. Unsaved work is lost"), Option(name: "--wait", value: "SECONDS", about: "how long to wait for it (120)")],
            details: ["This is the power button of the PC: the system in the VM ends the programs and shuts down. A program with\nunsaved work can hold it up; it then asks in the VM's window."],
            examples: [("wvm stop", "shut down and wait until the VM is off"), ("wvm stop --force", "only when it no longer reacts")]) { input in
        let vm = try input.vm()
        guard vm.isRunning else { print("\(vm.name) is off."); return 0 }
        guard let seconds = Double(input.options["--wait"] ?? "120"), seconds > 0 else { throw UsageError(message: "--wait needs a number of seconds.", command: "stop") }
        if input.has("--force") {
            guard try vm.cutPower() else { throw WVMError("\(vm.name) does not react. Close it in Activity Monitor (process WVM).") }
            print("\(vm.name) is off.")
            return 0
        }
        let waiting = Waiting("Shutting down \(vm.name) ...")
        do {
            if try vm.stop(timeout: seconds) { waiting.end(Style.out.green("off")); return 0 }
        } catch { waiting.end(Style.out.red("failed")); throw error }
        waiting.end(Style.out.yellow("still running"))
        throw WVMError("\(vm.system.name) is still running after \(Int(seconds)) seconds. A program may be asking to save; look at its window.\nTo switch it off without saving: wvm stop --force")
    },
    Command(name: "status", group: "Every day", arguments: "[VM] [--json]", about: "Show whether a VM runs and what it uses", options: [json],
            examples: [("wvm status", ""), ("wvm status --json", "the same for a script")]) { input in
        let vm = try input.vm(), status = try vm.status(), system = vm.system, s = Style.out
        if input.has("--json") { try printJSON(status); return 0 }
        print(s.bold(status.name) + "  " + (status.running ? (vm.isPaused ? s.yellow("paused") : s.green("running")) : s.dim("off")))
        var table = Table()
        func row(_ name: String, _ value: String?) { if let value { table.add([(name, s.dim), (value, { $0 })]) } }
        row("Up", status.uptimeSeconds.map(Text.duration))
        row("CPU", (status.settings["CPU"] ?? "?") + " cores" + (status.cpuPercent.map { ", \($0) % used (100 % is one core)" } ?? ""))
        row("Memory", (status.settings["RAM_MB"].flatMap { Int($0) }.map { "\(Text.bytes(Int64($0) << 20)) for \(system.name)" } ?? "?") + (status.memoryBytes.map { ", \(Text.bytes($0)) used on the Mac" } ?? ""))
        row("Disk", FileManager.default.fileExists(atPath: vm.disk.path) ? "\(Text.bytes(status.diskBytes)) \(status.image == nil ? "used" : "of changes")" : "none")
        row("Image", status.image.map { short($0) + (status.imageConnected ? "" : s.red("  missing")) })
        row("Shared", status.settings["SHARED_FOLDER"].map { $0.isEmpty ? "no folder" : short($0) } ?? short(vm.usualSharedFolder.path))
        row("Ports", status.settings["PORTS"].flatMap { $0.isEmpty ? nil : $0 + " (Mac:\(system.name))" })
        row("Backup", status.lastBackup.map(Text.date) ?? "none")
        table.show(indent: "  ")
        return 0
    },
    Command(name: "list", group: "Every day", arguments: "[--json]", about: "List the VMs", options: [json], examples: [("wvm list", "")]) { input in
        guard input.words.isEmpty else { throw UsageError(message: "list takes no name.", command: "list") }
        let vms = try Home.find().vms(), all = try vms.map { try $0.status(measure: 0) }, s = Style.out
        if input.has("--json") { try printJSON(all); return 0 }
        guard !all.isEmpty else { print("There are no VMs in \(short(Home.find().folder.path)). Create one with: wvm new NAME --image FILE"); return 0 }
        var table = Table()
        table.add(["NAME", "STATE", "CPU", "RAM", "DISK"], s.dim)
        for (vm, machine) in zip(all, vms) {
            let isPaused = vm.running && machine.isPaused
            table.add([(vm.name, s.bold), (isPaused ? "paused" : vm.running ? "running" : "off", isPaused ? s.yellow : vm.running ? s.green : s.dim), (vm.settings["CPU"] ?? "", { $0 }),
                       (vm.settings["RAM_MB"].flatMap { Int($0) }.map { Text.bytes(Int64($0) << 20) } ?? "", { $0 }), (Text.bytes(vm.diskBytes), { $0 })])
        }
        table.show()
        return 0
    },
    Command(name: "settings", group: "Settings", arguments: "[VM] [--json]", about: "Show the settings of a VM", options: [json],
            details: ["They are in the file NAME.wvm in the VM's folder. You can also edit that file."], examples: [("wvm settings", "")]) { input in
        let vm = try input.vm(), settings = try vm.settings(), s = Style.out
        if input.has("--json") { try printJSON(try vm.status(measure: 0).settings); return 0 }
        var table = Table()
        for key in SettingKey.all {
            let value = settings[key.name]
            table.add([(key.name, s.blue), (value.map { $0.isEmpty ? "\"\"" : short($0) } ?? "(default)", value == nil ? s.dim : { $0 }), (key.about, s.dim)])
        }
        table.show()
        print("\nChange one with: wvm set NAME=VALUE")
        return 0
    },
    Command(name: "set", group: "Settings", arguments: "[VM] NAME=VALUE ...", about: "Change settings, such as CPU=8",
            details: ["wvm checks the values first and writes all of them or none. A running VM gets them at its next start:\nshut it down and start it again. A restart inside the VM is not enough.",
                      "With SYSTEM=linux the clock of the PC goes to UTC, unless you set CLOCK yourself."],
            examples: [("wvm set CPU=8 RAM=12G", ""), ("wvm set SCREEN=auto", "the screen follows the size of the window"), ("wvm set SHARED_FOLDER=~/Projects", "a Mac folder for the VM"), ("wvm set PORTS=\"3389:3389 8080:80\"", "Remote Desktop and a web server"),
                       ("wvm set PORTS=2222:22", "for Linux; then: ssh -p 2222 NAME@localhost")]) { input in
        let changes = input.words.filter { $0.contains("=") }, name = input.words.filter { !$0.contains("=") }
        guard !changes.isEmpty else { throw UsageError(message: "set needs at least one NAME=VALUE, such as CPU=8.", command: "set") }
        let vm = try input.vm(name)
        let old = try vm.settings()
        var pairs = try changes.map(setting)
        if let system = pairs.last(where: { $0.0.name == "SYSTEM" }).flatMap({ GuestSystem(rawValue: $0.1.lowercased()) }) {
            var draft = SettingsDraft(old)
            draft.system = system
            pairs += draft.changes.filter { along in !pairs.contains { $0.0.name == along.0.name } }
        }
        try vm.change(pairs)
        let new = try vm.settings()
        var table = Table()
        for (key, _) in pairs { table.add([(key.name, Style.out.blue), (old[key.name] ?? "(default)", Style.out.dim), ("->", { $0 }), (new[key.name] ?? "", { $0 })]) }
        table.show()
        if vm.isRunning { print("\(vm.name) is running and gets this after: wvm stop, wvm start") }
        return 0
    },
    Command(name: "backup", group: "Backups", arguments: "[VM]", about: "Copy the disk and the UEFI settings of a VM that is off",
            details: ["The copy is instant and at first takes no extra space, because macOS shares the data of both files until\none changes. It is on the same drive as the VM: it helps when the VM breaks, not when the drive does.",
                      "The base image is not in the backup. The disk is useless without it."],
            examples: [("wvm stop && wvm backup", "")]) { input in
        let vm = try input.vm(), made = try vm.backUp()
        print("Backup \(Style.out.bold(made.stamp)) of \(vm.name): \(Text.bytes(made.diskBytes)). Go back to it with: wvm restore \(made.stamp)")
        return 0
    },
    Command(name: "backups", group: "Backups", arguments: "[VM] [--json]", about: "List the backups of a VM", options: [json],
            details: ["They are files in the folder \"backup\" of the VM. To delete one, delete its disk-... and uefi-vars-... file."], examples: [("wvm backups", "")]) { input in
        let vm = try input.vm(), all = try vm.listBackups(), s = Style.out
        if input.has("--json") { try printJSON(all); return 0 }
        guard !all.isEmpty else { print("\(vm.name) has no backup. Make one with: wvm backup"); return 0 }
        var table = Table()
        table.add(["BACKUP", "DATE", "DISK"], s.dim)
        for one in all.reversed() { table.add([(one.stamp, s.bold), (Text.date(one), { $0 }), (Text.bytes(one.diskBytes), { $0 })]) }
        table.show()
        return 0
    },
    Command(name: "restore", group: "Backups", arguments: "[VM] BACKUP", about: "Go back to a backup", options: [yes],
            details: ["The VM returns to the state of that backup, with all files on its disk. wvm backs up the present state first,\nso you can undo this with another restore. Folders shared with the Mac stay as they are."],
            examples: [("wvm backups", "find the name of the backup"), ("wvm restore 2026-12-22-1302", "")]) { input in
        guard let stamp = input.words.last else { throw UsageError(message: "restore needs the name of a backup. List them with: wvm backups", command: "restore") }
        let vm = try input.vm(Array(input.words.dropLast()))
        guard let backup = try vm.listBackups().first(where: { $0.stamp == stamp }) else { throw WVMError("\(vm.name) has no backup \(stamp). List them with: wvm backups") }
        try vm.requireOff("restore a backup")
        guard try ask("Put \(vm.name) back to \(stamp)? The present state is backed up first.", input) else { print("Nothing was changed."); return 1 }
        let before = try vm.restore(stamp)
        print("\(vm.name) is back at \(stamp). To undo: wvm restore \(before.stamp)")
        return 0
    },
    Command(name: "check", group: "When something is wrong", arguments: "[VM] [--json]", about: "Look for problems and say how to fix them", options: [json],
            details: ["Looks at the installed WVM, the base image, the disk, the settings, ports and free space.\nIt changes nothing."], examples: [("wvm check", "")]) { input in
        let home = Home.find(), vm = try input.vm(), s = Style.out, findings = home.check() + (try vm.check())
        if input.has("--json") { try printJSON(findings) } else {
            print(s.bold(vm.name))
            for one in findings {
                print("  " + (one.level == .good ? s.green("ok ") : one.level == .warning ? s.yellow("!  ") : s.red("x  ")) + " " + one.text)
                if let fix = one.fix { print("       " + s.dim(fix)) }
            }
        }
        return findings.contains { $0.level == .problem } ? 1 : 0
    },
    Command(name: "logs", group: "When something is wrong", arguments: "[VM] [-f] [-n LINES]", about: "Show the messages of the last run",
            options: [Option(name: "-f, --follow", value: nil, about: "keep showing new lines; stop with Control-C"), Option(name: "-n, --lines", value: "LINES", about: "how many lines (40)"),
                      Option(name: "--tools", value: nil, about: "messages about the clipboard, shared folder and screen size")],
            examples: [("wvm logs", ""), ("wvm logs --tools -f", "while you try copy and paste")]) { input in
        let vm = try input.vm(), file = vm.logs.appendingPathComponent(input.has("--tools") ? "tools.log" : "engine.log").path
        guard let lines = Int(input.options["--lines"] ?? "40"), lines > 0 else { throw UsageError(message: "--lines needs a number.", command: "logs") }
        guard FileManager.default.fileExists(atPath: file) else { print("There are no messages yet: \(short(file)) does not exist."); return 0 }
        let arguments = ["tail", "-n", String(lines)] + (input.has("--follow") ? ["-F"] : []) + [file]
        var list: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
        fflush(stdout)
        execv("/usr/bin/tail", &list)
        throw WVMError("Cannot run tail: \(String(cString: strerror(errno)))")
    },
    Command(name: "shot", group: "When something is wrong", arguments: "[VM] [--out FILE.png]", about: "Save a picture of the screen of a VM",
            options: [Option(name: "-o, --out", value: "FILE.png", about: "where to save it (the current folder, with the date in the name)")],
            examples: [("wvm shot", ""), ("wvm shot -o ~/Desktop/error.png", "")]) { input in
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let name = (input.options["--out"] ?? "WVM \(format.string(from: Date())).png") as NSString, file = URL(fileURLWithPath: name.expandingTildeInPath)
        try input.vm().screenshot(to: file)
        print("Saved \(short(file.path))")
        return 0
    },
    Command(name: "new", group: "More", arguments: "NAME --image FILE | --iso FILE [NAME=VALUE ...]", about: "Create a VM from a disk or an ISO of Windows or Linux",
            options: [Option(name: "--image", value: "FILE", about: "disk with amd64 Windows or Linux: .vhd, .vhdx, .vmdk, .vdi, .qcow2 or .img"), Option(name: "--copy", value: nil, about: "with --image: copy the disk into the VM instead of reading it, as a VHDX"),
                      Option(name: "--iso", value: "FILE", about: "ISO for the CD drive, such as Windows Setup or debian-13.2.0-amd64-netinst.iso"),
                      Option(name: "--system", value: "NAME", about: "windows or linux. Without it the name of FILE says it, or else it is windows"),
                      Option(name: "--disk", value: "GB", about: "size of the disk for --iso (128, for Linux 64)"), Option(name: "--tools", value: "FILE", about: "ISO of VMware Tools for Windows, with the drivers"),
                      Option(name: "--keep-checks", value: nil, about: "leave the hardware checks of Windows 11 on. Setup then needs TPM=on and SECURE_BOOT=on")],
            details: ["WVM only reads the image. What the VM changes goes to a new disk in the VM's folder, so several VMs can use\none image. Do not change, move or rename the image afterwards. It must start with UEFI (a GPT disk).",
                      "Free download of VMware Tools: https://packages.vmware.com/tools/releases/latest/windows/",
                      "A VM for Linux gets 4 GB of memory, 4 cores and a clock in UTC. Its tools are a package of Linux itself:\nopen-vm-tools-desktop. A server without a desktop does not need them."],
            examples: [("wvm new \"Windows test\" --image /Volumes/USB/win11.vhdx", ""), ("wvm new Small --image win11.vhd RAM=6G CPU=4", ""), ("wvm new Fresh --iso Win11.iso --disk 256", ""), ("wvm new Office --iso Win11.iso --keep-checks TPM=on SECURE_BOOT=on", "with the checks of Windows 11"),
                       ("wvm new Server --iso ubuntu-24.04.3-live-server-amd64.iso PORTS=2222:22", "Linux, with a port for ssh")]) { input in
        let name = input.words.filter { !$0.contains("=") }.joined(separator: " ")
        guard !name.isEmpty, (input.options["--image"] == nil) != (input.options["--iso"] == nil) else { throw UsageError(message: "new needs a name and either --image FILE or --iso FILE.", command: "new") }
        func file(_ option: String) -> URL? { input.options[option].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } }
        var changes = try input.words.filter { $0.contains("=") }.map(setting)
        if let typed = input.options["--system"] { changes.append((try .find("SYSTEM"), typed)) }
        else if !changes.contains(where: { $0.0.name == "SYSTEM" }), let found = (file("--iso") ?? file("--image")).flatMap(GuestSystem.guess)?.system { changes.append((try .find("SYSTEM"), found.rawValue)) }
        let system = GuestSystem(rawValue: changes.last { $0.0.name == "SYSTEM" }?.1.lowercased() ?? "") ?? .windows // `create` refuses a wrong one
        guard system == .windows || !input.has("--tools") else { throw UsageError(message: "--tools is for Windows. Linux has open-vm-tools in its own packages.", command: "new") }
        guard let size = Int(input.options["--disk"] ?? String(system.usualDisk)) else { throw UsageError(message: "--disk needs a number of GB.", command: "new") }
        let source: Home.Source = file("--image").map { .image($0, copyAs: input.has("--copy") ? .usual : nil) } ?? .setup(iso: file("--iso")!, disk: .init(gigabytes: size), skipHardwareChecks: !input.has("--keep-checks"))
        let vm = try Home.find().create(name: name, from: source, driverCD: file("--tools"), changes: changes)
        print("Created \(Style.out.bold(vm.name)) for \(system.name) in \(short(vm.folder.path)). Start it with: wvm start \(vm.name)")
        if system == .linux {
            print("With a desktop, install the tools in Linux for the screen size, clipboard and the shared folder:\n\(GuestSystem.toolsCommand)")
        } else if !FileManager.default.fileExists(atPath: vm.driverCD.path) {
            print("For graphics, clipboard and the shared folder, put VMware-tools-windows.iso in its folder \"drivers\" and install it in Windows.")
        }
        return 0
    },
    Command(name: "open", group: "More", arguments: "[VM]", about: "Open the folder of a VM in Finder", examples: [("wvm open", "")]) { input in
        let vm = try input.vm()
        guard NSWorkspace.shared.open(vm.folder) else { throw WVMError("Finder cannot open \(vm.folder.path)") }
        return 0
    },
    Command(name: "version", group: "More", arguments: "", about: "Show which build of WVM is installed", examples: [("wvm version", "")]) { _ in
        let home = Home.find()
        let text = (try? String(contentsOf: home.runtime.appendingPathComponent("VERSION"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        print(text ?? "WVM is not installed in \(short(home.runtime.path)).")
        return text == nil ? 1 : 0
    },
    Command(name: "help", group: "More", arguments: "[COMMAND]", about: "Explain a command", examples: [("wvm help restore", "")]) { input in
        guard let name = input.words.first else { Help.overview(); return 0 }
        guard let command = commands.first(where: { $0.name == name }) else { throw UsageError(message: "There is no command \(name).", command: nil) }
        Help.page(command)
        return 0
    },
] + liveCommands
