import SwiftUI
import UniformTypeIdentifiers
import WVMKit

/// What a person changes in the settings of one VM. It goes to the file with "Save", all of it or nothing.
@MainActor @Observable final class MachineSettings {
    private(set) var vm: VM
    var draft: SettingsDraft
    var name: String
    var ports: [PortRow] { didSet { draft.ports = ports.map(\.rule) } }
    /// An ISO with VMware Tools that is copied into the VM when it is saved.
    var toolsCD: URL?
    var ownSize: Bool
    private(set) var facts = Facts()
    private(set) var isSaving = false
    /// To another drive it is a copy, which can take an hour. As a job it can be stopped, and WVM asks before it quits.
    private var moving: DiskJobs.Job?
    /// How much of the VM has moved, while it moves.
    var moved: Double? { moving?.state == .running ? moving?.progress ?? 0 : nil }
    var isStopping: Bool { moved != nil && moving?.isStopping == true }
    var message: Message?

    struct PortRow: Identifiable { let id = UUID(); var rule: PortRule }

    /// What only the disk knows. A drive that slept can take most of a minute to answer, so this is read away from the main thread.
    struct Facts: Sendable {
        var image: String?, hasDriverCD = false, missing: Set<String> = []
        /// A VM that was created without a disk has no folder "disk" either.
        var hasDisk = true, hasDiskFolder = true
        var disks: [String: DiskImage] = [:]
        /// The Mac ports of the other VMs, with the name of the VM.
        var ports: [Int: String] = [:]
        /// The network and MAC address of the other VMs that are in a network with other devices, with the name of the VM.
        var addresses: [[String]: String] = [:]
        /// Nil: not read yet.
        var adapters: [NetworkAdapter]?
    }

    init(_ machine: Machine) {
        let draft = SettingsDraft(machine.now.settings)
        vm = machine.vm
        name = machine.name
        self.draft = draft
        ports = draft.ports.map { PortRow(rule: $0) }
        ownSize = !Self.sizes.contains(draft["SCREEN"])
    }

    static let sizes = ["auto", "1280x800", "1600x900", "1920x1080", "1920x1200", "2560x1440", "3840x2160"]
    var usualFolder: String { vm.usualSharedFolder.path }
    var folders: [(key: String, path: String)] { draft.folders(usual: usualFolder) }
    var newName: String? {
        let text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return text == vm.name ? nil : text
    }
    /// Half a port rule in a network that has no ports is neither an error nor worth writing.
    private var changes: [(SettingKey, String)] { draft.changes.filter { $0.0.name != "PORTS" || draft.usesPorts || !portsAreWrong } }
    private var portsAreWrong: Bool { ports.indices.contains { portProblem($0) != nil } }
    var isChanged: Bool { !changes.isEmpty || newName != nil || toolsCD != nil }
    var isBusy: Bool { isSaving || moved != nil }

    // MARK: What is wrong

    func isWrong(_ page: SettingsPage) -> Bool {
        if page.keys.contains(where: { $0 != "PORTS" && draft.problem($0) != nil }) { return true }
        switch page {
        case .general: return vm.problem(withName: name) != nil
        case .network: return draft.usesPorts && portsAreWrong
        case .sharing: return folders.contains { draft.folderProblem($0.key, usual: usualFolder) != nil }
        default: return false
        }
    }
    var wrongPages: [SettingsPage] { SettingsPage.allCases.filter(isWrong) }
    func portProblem(_ index: Int) -> String? { PortRule.problem(ports.map(\.rule), at: index) }

    // MARK: Looking

    var files: [String] { [draft.path("INSTALL_CD") ?? ""] + draft.disks.map(\.path) + (draft.path("SHARED_FOLDER").map { [$0] } ?? []) + ["SHARED_FOLDER2", "SHARED_FOLDER3"].map { draft.path($0) ?? "" } }

    func look() async {
        let vm = vm, files = files.filter { !$0.isEmpty }, disks = draft.disks.map(\.path)
        let new = await Task.detached {
            var facts = Facts()
            facts.image = vm.baseImage
            facts.hasDisk = FileManager.default.fileExists(atPath: vm.disk.path)
            facts.hasDiskFolder = facts.hasDisk || FileManager.default.fileExists(atPath: vm.disk.deletingLastPathComponent().path)
            facts.hasDriverCD = FileManager.default.fileExists(atPath: vm.driverCD.path)
            facts.missing = Set((files + [facts.image].compactMap { $0 }).filter { !FileManager.default.fileExists(atPath: $0) })
            for file in [vm.disk.path] + disks where !facts.missing.contains(file) { facts.disks[file] = try? DiskImage.read(URL(fileURLWithPath: file), with: vm.home) }
            facts.adapters = NetworkAdapter.all
            for other in (try? vm.home.vms()) ?? [] where other.folder.path != vm.folder.path {
                guard let settings = try? other.settings() else { continue }
                let draft = SettingsDraft(settings)
                if draft.usesPorts { for rule in draft.ports { if let port = rule.macPort { facts.ports[port] = other.name } } }
                if let address = draft.address { facts.addresses[address] = other.name }
            }
            return facts
        }.value
        if !Task.isCancelled { facts = new } // or an old answer of a slow drive would replace a newer one
    }

    /// The VM writes to an added disk, so it must not be one that another VM uses or depends on.
    nonisolated private static func reason(against file: URL, for vm: VM) -> String? {
        guard DiskFormat(file: file) != nil else { return "WVM can use disks of these kinds: .qcow2, .vhdx, .vhd, .vmdk, .vdi and .img." }
        func same(_ other: String) -> Bool {
            let one = file.resolvingSymlinksInPath(), two = URL(fileURLWithPath: other).resolvingSymlinksInPath()
            if one.path == two.path { return true }
            guard let a = try? one.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier, let b = try? two.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier else { return false }
            return a.isEqual(b)
        }
        for other in (try? vm.home.vms()) ?? [vm] {
            if same(other.disk.path) { return "It is the disk that \(other.name) starts from." }
            if other.folder.path != vm.folder.path, other.extraDisks.contains(where: { same($0.path) }) { return "\(other.name) uses it. A disk can belong to one VM only." }
            if [other.baseImage, (try? other.settings())?.path("IMAGE")].contains(where: { $0.map { !$0.isEmpty && same($0) } ?? false }) {
                return "It is the base image of \(other.name). That VM would break as soon as \(vm.system.name) writes to it."
            }
            if file.resolvingSymlinksInPath().path.hasPrefix(other.backups.resolvingSymlinksInPath().path + "/") { return "It is a backup of \(other.name). Copy the file first." }
        }
        // Finds more, such as an image below an image.
        if let user = (try? vm.home.users(of: file))?.first(where: { $0.folder.path != vm.folder.path }) { return "\(user.name) needs it." }
        return nil
    }

    func add(disk file: URL) async {
        let vm = vm, here = draft.disks.contains { $0.path == file.path }
        let reason = here ? "This VM has it already." : await Task.detached { Self.reason(against: file, for: vm) }.value
        if let reason { message = Message(title: "\(file.lastPathComponent) was not added", text: reason) }
        else if let key = draft.freeDisk { draft[key] = file.path }
    }

    func add(folder: URL) {
        guard let key = draft.freeFolder else { return }
        // Without the key in the file, the folder stays the usual one when the VM moves.
        if key == "SHARED_FOLDER", folder.path == usualFolder { draft.forget(key); if draft.path(key) == nil { return } }
        draft[key] = folder.path
    }

    func addPort(to windows: Int?) {
        let taken = Set(ports.compactMap(\.rule.macPort)).union(facts.ports.keys)
        ports.append(PortRow(rule: windows.map { PortRule.free(to: $0, besides: taken) } ?? PortRule()))
    }
    /// The Mac port that leads to Remote Desktop or SSH in the VM.
    var remotePort: Int? { ports.first { $0.rule.windowsPort == draft.system.remote.port }?.rule.macPort }

    // MARK: Writing

    /// True when everything is written.
    func save(_ machine: Machine, in library: Library) async -> Bool {
        guard wrongPages.isEmpty, !isBusy else { return false }
        isSaving = true
        defer { isSaving = false }
        let vm = vm, all = changes, tools = toolsCD, newName = newName
        let result = await Task.detached { () -> (vm: VM, failed: Message?) in
            var failed = "The settings were not saved", now = vm
            do {
                if let tools { try Self.copy(tools, to: vm.driverCD) }
                // While the VM runs, the CD changes in the drive, not only in the file.
                let disc = vm.isRunning ? all.first { $0.0.name == "INSTALL_CD" } : nil
                let changes = all.filter { disc == nil || $0.0.name != "INSTALL_CD" }
                if !changes.isEmpty { try vm.change(changes) }
                if let disc {
                    failed = "The CD was not changed"
                    try vm.insertCD(disc.1.isEmpty ? nil : URL(fileURLWithPath: disc.1))
                }
                if let newName {
                    failed = "The name was not changed"
                    now = try vm.rename(to: newName)
                }
                return (now, nil)
            } catch { return (now, Message(title: failed, text: error.words + (failed.contains("settings") ? "" : " The other changes are saved."))) }
        }.value
        toolsCD = result.failed == nil ? nil : toolsCD
        if result.vm.folder != vm.folder { follow(result.vm, in: library) } else { machine.update(await Task.detached { Snapshot(of: vm) }.value) }
        guard let failed = result.failed else { return true }
        if !failed.title.contains("settings") { reload() }
        message = failed
        return false
    }

    func move(to place: URL, in library: Library) {
        guard !isBusy, !isChanged, place.standardizedFileURL.path != vm.folder.deletingLastPathComponent().path else { return }
        let vm = vm
        moving = DiskJobs.shared.start("Moving \(vm.name)", on: [vm.disk]) { progress in try vm.move(to: place, progress: progress) } then: { new in
            self.follow(new, in: library)
            Task { await self.look() }
        }
        if moving == nil { message = Message(title: "\(vm.name) was not moved", text: "WVM is working on its disk now. Wait until that is done.") }
    }
    /// The VM stays where it is.
    func stopMoving() { moving?.cancel() }

    /// The VM has another folder now, and the library knows a VM by its folder.
    private func follow(_ new: VM, in library: Library) {
        vm = new
        reload()
        library.reload(selecting: new.folder.path)
    }
    private func reload() {
        guard let settings = try? vm.settings() else { return }
        draft = SettingsDraft(settings)
        ports = draft.ports.map { PortRow(rule: $0) }
        ownSize = !Self.sizes.contains(draft["SCREEN"])
    }

    /// The VM has either the old CD or the complete new one.
    nonisolated private static func copy(_ iso: URL, to target: URL) throws {
        let files = FileManager.default, partial = target.appendingPathExtension("partial")
        try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? files.removeItem(at: partial)
        do { try files.copyItem(at: iso, to: partial) } catch {
            try? files.removeItem(at: partial)
            throw WVMError("Cannot copy \(iso.lastPathComponent): \(error.localizedDescription)")
        }
        guard rename(partial.path, target.path) == 0 else { throw WVMError("Cannot write \(target.path)") }
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, system, display, storage, network, sharing
    var id: Self { self }
    var title: String { self == .sharing ? "Sharing and Sound" : rawValue.capitalized }
    var symbol: String {
        switch self { case .general: "gearshape"; case .system: "cpu"; case .display: "display"; case .storage: "internaldrive"; case .network: "network"; case .sharing: "folder.badge.person.crop" }
    }
    var keys: [String] {
        switch self {
        case .general: ["NOTES"]
        case .system: ["SYSTEM", "RAM_MB", "CPU", "CPU_MODEL", "PC_NAMES", "SECURE_BOOT", "TPM", "BOOT", "CLOCK", "ENGINE"]
        case .display: ["SCREEN", "GPU_3D", "FULLSCREEN", "HEADLESS"]
        case .storage: ["IMAGE", "CACHE_IMAGE", "INSTALL_CD", "DRIVER_CD"] + SettingsDraft.diskKeys
        case .network: ["NETWORK", "BRIDGE", "MAC", "PORTS"]
        case .sharing: ["CLIPBOARD", "SOUND"] + SettingsDraft.folderKeys
        }
    }
}

/// All settings of one VM, in sections.
struct MachineSettingsSheet: View {
    let machine: Machine
    @State private var page: SettingsPage
    @State private var model: MachineSettings?
    init(machine: Machine, page: SettingsPage = .general) { self.machine = machine; _page = State(initialValue: page) }

    var body: some View {
        ZStack { if let model { SettingsPages(machine: machine, model: model, page: $page) } } // a Group with nothing in it never appears
            .frame(width: 756, height: 540)
            .onAppear { if model == nil { model = MachineSettings(machine) } }
    }
}

private struct SettingsPages: View {
    let machine: Machine
    @Bindable var model: MachineSettings
    @Binding var page: SettingsPage
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(machine.name).font(.system(size: 13, weight: .semibold)).lineLimit(5).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18).padding(.top, 20).padding(.bottom, 6).help(machine.name)
                    List(SettingsPage.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { one in
                        HStack {
                            Label(one.title, systemImage: one.symbol)
                            Spacer(minLength: 0)
                            if model.isWrong(one) { Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Needs a correction") }
                        }
                        .tag(one)
                    }
                    .listStyle(.sidebar).scrollContentBackground(.hidden)
                }
                .frame(width: 214)
                Divider()
                Form { content }.formStyle(.grouped).disabled(model.isBusy)
            }
            Divider()
            HStack(spacing: 10) {
                if model.isBusy { ProgressView().controlSize(.small) }
                footnote.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Cancel", role: .cancel) { if model.moved != nil { model.stopMoving() } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(model.isSaving || model.isStopping)
                Button("Save") { Task { if await model.save(machine, in: library) { dismiss() } } }
                    .keyboardShortcut(.defaultAction).disabled(model.isBusy || !model.wrongPages.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .interactiveDismissDisabled(model.isBusy)
        .task(id: model.files) { await model.look() }
        .alert(model.message?.title ?? "", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } }), presenting: model.message) { _ in
            Button("OK") {}
        } message: { Text($0.text) }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: GeneralPage(machine: machine, model: model)
        case .system: SystemPage(model: model)
        case .display: DisplayPage(model: model) { page = .network }
        case .storage: StoragePage(machine: machine, model: model)
        case .network: NetworkPage(model: model)
        case .sharing: SharingPage(model: model)
        }
    }

    private var wrong: String? { model.wrongPages.isEmpty ? nil : model.wrongPages.map(\.title).joined(separator: ", ") }
    @ViewBuilder private var footnote: some View {
        if model.isStopping { Text("Stopping. The VM stays where it is.").foregroundStyle(.secondary) }
        else if model.moved != nil { Text("Moving the VM. Do not disconnect a drive now.").foregroundStyle(.secondary) }
        else if let wrong { Text("Correct the marked values first: \(wrong).").foregroundStyle(.red) }
        else if machine.state != .off { Text("\(machine.system.name) is on. Changes start to work after you shut it down and start it again. Only a CD changes at once.").foregroundStyle(.secondary) }
    }
}

// MARK: Parts of the pages

extension MachineSettings {
    /// The name of the system for the texts, as it is chosen now.
    fileprivate var guest: String { draft.system.name }
    fileprivate func value(_ key: String) -> Binding<String> { Binding(get: { self.draft[key] }, set: { self.draft[key] = $0 }) }
    fileprivate var system: Binding<String> { Binding(get: { self.draft["SYSTEM"] }, set: { if let system = GuestSystem(rawValue: $0) { self.draft.system = system } }) }
    fileprivate func isOn(_ key: String) -> Binding<Bool> { Binding(get: { self.draft[key] == "on" }, set: { self.draft[key] = $0 ? "on" : "off" }) }
    fileprivate func isMissing(_ path: String) -> Bool { facts.missing.contains(path) }
}

/// The lines below a label: what it means, what to look out for, what is wrong. A form draws the fourth line of a label very pale,
/// so the remarks have a colour of their own.
private struct Lines: View {
    var about: String?, remark: String?, problem: String?
    var body: some View {
        if let about { Text(about) }
        if let problem { Text("\(Text(Image(systemName: "exclamationmark.circle.fill"))) \(problem)").foregroundStyle(.red) }
        else if let remark { Text("\(Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(.orange)) \(remark)").foregroundStyle(Color.secondary) }
    }
}

/// Label left, a field right. LabeledContent moves its control below a label that grows, which a field must not do while somebody types.
private struct Row<Control: View>: View {
    let title: String
    var about: String?, remark: String?, problem: String?
    @ViewBuilder var control: Control
    init(_ title: String, _ about: String? = nil, remark: String? = nil, problem: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title; self.about = about; self.remark = remark; self.problem = problem; self.control = control()
    }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Lines(about: about, remark: remark, problem: problem).font(.subheadline).foregroundStyle(Color.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.fixedSize()
        }
        .accessibilityElement(children: .contain)
    }
}

private struct Switch: View {
    let title: String, key: String, model: MachineSettings
    var about: String?
    init(_ title: String, _ key: String, _ model: MachineSettings, _ about: String? = nil) { self.title = title; self.key = key; self.model = model; self.about = about }
    var body: some View {
        Toggle(isOn: model.isOn(key)) {
            Text(title)
            Lines(about: about, problem: model.draft.problem(key))
        }
    }
}

private struct Choice: View {
    let title: String, key: String, model: MachineSettings, values: [(String, String)]
    var about: String?, choice: Binding<String>
    init(_ title: String, _ key: String, _ model: MachineSettings, _ values: [(String, String)], _ about: String? = nil, to choice: Binding<String>? = nil) {
        self.title = title; self.key = key; self.model = model; self.values = values; self.about = about; self.choice = choice ?? model.value(key)
    }
    var body: some View {
        Picker(selection: choice) {
            ForEach(values, id: \.0) { Text($0.1).tag($0.0) }
        } label: {
            Text(title)
            Lines(about: about, problem: model.draft.problem(key))
        }
    }
}

/// A short field for a number, with its unit.
private struct NumberField: View {
    let label: String, unit: String?
    @Binding var text: String
    init(_ label: String, _ text: Binding<String>, unit: String? = nil) { self.label = label; _text = text; self.unit = unit }
    var body: some View {
        HStack(spacing: 6) {
            TextField(label, text: $text).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 62)
            if let unit { Text(unit).foregroundStyle(.secondary) }
        }
    }
}

/// A file of the Mac: its name, and below it where it is.
private struct FileLabel: View {
    let path: String
    var more: String?, remark: String?, problem: String?
    var body: some View {
        Text((path as NSString).lastPathComponent).lineLimit(2).truncationMode(.middle)
        if let more { Text(more).monospacedDigit() }
        Text(Say.path((path as NSString).deletingLastPathComponent)).foregroundStyle(Color.secondary).lineLimit(2).truncationMode(.middle).textSelection(.enabled).help(path)
        Lines(remark: remark, problem: problem)
    }
}

@MainActor private func pick(_ message: String, prompt: String, endings: [String] = [], in folder: URL? = nil) -> URL? {
    let panel = NSOpenPanel()
    panel.message = message
    panel.prompt = prompt
    panel.canChooseFiles = !endings.isEmpty
    panel.canChooseDirectories = endings.isEmpty
    panel.canCreateDirectories = endings.isEmpty
    if !endings.isEmpty { panel.allowedContentTypes = endings.compactMap { UTType(filenameExtension: $0) } }
    if let folder { panel.directoryURL = folder }
    return panel.runModal() == .OK ? panel.url : nil
}

// MARK: Pages

private struct GeneralPage: View {
    let machine: Machine
    @Bindable var model: MachineSettings
    @Environment(Library.self) private var library

    var body: some View {
        let place = model.vm.folder.deletingLastPathComponent(), isOff = machine.state == .off
        Section {
            Row("Name", problem: model.vm.problem(withName: model.name)) {
                TextField("Name", text: $model.name).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 330).disabled(!isOff)
            }
            LabeledContent {
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([model.vm.folder]) }
                    Button("Move…") {
                        if let folder = pick("Choose the folder or drive that \(model.vm.name) moves to.", prompt: "Move Here", in: place) { model.move(to: folder, in: library) }
                    }
                    .disabled(!isOff || model.isChanged)
                }
            } label: {
                Text("Folder")
                Text(Say.path(place.path)).lineLimit(3).truncationMode(.middle).textSelection(.enabled).help(model.vm.folder.path)
                if !isOff { Text("Shut the VM down to rename or move it.") } else if model.isChanged { Text("Save your changes before you move the VM.") }
            }
            if let moved = model.moved { ProgressView(value: min(1, max(0, moved))) { Text("Moving") } }
        }
        Section("Notes") {
            TextField("Notes", text: model.value("NOTES"), prompt: Text("What this VM is for, for example"), axis: .vertical).labelsHidden().lineLimit(5...8)
        }
    }
}

private struct SystemPage: View {
    @Bindable var model: MachineSettings
    @Environment(Library.self) private var library
    private let most = SettingKey.ramLimit / 1024, mac = Int(ProcessInfo.processInfo.physicalMemory >> 30), chip = MacChip.this

    private var processor: String {
        chip.efficient == 0 ? "This Mac has \(chip.fast) cores (\(chip.name))." : "This Mac has \(chip.fast) fast and \(chip.efficient) slower cores (\(chip.name))."
    }

    var body: some View {
        let memory = Int(model.draft["RAM_MB"]) ?? 0, cores = Int(model.draft["CPU"]) ?? 0, system = model.draft.system
        let usual = SettingKey.usualRAM(for: system) / 1024, usualCores = SettingKey.usualCPU(for: system)
        Section {
            Choice("Operating system", "SYSTEM", model, GuestSystem.allCases.map { ($0.rawValue, $0.name) }, "What is installed in the VM. WVM chooses the devices of the PC and its clock for it, and Windows does not start with those for Linux.", to: model.system)
        }
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Row("Memory", (system == .linux ? "\(usual) GB is enough for most work in Linux. This Mac has \(mac) GB." : "\(usual) GB suits this Mac, which has \(mac) GB.") + " WVM needs 2 to 3 GB on top.",
                    remark: memory > mac * 512 ? "This is more than half of the Mac's memory. When too little is left for macOS, everything slows down." : nil, problem: model.draft.problem("RAM_MB")) {
                    NumberField("Memory in GB", $model.draft.memory, unit: "GB")
                }
                slider("Memory", Binding(get: { memory / 1024 }, set: { model.draft.memory = String($0) }), 2...max(3, most), usual: usual, unit: "GB")
            }
            VStack(alignment: .leading, spacing: 8) {
                Row("Processor cores", "\(processor) \(usualCores) is a good number for \(model.guest).",
                    remark: cores > chip.fast && chip.efficient > 0 ? "With more than \(chip.fast), \(model.guest) also waits for the slower cores." : nil, problem: model.draft.problem("CPU")) {
                    NumberField("Processor cores", model.value("CPU"), unit: "cores")
                }
                slider("Processor cores", Binding(get: { cores }, set: { model.draft["CPU"] = String($0) }), 1...max(2, SettingKey.cpuLimit), usual: usualCores, unit: "cores")
            }
            Choice("Processor", "CPU_MODEL", model, [("ultra9", "Intel Core Ultra 9 285K"), ("i9", "Intel Core i9-12900K")], "The processor that \(model.guest) and its programs see. It does not change the speed.")
        }
        Section {
            Switch("Look like an ordinary PC", "PC_NAMES", model, "\(model.guest) shows the names of an ASUS board and its BIOS instead of \u{201C}VMware Virtual Platform\u{201D}. Nothing gets faster, and some games still refuse to start.")
            if model.draft["PC_NAMES"] == "on", model.guest == "Windows" {
                Row("Names of the graphics card and VMware Tools", "Copy pc-names.ps1 to Windows and run it there once as administrator. The card then has the name of the GeForce card that comes nearest to the GPU of this Mac.") {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([library.home.runtime.appending(path: "windows/pc-names.ps1")]) }
                }
            }
            Switch("Secure Boot", "SECURE_BOOT", model, "The VM starts only signed systems, such as Windows 10 and 11, Debian and Ubuntu. Windows then refuses drivers with a test signature.")
            Switch("TPM 2.0 chip", "TPM", model, "Windows 11 asks for it, and BitLocker keeps its key there.")
        } footer: {
            if ["SECURE_BOOT", "TPM"].contains(where: model.draft.differs) {
                Text("If BitLocker is on in Windows, it asks for the recovery key at the next start. Have the key ready before you save.")
            }
        }
        Section {
            Choice("Start first from", "BOOT", model, [("disk", "Disk"), ("cd", "CD")], "While its disk is empty, the VM starts from the CD anyway.")
            Choice("Clock", "CLOCK", model, [("local", "Local time, for Windows"), ("utc", "UTC, for Linux")])
            Choice("Engine", "ENGINE", model, [("hybrid", "Fast"), ("tcg", "Slow, for troubleshooting")], "Try the slow one when a program fails in \(model.guest), to see if WVM is the reason.")
        }
    }

    private func slider(_ title: String, _ value: Binding<Int>, _ range: ClosedRange<Int>, usual: Int, unit: String) -> some View {
        Slider(value: Binding(get: { Double(min(max(value.wrappedValue, range.lowerBound), range.upperBound)) }, set: { if Int($0.rounded()) != value.wrappedValue { value.wrappedValue = Int($0.rounded()) } }),
               in: Double(range.lowerBound)...Double(range.upperBound)) { Text(title) } minimumValueLabel: { Text("\(range.lowerBound)") } maximumValueLabel: { Text("\(range.upperBound)") } ticks: {
            SliderTick(Double(min(max(usual, range.lowerBound), range.upperBound)))
        }
        .labelsHidden().monospacedDigit().foregroundStyle(.secondary).accessibilityValue("\(value.wrappedValue) \(unit)")
    }
}

private struct DisplayPage: View {
    @Bindable var model: MachineSettings
    var openNetwork: () -> Void

    private var size: Binding<String> {
        Binding(get: { model.ownSize ? "own" : model.draft["SCREEN"] }, set: { choice in
            model.ownSize = choice == "own"
            if choice != "own" { model.draft["SCREEN"] = choice } else if model.draft["SCREEN"] == "auto" { model.draft["SCREEN"] = "1920x1080" }
        })
    }
    private func side(_ index: Int) -> Binding<String> {
        func parts() -> [String] { let all = model.draft["SCREEN"].split(separator: "x", maxSplits: 1, omittingEmptySubsequences: false).map(String.init); return all.count == 2 ? all : [all[0], ""] }
        return Binding(get: { parts()[index] }, set: { text in
            var all = parts()
            all[index] = text.trimmingCharacters(in: .whitespaces)
            model.draft["SCREEN"] = all.joined(separator: "x")
        })
    }

    var body: some View {
        let isHidden = model.draft["HEADLESS"] == "on"
        Section {
            Picker(selection: size) {
                Text("Follows the window").tag("auto")
                Divider()
                ForEach(MachineSettings.sizes.dropFirst(), id: \.self) { Text($0.replacingOccurrences(of: "x", with: " x ")).tag($0) }
                Divider()
                Text("Other Size").tag("own")
            } label: {
                Text("Screen size")
                Lines(about: model.draft["SCREEN"] == "auto" ? "Sharp text at every size of the window. Needs \(model.draft.system.tools) in \(model.guest)." : "The window scales the picture to its own size.", problem: model.ownSize ? nil : model.draft.problem("SCREEN"))
            }
            if model.ownSize {
                Row("Width and height", problem: model.draft.problem("SCREEN")) {
                    HStack(spacing: 6) {
                        NumberField("Width in pixels", side(0))
                        Text("x").foregroundStyle(.secondary)
                        NumberField("Height in pixels", side(1), unit: "pixels")
                    }
                }
            }
            Switch("Start in full screen", "FULLSCREEN", model, "Command-F changes it later.").disabled(isHidden)
            Switch("3D acceleration", "GPU_3D", model, "Fast graphics for programs and games." + (model.draft.system == .windows ? " Needs VMware Tools in Windows." : ""))
        }
        Section {
            Switch("Run without a window", "HEADLESS", model, model.draft.system == .linux ? "Linux works in the background. You reach it with ssh, and shut it down here in WVM." : "Windows works in the background. You see it with a Remote Desktop program, and shut it down here in WVM.")
            if isHidden { remote }
        }
    }

    @ViewBuilder private var remote: some View {
        let (name, port) = model.draft.system.remote
        if model.draft["NETWORK"] == "off" {
            Row(name, remark: "The network is off, so nothing can reach \(model.guest).") { Button("Open Network", action: openNetwork) }
        } else if model.draft.hasNeighbours || model.remotePort != nil {
            Row(name, way(to: model.draft.hasNeighbours ? nil : model.remotePort)) { EmptyView() }
        } else {
            Row(name, remark: "It needs a port of the Mac that leads to port \(port) of \(model.guest).") { Button("Add Port") { model.addPort(to: port) } }
        }
    }
    /// Nil: the VM has an address of its own.
    private func way(to port: Int?) -> String {
        switch model.draft.system {
        case .windows: "Connect to \(port.map { "localhost:\($0)" } ?? "the IP address of Windows; the command ipconfig shows it there"). Switch Remote Desktop on in Windows first, in Settings > System. Windows Home does not have it."
        case .linux: "Type in Terminal: \(port.map { "ssh -p \($0) NAME@localhost" } ?? "ssh NAME@ADDRESS; the command hostname -I shows the address in Linux"). Linux needs the SSH server for it, the package openssh-server."
        }
    }
}

private struct StoragePage: View {
    let machine: Machine
    @Bindable var model: MachineSettings
    @State private var growing: DiskImage?
    @State private var makesDisk = false

    private func about(_ path: String) -> String? {
        let format = DiskFormat(file: URL(fileURLWithPath: path))?.title
        guard let disk = model.facts.disks[path] else { return format }
        return "\(disk.format.title), \(Say.bytes(disk.size)), takes \(Say.bytes(disk.used)) on the Mac"
    }

    var body: some View {
        let draft = model.draft, main = model.vm.disk.path, image = model.facts.image ?? draft.path("IMAGE").flatMap { $0.isEmpty ? nil : $0 }
        Section("Disk of \(model.guest)") {
            if !model.facts.hasDisk {
                if model.facts.hasDiskFolder { Lines(problem: "The disk of this VM is missing. Put it back in the folder of the VM.") } else { Text("None. This VM starts from a CD.").foregroundStyle(.secondary) }
            } else { LabeledContent {
                Button("Make Larger…") { growing = model.facts.disks[main] }.disabled(machine.state != .off || model.facts.disks[main] == nil)
            } label: {
                Text((main as NSString).lastPathComponent)
                if let about = about(main) { Text(about).monospacedDigit() }
                if model.facts.disks[main]?.isDamaged == true { Lines(remark: "The disk is marked as damaged. Copy your files out of \(model.guest).") }
            } }
            if let image { base(image) }
        }
        Section {
            ForEach(draft.disks, id: \.key) { key, path in
                LabeledContent {
                    Button("Remove") { model.draft[key] = "" }.help("Takes the disk out of the VM. The file stays.").accessibilityLabel("Remove \((path as NSString).lastPathComponent)")
                } label: {
                    FileLabel(path: path, more: about(path), remark: model.isMissing(path) ? "The file is not there. Connect its drive or remove the disk, or the VM will not start." : nil, problem: draft.problem(key))
                }
            }
            HStack {
                Text(draft.freeDisk == nil ? "A VM can have four more disks." : draft.disks.isEmpty ? "None" : "").foregroundStyle(.secondary)
                Spacer()
                Button("New Disk…") { makesDisk = true }
                Button("Existing Disk…") {
                    if let file = pick("Choose a disk. \(model.guest) will write to it.", prompt: "Add", endings: DiskFormat.allCases.map(\.rawValue) + ["raw"], in: model.vm.folder) { Task { await model.add(disk: file) } }
                }
            }
            .disabled(draft.freeDisk == nil)
        } header: { Text("More disks") } footer: {
            if !draft.disks.isEmpty { Text("Removing a disk takes it out of the VM. Its file stays.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
        }
        Section(model.draft.system == .linux ? "CD drive" : "CD drives") {
            let disc = draft.path("INSTALL_CD") ?? ""
            LabeledContent {
                HStack {
                    if !disc.isEmpty { Button("Take Out") { model.draft["INSTALL_CD"] = "" } }
                    Button("Choose ISO…") { if let file = pick("Choose the CD or DVD for \(model.guest).", prompt: "Insert", endings: ["iso"]) { model.draft["INSTALL_CD"] = file.path } }
                }
            } label: {
                if disc.isEmpty { Text("CD drive"); Text("Empty"); Lines(problem: draft.problem("INSTALL_CD")) }
                else { FileLabel(path: disc, remark: model.isMissing(disc) ? "The file is not there. Connect its drive or take the CD out, or the VM will not start." : nil, problem: draft.problem("INSTALL_CD")) }
            }
            if draft.system == .windows { toolsCD }
        }
        .sheet(item: $growing) { disk in GrowDiskSheet(disk: disk, home: model.vm.home) { growing = nil; Task { await model.look() } } }
        .sheet(isPresented: $makesDisk) {
            // A folder "disk" without the disk that the VM starts from would keep such a VM from starting.
            NewDiskSheet(folder: model.facts.hasDiskFolder ? model.vm.disk.deletingLastPathComponent() : model.vm.folder, home: model.vm.home) { file in makesDisk = false; Task { await model.add(disk: file) } }
        }
    }

    /// Linux has its tools in its own packages and needs no CD.
    @ViewBuilder private var toolsCD: some View {
        Switch("CD with VMware Tools", "DRIVER_CD", model, "The drivers for graphics, copy and paste and shared folders. Run setup64.exe from it in Windows.")
        LabeledContent {
            Button("Choose ISO…") { if let file = pick("Choose the ISO of VMware Tools for Windows. WVM copies it into the VM.", prompt: "Choose", endings: ["iso"]) { model.toolsCD = file } }
        } label: {
            if let new = model.toolsCD { Text(new.lastPathComponent).lineLimit(2).truncationMode(.middle); Text("WVM copies it into the VM when you save.") }
            else if model.facts.hasDriverCD { Text("VMware Tools"); Text("The ISO is in the VM. Choose another one to update it.") }
            else {
                Text("VMware Tools")
                if model.draft["DRIVER_CD"] == "on" { Lines(remark: "The ISO is not in the VM yet.") }
                Text("[Free download](\(NewVM.toolsPage.absoluteString)): take the file VMware-tools-windows with the ending .iso.")
            }
        }
    }

    @ViewBuilder private func base(_ image: String) -> some View {
        let own = model.draft.path("IMAGE") ?? "", differs = model.facts.image != nil && (own as NSString).standardizingPath != (image as NSString).standardizingPath
        LabeledContent {
            if differs { Button("Correct It") { model.draft["IMAGE"] = image } } else { EmptyView() }
        } label: {
            Text("Base image")
            Text(Say.path(image)).lineLimit(3).truncationMode(.middle).textSelection(.enabled).help(image)
            Text("\(model.guest) comes from this file. WVM only reads it. Do not move or change it.")
            Lines(remark: model.isMissing(image) ? "The file is not there. Connect its drive." : differs ? "The settings name another file, \(own.isEmpty ? "none" : Say.path(own)). The disk was made for this one." : nil, problem: model.draft.problem("IMAGE"))
        }
        Switch("Keep a copy of what \(model.guest) reads", "CACHE_IMAGE", model, "What \(model.guest) reads from the base image is also kept on its own disk, so it opens about twice as fast the next time as from a USB drive. The disk grows by that much. WVM skips this while the Mac has less than 60 GB free.")
    }
}

private struct NetworkPage: View {
    @Bindable var model: MachineSettings

    private var about: String? {
        let system = model.guest
        return switch model.draft["NETWORK"] {
        case "nat": "\(system) reaches the internet and your network through the Mac. Only this Mac reaches \(system), through the ports below."
        case "bridged": "\(system) is a device of its own in your network and gets its address from the router. Every device there can reach it, so use this only in a network that you trust."
        case "host": "\(system) and this Mac reach each other. There is no internet."
        case "isolated": "\(system) reaches nothing. The Mac reaches it through the ports below."
        case "off": "\(system) has no network adapter."
        default: nil
        }
    }
    private var adapters: [(String, String)] {
        let saved = model.draft["BRIDGE"], found = model.facts.adapters ?? []
        let known = found.map { ($0.id, $0.title.contains($0.id) ? $0.title : "\($0.title) (\($0.id))") }
        let gone = saved.isEmpty || found.contains { $0.id == saved } ? [] : [(saved, model.facts.adapters == nil ? saved : "\(saved) (not connected)")]
        return [("", "Automatic")] + known + gone
    }
    private var addressRemark: String? {
        model.draft.address.flatMap { model.facts.addresses[$0] }.map { "\($0) has the same address. The two get in each other's way in one network. Make a new address." }
    }

    var body: some View {
        let isOff = model.draft["NETWORK"] == "off"
        Section {
            Choice("Network", "NETWORK", model, [("nat", "NAT"), ("bridged", "Bridged (address from the router)"), ("host", "Host only"), ("isolated", "Ports only"), ("off", "Off")], about)
            if model.draft["NETWORK"] == "bridged" { Choice("Adapter", "BRIDGE", model, adapters, "The connection of the Mac that \(model.guest) shares.") }
            Row("MAC address", model.draft["NETWORK"] == "bridged" ? "Leave it empty, unless the router should know \(model.guest) by a fixed one." : "Leave it empty unless something needs its own.", remark: addressRemark, problem: model.draft.problem("MAC")) {
                HStack {
                    TextField("MAC address", text: model.value("MAC"), prompt: Text("Usual")).labelsHidden().textFieldStyle(.roundedBorder).monospaced().frame(width: 166)
                    Button("New Address") { model.draft["MAC"] = SettingKey.randomMAC() }
                }
            }
            .disabled(isOff)
        }
        if model.draft.usesPorts { ports } else {
            Section("Ports") { Text(isOff ? "Without an adapter there is nothing to reach." : "\(model.guest) has an address of its own, so no ports are needed.").foregroundStyle(.secondary) }
        }
    }

    private var ports: some View {
        Section {
            if !model.ports.isEmpty {
                HStack(spacing: 12) {
                    Text("Mac port").frame(width: 76, alignment: .leading)
                    Text("\(model.guest) port").frame(width: 92, alignment: .leading)
                    Text("For")
                }
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            ForEach($model.ports) { $row in line($row) }
            HStack {
                if model.ports.isEmpty { Text("None").foregroundStyle(.secondary) }
                Spacer()
                Menu("Add Port") {
                    ForEach(PortRule.known(for: model.draft.system), id: \.windows) { one in Button("\(one.name) (\(String(one.windows)))") { model.addPort(to: one.windows) } }
                    Divider()
                    Button("Other Port") { model.addPort(to: nil) }
                }
                .fixedSize()
            }
        } header: { Text("Ports") } footer: {
            Text("They let programs on this Mac reach a service in \(model.guest), at localhost and the Mac port.\(sshExample)")
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var sshExample: String { model.draft.system == .linux ? " With Mac port \(String(model.remotePort ?? 2222)) and Linux port 22, for example: ssh -p \(String(model.remotePort ?? 2222)) NAME@localhost" : "" }

    private func line(_ row: Binding<MachineSettings.PortRow>) -> some View {
        let rule = row.wrappedValue.rule, index = model.ports.firstIndex { $0.id == row.wrappedValue.id } ?? 0, problem = model.portProblem(index)
        let remark: String? = rule.macPort.flatMap { port in
            if port < 1024 { return "macOS refuses ports below 1024 to most programs, and then the VM does not start. Take a higher Mac port, such as \(PortRule.free(to: rule.windowsPort ?? port, besides: []).mac)." }
            return model.facts.ports[port].map { "\($0) uses this Mac port too, so only one of the two VMs can run at a time." }
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                NumberField("Mac port", row.rule.mac).frame(width: 76, alignment: .leading)
                NumberField("\(model.guest) port", row.rule.windows).frame(width: 92, alignment: .leading)
                Text(rule.name ?? "").foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Button { model.ports.removeAll { $0.id == row.wrappedValue.id } } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).help("Remove this port").accessibilityLabel("Remove port \(rule.mac)")
            }
            Lines(remark: remark, problem: problem).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SharingPage: View {
    @Bindable var model: MachineSettings

    var body: some View {
        let folders = model.folders, usual = model.usualFolder, isLinux = model.draft.system == .linux
        Section {
            Switch("Copy and paste", "CLIPBOARD", model, "Text, between the Mac and \(model.guest) in both directions. Needs \(model.draft.system.tools) in \(model.guest).")
        }
        Section {
            ForEach(folders, id: \.key) { key, path in
                let address = (isLinux ? "/mnt/hgfs/" : "\\\\vmware-host\\Shared Folders\\") + (path as NSString).lastPathComponent, isUsual = model.draft.path(key) == nil
                LabeledContent {
                    Button("Remove") { model.draft[key] = "" }.accessibilityLabel("Remove \((path as NSString).lastPathComponent)")
                } label: {
                    Text(Say.path(path)).lineLimit(2).truncationMode(.middle).help(path)
                    Text(address).monospaced().lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Lines(remark: !isUsual && model.isMissing(path) ? "The folder is not there. WVM makes it at the start, if its drive is connected." : nil, problem: model.draft.folderProblem(key, usual: usual))
                }
            }
            HStack {
                Text(folders.isEmpty ? "None" : model.draft.freeFolder == nil ? "\(model.guest) can get three folders." : "").foregroundStyle(.secondary)
                Spacer()
                Menu("Add Folder") {
                    if model.draft.freeFolder == "SHARED_FOLDER" { Button("Usual Folder (\(Say.path(usual)))") { model.add(folder: URL(fileURLWithPath: usual)) } }
                    Button("Choose…") {
                        if let folder = pick("\(model.guest) can read and change everything in this folder.", prompt: "Share") { model.add(folder: folder) }
                    }
                }
                .fixedSize().disabled(model.draft.freeFolder == nil)
            }
        } header: { Text("Shared folders") } footer: {
            Text("\(model.guest) can read and change everything in them. Needs \(model.draft.system.tools) in \(model.guest). " + (isLinux ? "To see them there: sudo mkdir -p /mnt/hgfs; sudo vmhgfs-fuse .host:/ /mnt/hgfs -o allow_other"
                : "To open one, type the address below its name into the File Explorer."))
                .textSelection(.enabled)
                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        }
        Section("Sound") {
            Switch("Sound", "SOUND", model, "\(model.guest) plays on the speakers of the Mac.")
        }
    }
}
