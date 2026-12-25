import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WVMKit

/// What the disk and macOS say about a VM at one moment. Read away from the main thread.
struct Snapshot: Sendable {
    var pid: pid_t?, started: Date?, cpuSeconds = 0.0, memory: Int64 = 0, taken = Date()
    var settings = Settings(text: ""), hasDisk = true, diskBytes: Int64 = 0, image: String?, imageConnected = true
    var freeBytes: Int64?, settingsWait = false, hasDriverCD = false, setupCDIsIn = false, toolsRun = false, hasCable = true

    init(of vm: VM) {
        settings = (try? vm.settings()) ?? settings
        pid = vm.pid
        if let pid {
            started = vm.started(pid)
            if let use = vm.use(of: pid) { cpuSeconds = use.cpu; memory = use.memory }
            settingsWait = vm.settingsAreNewer(than: pid)
            hasCable = vm.isNetworkConnected
            let log = (try? String(contentsOf: vm.logs.appendingPathComponent("tools.log"), encoding: .utf8)) ?? ""
            toolsRun = log.range(of: "Tools: [a-z]", options: .regularExpression) != nil
        }
        let files = FileManager.default
        hasDisk = files.fileExists(atPath: vm.disk.path)
        diskBytes = hasDisk ? vm.disk.takenBytes : 0
        image = vm.baseImage ?? settings.path("IMAGE").flatMap { $0.isEmpty ? nil : $0 }
        if let image { imageConnected = files.fileExists(atPath: image) }
        freeBytes = (try? vm.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
        hasDriverCD = files.fileExists(atPath: vm.driverCD.path)
        setupCDIsIn = !(settings["INSTALL_CD"] ?? "").isEmpty
    }
}

@MainActor @Observable final class Machine: Identifiable {
    enum State { case off, starting, running, stopping }

    let vm: VM
    nonisolated var id: String { vm.folder.path }
    var name: String { vm.name }
    private(set) var now: Snapshot
    private(set) var state = State.off
    /// CPU cores that are busy for the VM, 0 when it is off.
    private(set) var busyCores = 0.0
    private(set) var screen: NSImage?
    private(set) var screenPixels: CGSize?
    private(set) var startedAt = Date.distantPast
    /// When the VM was asked to shut down.
    private(set) var stoppedAt = Date.distantPast
    private(set) var isPaused = false
    /// QEMU stopped the VM because the drive with its disk is full.
    private(set) var isOutOfSpace = false
    @ObservationIgnored private var pauseChanged = Date.distantPast
    var findings: [Finding]?
    @ObservationIgnored private var screenTaken = Date.distantPast
    @ObservationIgnored private var screenIsBeingTaken = false

    init(vm: VM, now: Snapshot? = nil) {
        self.vm = vm
        self.now = now ?? Snapshot(of: vm)
        state = self.now.pid == nil ? .off : .running
        show(vm.lastScreen)
    }

    func update(_ new: Snapshot) {
        guard new.taken >= now.taken else { return } // it took longer than a newer one
        if let pid = new.pid, pid == now.pid, new.taken.timeIntervalSince(now.taken) > 0.2 {
            busyCores = max(0, (new.cpuSeconds - now.cpuSeconds) / new.taken.timeIntervalSince(now.taken))
        } else { busyCores = 0 }
        if new.pid != now.pid {
            setPaused(false)
        }
        now = new
        switch (state, new.pid) {
        case (.off, .some): state = .running
        case (.running, nil), (.stopping, nil): state = .off
        default: break
        }
    }

    /// Looks again. Away from the main thread, because the drive of the VM may be asleep.
    func look() async {
        let vm = vm
        update(await Task.detached { Snapshot(of: vm) }.value)
    }

    /// What QEMU says, unless the person has clicked Pause since the question.
    func learn(_ activity: VM.Activity, askedAt time: Date) {
        guard state == .running, time > pauseChanged else { return }
        if isPaused != activity.isPaused { isPaused = activity.isPaused }
        if isOutOfSpace != activity.isOutOfSpace { isOutOfSpace = activity.isOutOfSpace }
    }
    private func setPaused(_ paused: Bool) { (isPaused, isOutOfSpace, pauseChanged) = (paused, false, Date()) }

    // MARK: While it runs

    /// Something short that QEMU does at once, away from the main thread because its socket may be busy for a moment.
    func ask(_ failure: String, in library: Library, _ work: @escaping @Sendable (VM) throws -> Void, then: @escaping () -> Void = {}) {
        let vm = vm
        Task {
            switch await Task.detached(operation: { Result { try work(vm) } }).value {
            case .success: await look(); then()
            case .failure(let error): library.show(failure, error)
            }
        }
    }
    func pauseOrResume(in library: Library) {
        guard state == .running else { return }
        let paused = isPaused
        ask(paused ? "\(name) is still paused" : "\(name) was not paused", in: library, { try paused ? $0.resume() : $0.pause() }) { self.setPaused(!paused) }
    }
    /// A reset also ends a pause.
    func runsAgain() { setPaused(false) }
    func insertCD(_ iso: URL?, in library: Library) { ask("The CD was not changed", in: library, { try $0.insertCD(iso) }) }

    // MARK: Settings

    var system: GuestSystem { now.settings.system }
    func text(_ key: String) -> String { now.settings[key] ?? "" }
    func isOn(_ key: String, unset: String = "on") -> Bool { (now.settings[key] ?? unset) == "on" }
    var cpus: Int { Int(text("CPU")) ?? 6 }
    var ram: Int { Int(text("RAM_MB")) ?? 8192 }
    var sharedFolder: URL? {
        guard let path = now.settings.path("SHARED_FOLDER") else { return vm.usualSharedFolder }
        return path.isEmpty ? nil : URL(fileURLWithPath: path)
    }

    func set(_ key: String, _ value: String, in library: Library) {
        ask("Cannot change this setting", in: library, { try $0.change([(try SettingKey.find(key), value)]) })
    }

    // MARK: Power

    /// False, and a message, while WVM works on a disk of this VM.
    func isFree(to action: String, in library: Library) -> Bool {
        guard let job = DiskJobs.shared.job(of: vm) else { return true }
        library.message = Message(title: "\(name) cannot \(action) yet", text: "\(job.title). Wait until that is done, or cancel it in the window Disks.")
        return false
    }

    func start(in library: Library) {
        guard state == .off, isFree(to: "start", in: library) else { return }
        state = .starting
        startedAt = Date()
        let vm = vm
        Task {
            let result = await Task.detached { Result { try vm.start() } }.value
            await look()
            state = now.pid == nil ? .off : .running
            screenTaken = .distantPast
            if case .failure(let error) = result { library.show("\(name) did not start", error) }
        }
    }

    func shutDown(in library: Library) {
        guard state == .running else { return }
        state = .stopping
        stoppedAt = Date()
        let vm = vm
        Task {
            let result = await Task.detached { Result { try vm.stop(timeout: 180) } }.value
            await look()
            guard state == .stopping else { return } // it is off, or was switched off and perhaps started again
            state = now.pid == nil ? .off : .running
            switch result {
            case .success(true): break
            case .success(false): library.message = Message(title: "\(system.name) is still running", text: "A program may be asking to save. Look at the window of \(name). To switch it off without saving, choose Machine > Switch Off.")
            case .failure(let error): library.show("\(system.name) did not shut down", error)
            }
        }
    }

    func switchOff(in library: Library) {
        let vm = vm
        if state != .stopping { (state, stoppedAt) = (.stopping, Date()) }
        Task {
            let result = await Task.detached { Result { try vm.cutPower() } }.value
            await look()
            guard state == .stopping else { return }
            state = now.pid == nil ? .off : .running
            switch result {
            case .success(true): break
            case .success(false): library.message = Message(title: "\(name) is still on", text: "WVM has not ended it within 15 seconds. The drive with its disk may not answer. Try again in a moment.")
            case .failure(let error): library.show("\(name) was not switched off", error)
            }
        }
    }

    func openWindow() {
        guard let pid = now.pid, let app = NSRunningApplication(processIdentifier: pid) else { return }
        NSApp.yieldActivation(to: app)
        app.activate(from: .current)
        vm.showWindow(of: pid)
    }

    // MARK: Screen

    /// The VM goes on while its picture is saved, but that costs the Mac a tenth of a second of work. So one every few seconds, and none while the window is covered.
    func refreshScreen(every seconds: TimeInterval) {
        guard state == .running, now.pid != nil, !screenIsBeingTaken, Date().timeIntervalSince(screenTaken) > seconds else { return }
        screenIsBeingTaken = true
        let vm = vm, fresh = vm.lastScreen.deletingLastPathComponent().appendingPathComponent("screen-new.png")
        Task {
            let ok = await Task.detached { () -> Bool in
                guard (try? vm.screenshot(to: fresh)) != nil else { return false }
                return rename(fresh.path, vm.lastScreen.path) == 0
            }.value
            if ok { show(vm.lastScreen) }
            screenTaken = Date()
            screenIsBeingTaken = false
        }
    }

    private func show(_ file: URL) {
        Task {
            let made = await Task.detached { () -> (CGImage, CGSize)? in
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil), let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                      let width = about[kCGImagePropertyPixelWidth] as? CGFloat, let height = about[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0,
                      let small = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { return nil }
                return (small, CGSize(width: width, height: height))
            }.value
            guard let made else { return }
            screen = NSImage(cgImage: made.0, size: .zero)
            screenPixels = made.1
        }
    }

    func savePicture(in library: Library) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(name).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let vm = vm
        Task {
            // QEMU writes the file, and macOS lets only this app into the folder that was chosen.
            let result = await Task.detached { Result {
                let own = vm.lastScreen.deletingLastPathComponent().appendingPathComponent("picture.png")
                try vm.screenshot(to: own)
                try Data(contentsOf: own).write(to: file, options: .atomic)
                try? FileManager.default.removeItem(at: own)
            } }.value
            if case .failure(let error) = result { library.show("The picture was not saved", error) }
        }
    }

    func check() {
        findings = nil
        let vm = vm
        Task { findings = await Task.detached { vm.home.check() + ((try? vm.check()) ?? []) }.value }
    }
}

struct Naming: Identifiable {
    enum Kind { case clone, rename }
    let kind: Kind, machine: Machine
    var id: String { machine.id }
}

struct Message: Identifiable {
    let id = UUID()
    let title: String, text: String
}

extension Error {
    /// WVMKit also speaks to people in a terminal. The app has buttons for those commands.
    var words: String {
        localizedDescription.replacingOccurrences(of: " See: wvm logs", with: " Machine > Logs shows more.")
            .replacingOccurrences(of: ": wvm (start|stop)$", with: ".", options: .regularExpression)
    }
}

/// All VMs in the folder, looked at once a second.
@MainActor @Observable final class Library {
    private(set) var home = Home.find()
    private(set) var machines: [Machine] = []
    var selected: Machine.ID?
    var message: Message?
    var newVM: NewVM?
    var showsCheck = false
    var showsSettings = false
    var showsLogs = false
    var asksToSwitchOff = false
    var asksToThrowAway = false
    var asksToReset = false
    /// The VM that gets a second name: for a clone or for a new name.
    var naming: Naming?
    private(set) var missing: [URL] = []
    /// False until WVM has looked for the VMs once. A drive that sleeps can take most of a minute.
    private(set) var wasRead = false
    /// A sheet or a question is open. The menu waits for it: macOS shows the next one only after this one.
    var isAsking: Bool { newVM != nil || naming != nil || showsCheck || showsSettings || showsLogs || asksToSwitchOff || asksToThrowAway || asksToReset }
    @ObservationIgnored private var unreadable = false
    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var timer: Task<Void, Never>?

    var current: Machine? { machines.first { $0.id == selected } }

    init() {
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func move(to folder: URL) {
        let known = machines.map(\.vm.folder) + home.added
        Home.chosenFolder = folder
        home = Home.find()
        for place in known { _ = try? home.add(place) } // the VMs stay where they are, and stay in the list
        machines = []
        reload()
    }

    /// What is in the folders at one moment.
    private struct Seen: Sendable {
        let vms: Result<[VM], Error>, missing: [URL]
        init(_ home: Home) { vms = Result { try home.vms() }; missing = home.missing }
    }

    /// At once, for what the person has just done. `id` is the VM to choose, for example a new one.
    func reload(selecting id: Machine.ID? = nil) {
        reads += 1
        take(Seen(home), selecting: id)
    }

    private func take(_ seen: Seen, _ all: [String: Snapshot] = [:], selecting id: Machine.ID? = nil) {
        do {
            let vms = try seen.vms.get()
            if seen.missing != missing { missing = seen.missing }
            if vms.map(\.folder.path) != machines.map(\.id) { machines = vms.map { vm in machines.first { $0.id == vm.folder.path } ?? Machine(vm: vm, now: all[vm.folder.path]) } }
            unreadable = false
        } catch {
            if !unreadable { show("WVM cannot read its folder", error) } // once, not every second
            unreadable = true
        }
        if !wasRead { wasRead = true }
        if let id { selected = id }
        guard current == nil else { return }
        // The VM is gone, for example with its drive. A sheet or question about it must not go over to the next VM.
        if selected != nil { (showsCheck, showsSettings, showsLogs, asksToSwitchOff, asksToThrowAway, asksToReset) = (false, false, false, false, false, false) }
        selected = machines.first?.id
    }

    private func tick() async {
        let home = home, before = reads
        let (seen, all) = await Task.detached {
            let seen = Seen(home)
            return (seen, Dictionary(((try? seen.vms.get()) ?? []).map { ($0.folder.path, Snapshot(of: $0)) }, uniquingKeysWith: { $1 }))
        }.value
        guard before == reads else { return } // the person changed the list in the meantime
        take(seen, all)
        for machine in machines { if let new = all[machine.id] { machine.update(new) } }
        ActivityHistory.shared.take(machines)
        if NSApp.occlusionState.contains(.visible) { current?.refreshScreen(every: NSApp.isActive || (current?.now.started ?? .distantPast).timeIntervalSinceNow > -90 ? 4 : 15) }
    }

    func show(_ title: String, _ error: Error) { message = Message(title: title, text: error.words) }
    func attempt(_ title: String, _ work: () throws -> Void) { do { try work() } catch { show(title, error) } }

    func throwAway(_ machine: Machine) {
        guard machine.state == .off, machine.isFree(to: "go to the Trash", in: self) else { return }
        let folder = machine.vm.folder, home = home
        Task {
            let users = await Task.detached { Self.vms(in: home, thatNeed: folder) }.value
            guard users.isEmpty else {
                message = Message(title: "\(machine.name) is still there", text: "\(DiskRow.names(users)) \(users.count == 1 ? "uses" : "use") a file in its folder and would not start any more.")
                return
            }
            NSWorkspace.shared.recycle([folder]) { _, error in
                Task { @MainActor in
                    if let error { self.show("\(machine.name) is still there", error) } else { self.home.remove(folder) } // or it stays in the list under "Not Found"
                    self.reload()
                }
            }
        }
    }
    /// The other VMs with a disk, base image or CD in this folder.
    nonisolated private static func vms(in home: Home, thatNeed folder: URL) -> [VM] {
        ((try? home.vms()) ?? []).filter { vm in
            guard vm.folder.path != folder.path else { return false }
            let settings = try? vm.settings(), files = [vm.baseImage, settings?.path("IMAGE"), settings?.path("INSTALL_CD")].compactMap { $0 } + vm.extraDisks.map(\.path)
            return files.contains { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path.hasPrefix(folder.path + "/") }
        }
    }

    /// Puts a VM in the list that is somewhere else, or came from another Mac.
    func add(_ file: URL) {
        attempt("WVM cannot add this VM") {
            let vm = try home.add(file)
            reload(selecting: isAsking ? nil : vm.folder.path) // a sheet that is open belongs to the VM that is chosen now
            let places = vm.reaches.map { ($0 as NSString).abbreviatingWithTildeInPath }
            if !places.isEmpty { message = Message(title: "\(vm.name) can open files of your Mac", text: "Its settings let \(vm.system.name) use:\n\(places.joined(separator: "\n"))\n\nIf the VM is from somebody else, check its settings before you start it.") }
        }
    }
    func chooseVM() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder of a VM, or the file with the ending .wvm in it."
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: "wvm")].compactMap { $0 }
        panel.prompt = "Add"
        if panel.runModal() == .OK, let file = panel.url { add(file) }
    }
    func takeOffTheList(_ place: URL) {
        home.remove(place)
        reload()
    }

    /// One dialog at a time: what it creates would close a second one. A file goes into the one that is open.
    func makeVM(from file: URL? = nil) {
        guard let open = newVM else { newVM = NewVM(file: file); return }
        guard let file else { return }
        if open.working { DiskJobs.tell("WVM is creating a VM now", "Open \(file.lastPathComponent) again when that is done.") } else { open.take(file) }
    }

    /// A file that was dropped on the window or opened with WVM.
    func open(_ file: URL) {
        if file.pathExtension.lowercased() == "wvm" || file.hasDirectoryPath { return add(file) }
        let known = ["iso", "raw"] + DiskFormat.allCases.map(\.rawValue)
        guard known.contains(file.pathExtension.lowercased()) else {
            message = Message(title: "WVM cannot use \(file.lastPathComponent)", text: "It takes an ISO, or a disk with Windows or Linux: .vhd, .vhdx, .vmdk, .vdi, .qcow2 or .img. A VM of WVM has the ending .wvm.")
            return
        }
        makeVM(from: file)
    }

    /// Where the app may not stay: on the DMG, or in the read-only place where macOS runs an app that was not moved.
    static var mustMove: Bool { Bundle.main.bundlePath.hasPrefix("/Volumes/") || Bundle.main.bundlePath.contains("/AppTranslocation/") }
}
