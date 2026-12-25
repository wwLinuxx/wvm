import SwiftUI
import UniformTypeIdentifiers
import WVMKit

/// What the person fills in for a new VM.
@MainActor @Observable final class NewVM: Identifiable {
    enum DiskChoice { case new, existing, none }
    enum Field: CaseIterable { case name, folder, iso, image, copy, size, format }
    /// What stands under a field. The VM cannot be created while something is missing or wrong.
    struct Note: Identifiable, Equatable {
        enum Level { case hint, missing, caution, wrong }
        let level: Level, text: String
        var id: String { text }
        init(_ level: Level, _ text: String) { self.level = level; self.text = text }
    }

    var name = ""
    /// The folder that gets the folder of the VM. Nil: the usual one.
    var place: URL?
    /// The CD in the drive of the PC, if any.
    var iso: URL? { didSet { learnFromFile() } }
    var skipChecks = true
    var disk = DiskChoice.new { didSet { if disk != oldValue { learnFromFile() } } }
    var image: URL? { didSet { learnFromFile() } }
    var copies = false
    /// Guessed from the name of the file. The person can change it.
    var system = GuestSystem.windows { didSet { suggestName() } }
    /// What suits the system, until the person chooses something else.
    var memory: Int { get { ownMemory ?? usualMemory } set { ownMemory = newValue == usualMemory ? nil : newValue } }
    var cores: Int { get { ownCores ?? usualCores } set { ownCores = newValue == usualCores ? nil : newValue } }
    /// Text, because a number field hands its value over only when the person leaves it.
    var size: String { get { ownSize ?? String(system.usualDisk) } set { ownSize = newValue == String(system.usualDisk) ? nil : newValue } }
    /// For a new disk, and for the copy of one that exists.
    var format = DiskFormat.usual
    private var ownMemory: Int?
    private var ownCores: Int?
    private var ownSize: String?
    private var usualMemory: Int { min(SettingKey.usualRAM(for: system), max(2048, SettingKey.ramLimit)) / 1024 }
    private var usualCores: Int { min(SettingKey.usualCPU(for: system), SettingKey.cpuLimit) }
    var fixed = false
    var driverCD: URL?
    /// Without a CD and without a system on the disk there is nothing to start.
    var canStart: Bool { iso != nil || disk == .existing }
    var startsNow: Bool { get { canStart && (startChoice ?? true) } set { startChoice = newValue } }

    private(set) var spot: Spot?
    private(set) var isoFacts: Medium?
    private(set) var imageFacts: Medium?
    private(set) var progress: Double?
    private(set) var stopping = false
    var problem: String?
    private var startChoice: Bool?
    private var work: Task<Result<VM, Error>, Never>?
    @ObservationIgnored private var suggested = ""

    var working: Bool { work != nil }
    /// The switch for the hardware checks only means something for Windows Setup on a new disk.
    var canSkipChecks: Bool { iso != nil && disk == .new && system == .windows }
    var gigabytes: Int? { Int(size.trimmingCharacters(in: .whitespaces)) }
    var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(file: URL? = nil) {
        suggestName()
        if let file { take(file) }
    }

    /// A file that was dropped or chosen goes where it belongs.
    func take(_ file: URL) {
        problem = nil
        if file.pathExtension.lowercased() == "iso" {
            if file.lastPathComponent.lowercased().hasPrefix("vmware-tools") { driverCD = file } else { iso = file }
        } else if DiskFormat(file: file) != nil {
            disk = .existing
            image = file
        } else {
            problem = "WVM cannot use \(file.lastPathComponent). It takes an ISO, or a disk: .vhd, .vhdx, .vmdk, .vdi, .qcow2 or .img."
        }
    }

    // MARK: System and name

    /// The file that the system comes from.
    private var source: URL? { disk == .existing ? image ?? iso : iso }
    private func learnFromFile() {
        if let found = source.flatMap(GuestSystem.guess)?.system { system = found }
        suggestName()
    }
    private func suggestName() {
        let new = Self.name(for: source, system)
        if name.isEmpty || name == suggested { name = new }
        suggested = new
    }
    private static func name(for file: URL?, _ system: GuestSystem) -> String {
        guard let file else { return system == .linux ? "Linux" : "Windows 11" }
        if file.pathExtension.lowercased() == "iso", let name = GuestSystem.guess(from: file)?.name { return name }
        return file.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ":", with: "-")
    }

    // MARK: What the Mac says

    struct Question: Equatable { let folder: URL, name: String }
    func question(in home: Home) -> Question { Question(folder: place ?? home.folder, name: cleanName) }

    func lookAtSpot(in home: Home) async {
        let question = question(in: home)
        let seen = await Task.detached { Spot(question.folder, name: question.name, home: home) }.value
        guard question == self.question(in: home) else { return }
        spot = seen
        if seen.isTaken, name == suggested, let next = seen.nextFree { suggested = next; name = next }
    }
    func lookAtISO(in home: Home) async {
        guard let iso, isoFacts?.file != iso else { return }
        let seen = await Task.detached { Medium(iso, isISO: true, home: home) }.value
        if iso == self.iso { isoFacts = seen }
    }
    func lookAtImage(in home: Home) async {
        guard let image, imageFacts?.file != image else { return }
        let seen = await Task.detached { Medium(image, isISO: false, home: home) }.value
        if image == self.image { imageFacts = seen }
    }

    // MARK: Notes

    var isReady: Bool {
        guard spot != nil, iso == nil || isoFacts?.file == iso, disk != .existing || image == nil || imageFacts?.file == image else { return false } // still looking
        return !Field.allCases.flatMap(notes).contains { $0.level == .missing || $0.level == .wrong }
    }

    func notes(_ field: Field) -> [Note] {
        switch field {
        case .name: nameNotes
        case .folder: folderNotes
        case .iso: isoNotes
        case .image: disk == .existing ? imageNotes : []
        case .copy: disk == .existing ? copyNotes : []
        case .size: disk == .new ? sizeNotes : []
        case .format: disk == .new || disk == .existing && copies ? formatNotes : []
        }
    }

    private var nameNotes: [Note] {
        let name = cleanName
        if name.isEmpty { return [.init(.missing, "The VM needs a name.")] }
        if name.contains(where: { "/:".contains($0) || $0.isNewline }) { return [.init(.wrong, "A name cannot contain / or :")] }
        if name.hasPrefix(".") { return [.init(.wrong, "A name cannot begin with a dot.")] }
        if ["runtime", "shared"].contains(name.lowercased()) { return [.init(.wrong, "WVM uses the name \(name) itself. Choose another one.")] }
        if name.utf8.count > 200 { return [.init(.wrong, "This name is too long.")] }
        if let spot, spot.isTaken, spot.name == name { return [.init(.wrong, "This folder has something with the name \(name) already. Choose another name.")] }
        return []
    }

    private var folderNotes: [Note] {
        guard let spot else { return [] }
        if let problem = spot.problem { return [.init(.wrong, problem)] }
        var notes: [Note] = []
        if let free = spot.free {
            let isSaidElsewhere = disk == .existing && copies || disk == .new && takesAll
            if needed > free, !isSaidElsewhere { notes.append(.init(.wrong, "\(spot.drive) has only \(Say.bytes(free)) free. Choose a folder on another drive.")) }
            else { notes.append(.init(.hint, "\(Say.bytes(free)) free on \(spot.drive)")) }
            if disk == .new, !takesAll, needed <= free, free < Int64(system.takes) << 30 { notes.append(.init(.caution, "\(system.name) with its updates takes about \(system.takes) GB. Make space, or choose another drive.")) }
        }
        if spot.isInCloud { notes.append(.init(.caution, "A cloud service copies this folder. The disk of a VM changes all the time and would be sent again and again. Choose another folder.")) }
        if !spot.clones { notes.append(.init(.caution, "This drive is \(spot.kind), not APFS. A clone of the VM is a full copy there: it takes as much space as the disk, and some time.")) }
        return notes
    }

    /// The settings file cannot hold every path.
    private static func canHold(_ file: URL) -> Bool { !file.path.contains { "\"`$\\\n\r".contains($0) } }

    private var isoNotes: [Note] {
        guard let iso else { return disk == .existing ? [] : [.init(.hint, "Optional. Choose the ISO of \(system.name) for Intel and AMD PCs (\(system.edition)) to install it, or put a CD in later.")] }
        guard let isoFacts, isoFacts.file == iso else { return [] }
        guard isoFacts.isReadable else { return [.init(.wrong, "WVM cannot read this file. Is its drive connected?")] }
        guard Self.canHold(iso) else { return [.init(.wrong, "The path of this file has one of the characters \" ` $ \\, which WVM cannot use. Rename the file or its folder.")] }
        switch isoFacts.start {
        case .arm: return [.init(.caution, "This is for Arm. The PC in WVM has an Intel processor and cannot start it. Get the edition for \(system.edition).")]
        case .pc32: return [.init(.caution, "This is for 32-bit PCs, and WVM cannot start it. Get the edition for \(system.edition).")]
        case .nothing where disk != .existing: return [.init(.caution, "The PC in WVM cannot start from this ISO: it has no start program for UEFI. \(system.name) can still read it.")]
        case .pc where disk != .existing && system == .windows: return [.init(.hint, "When the PC asks for it, click in its window and press a key to start from the CD.")]
        default: return []
        }
    }

    private var imageNotes: [Note] {
        guard let image else { return [.init(.missing, "Choose a disk with \(system.name) for Intel and AMD PCs (\(system.edition)), or drop it here: .vhd, .vhdx, .vmdk, .vdi, .qcow2 or .img.")] }
        guard let imageFacts, imageFacts.file == image else { return [] }
        guard imageFacts.isReadable else { return [.init(.wrong, "WVM cannot read this file. Is its drive connected?")] }
        guard copies || Self.canHold(image) else { return [.init(.wrong, "The path of this file has one of the characters \" ` $ \\, which WVM cannot use. Rename the file or its folder, or copy it into the VM.")] }
        var notes: [Note] = []
        if imageFacts.start == .arm { notes.append(.init(.caution, "The name says that this is for Arm. The PC in WVM has an Intel processor and cannot start it.")) }
        if imageFacts.isDamaged { notes.append(.init(.caution, "This disk is marked as damaged. \(system.name) may not start from it.")) }
        return notes
    }

    private var copyNotes: [Note] {
        guard let imageFacts, imageFacts.file == image, imageFacts.isReadable else { return [] }
        if let owner = imageFacts.owner {
            if !copies { return [.init(.wrong, "\(owner) writes to this disk, and that would break the new VM. Copy it into the VM instead.")] }
            if imageFacts.ownerRuns { return [.init(.wrong, "\(owner) is running and uses this disk. Shut it down first.")] }
        }
        guard copies, let spot, let free = spot.free else { return [] }
        // A disk with a fixed size may be mostly empty, and empty parts are not copied: then only the copy itself can tell.
        if needed > free { return [.init(imageFacts.isFixed ? .caution : .wrong, "The copy takes up to \(Say.bytes(needed)), and \(spot.drive) has \(Say.bytes(free)) free.")] }
        return [.init(.hint, "Takes up to \(Say.bytes(needed)) of the \(Say.bytes(free)) that are free on \(spot.drive).")]
    }

    private var sizeNotes: [Note] {
        guard let gigabytes, (system.leastDisk...8192).contains(gigabytes) else { return [.init(.wrong, "The disk must have between \(system.leastDisk) and 8192 GB.")] }
        if format == .vhd || format == .vmdk, gigabytes > 2040 { return [.init(.wrong, "A \(format.rawValue.uppercased()) has at most 2040 GB. Choose a smaller size or VHDX.")] }
        if takesAll, let free = spot?.free, needed > free { return [.init(.wrong, "The disk takes all of its \(gigabytes) GB at once, and \(spot?.drive ?? "the drive") has \(Say.bytes(free)) free.")] }
        if system == .linux { return gigabytes < 25 ? [.init(.hint, "Enough for a server. Linux with a desktop needs 25 GB.")] : [] }
        return gigabytes < 64 ? [.init(.caution, "Windows 11 needs 64 GB.")] : []
    }

    private var formatNotes: [Note] {
        switch format {
        case .vhdx: [.init(.hint, (system == .windows ? "The usual one. " : "") + "Windows and Hyper-V can open the file too, so you can use the disk without WVM.")]
        case .vhd: [.init(.hint, "The older format of Windows, for programs that cannot open a VHDX. It is slower.")]
        case .qcow2: [.init(.hint, (system == .linux ? "The usual one for Linux. " : "") + "Fast and quick to enlarge, but only WVM, QEMU and programs based on it can open the file.")]
        case .vmdk: [.init(.hint, "For a disk that is meant for VMware later.")]
        case .vdi: [.init(.hint, "For a disk that is meant for VirtualBox later.")]
        case .img: [.init(.hint, spot?.sparse == false ? "Every byte of the disk as it is. On this drive (\(spot?.kind ?? "")) it takes all of its space at once." : "Every byte of the disk as it is. Finder shows the full size, also while most of it is empty.")]
        }
    }

    /// Whether the new disk takes its full size at once.
    private var takesAll: Bool { fixed || format == .img && spot?.sparse == false }
    private var needed: Int64 {
        switch disk {
        case .existing where copies: imageFacts?.bytes ?? 0
        case .new where takesAll: Int64(min(max(gigabytes ?? 0, 0), 8192)) << 30
        default: 1 << 30
        }
    }

    // MARK: Create

    func create(in library: Library) {
        guard isReady, !working else { return }
        var changes: [(SettingKey, String)] = []
        let source: Home.Source, new = Home.NewDisk(gigabytes: gigabytes ?? system.usualDisk, format: format, fixed: fixed)
        switch disk {
        case .new: source = iso.map { .setup(iso: $0, disk: new, skipHardwareChecks: skipChecks) } ?? .empty(new)
        case .existing:
            guard let image else { return }
            source = .image(image, copyAs: copies ? format : nil)
        case .none: source = .noDisk
        }
        do {
            changes = [(try .find("SYSTEM"), system.rawValue), (try .find("RAM_MB"), String(memory * 1024)), (try .find("CPU"), String(cores))]
            if let iso { changes.append((try .find("INSTALL_CD"), iso.path)) }
        } catch { return problem = error.words }
        let home = library.home, name = cleanName, place = place, cd = driverCD, starts = startsNow, wanted = changes
        problem = nil
        progress = nil
        stopping = false
        let show: DiskImage.Progress = { part in Task { @MainActor in if self.working { self.progress = max(self.progress ?? 0, min(part, 1)) } } }
        let work = Task.detached { Result {
            try home.create(name: name, in: place, from: source, driverCD: cd, changes: wanted, progress: show)
        } }
        self.work = work
        Task {
            let result = await work.value
            self.work = nil
            switch result {
            case .success(let vm) where work.isCancelled: // it was complete a moment before
                home.remove(vm.folder)
                try? FileManager.default.removeItem(at: vm.folder)
            case .success(let vm):
                library.newVM = nil
                library.reload(selecting: vm.folder.path)
                if starts { library.current?.start(in: library) }
            case .failure(let error): if !work.isCancelled { problem = error.words }
            }
        }
    }

    /// `Home.create` removes what it made so far.
    func stop() {
        stopping = true
        work?.cancel()
    }

    static let isoTypes = [UTType(filenameExtension: "iso")].compactMap { $0 }
    static let diskTypes = (DiskFormat.allCases.map(\.rawValue) + ["raw"]).compactMap { UTType(filenameExtension: $0) }
    static let toolsPage = URL(string: "https://packages.vmware.com/tools/releases/latest/windows/")!
}

// MARK: - Looking at files. Away from the main thread: a drive that sleeps takes its time to answer.

/// The folder for a new VM and its drive.
struct Spot: Sendable {
    let folder: URL, name: String
    private(set) var isTaken = false, nextFree: String?
    private(set) var drive = "the drive", kind = "", free: Int64?
    /// Copies of files take no space (APFS), and empty parts of a file take none.
    private(set) var clones = true, sparse = true
    private(set) var isInCloud = false
    private(set) var problem: String?
    /// A VM that has VMware Tools already; a new VM gets the same ISO.
    private(set) var toolsFrom: String?

    init(_ folder: URL, name: String, home: Home) {
        self.folder = folder
        self.name = name
        let files = FileManager.default, vms = (try? home.vms()) ?? []
        func isThere(_ name: String) -> Bool { files.fileExists(atPath: folder.appendingPathComponent(name).path) }
        if !name.isEmpty, isThere(name) {
            isTaken = true
            nextFree = (2...99).lazy.map { "\(name) \($0)" }.first { !isThere($0) }
        }
        toolsFrom = vms.first { files.fileExists(atPath: $0.driverCD.path) }?.name

        let parts = folder.pathComponents
        if parts.count > 2, parts[1] == "Volumes", !files.fileExists(atPath: "/Volumes/\(parts[2])") { problem = "The drive \(parts[2]) is not connected."; return }
        var near = folder.resolvingSymlinksInPath()
        if let around = vms.first(where: { (near.path + "/").hasPrefix($0.folder.path + "/") }) { problem = "This folder belongs to the VM \(around.name). Choose one outside of it."; return }
        while near.path != "/", !files.fileExists(atPath: near.path) { near.deleteLastPathComponent() } // the usual folder may not exist yet

        if let about = try? near.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeLocalizedFormatDescriptionKey, .volumeIsReadOnlyKey, .volumeSupportsFileCloningKey, .volumeSupportsSparseFilesKey,
                                                          .volumeMaximumFileSizeKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            drive = about.volumeLocalizedName ?? drive
            kind = about.volumeLocalizedFormatDescription ?? "not known"
            clones = about.volumeSupportsFileCloning ?? true
            sparse = about.volumeSupportsSparseFiles ?? true
            // The second number counts what macOS would throw away for us. Only the drive of macOS has it.
            free = max(Int64(about.volumeAvailableCapacity ?? 0), about.volumeAvailableCapacityForImportantUsage ?? 0)
            if about.volumeIsReadOnly == true { problem = "macOS can only read the drive \(drive) (\(kind)). Choose a folder on another drive."; return }
            if let largest = about.volumeMaximumFileSize, largest < 32 << 30 { problem = "\(drive) is \(kind) and takes no file above \(Say.bytes(Int64(largest))). The disk of a VM gets larger. Choose another drive."; return }
        }
        if !files.isWritableFile(atPath: near.path) { problem = "You may not write in this folder. Choose another one."; return }
        isInCloud = Self.isInCloud(near)
    }

    /// iCloud Drive, also when it has the folders Desktop and Documents, and the services that use macOS for it (Dropbox, OneDrive, Google Drive).
    private static func isInCloud(_ folder: URL) -> Bool {
        let library = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library").path
        if ["Mobile Documents", "CloudStorage"].contains(where: { (folder.path + "/").hasPrefix("\(library)/\($0)/") }) { return true }
        var one = folder
        while one.pathComponents.count > 3 { // up to the home folder
            if FileManager.default.isUbiquitousItem(at: one) { return true }
            one.deleteLastPathComponent()
        }
        return false
    }
}

/// An ISO, or a disk that exists.
struct Medium: Sendable {
    /// What a PC finds when it starts from an ISO.
    enum Start: Sendable { case pc, arm, pc32, nothing, unknown }
    let file: URL
    private(set) var isReadable = false
    private(set) var start = Start.unknown
    /// What a copy of a disk takes at most, with the disks it is based on.
    private(set) var bytes: Int64 = 0
    private(set) var isFixed = true, isDamaged = false
    /// The VM that writes to this disk.
    private(set) var owner: String?, ownerRuns = false

    init(_ file: URL, isISO: Bool, home: Home) {
        self.file = file
        isReadable = FileManager.default.isReadableFile(atPath: file.path)
        guard isReadable else { return }
        if isISO { start = Self.start(of: file) }
        if start == .unknown, file.lastPathComponent.contains(#/(?i)arm64|aarch64/#) { start = .arm }
        guard !isISO else { return }
        var next: URL? = file
        for step in 0..<8 {
            guard let one = next else { break }
            let taken = try? one.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize, about = try? DiskImage.read(one, with: home)
            bytes += Int64(taken ?? 0)
            if step == 0, let about { isDamaged = about.isDamaged; isFixed = about.used >= about.size / 10 * 9 }
            next = about?.base.map { URL(fileURLWithPath: $0, relativeTo: one.deletingLastPathComponent()) }
        }
        let path = file.resolvingSymlinksInPath().path
        if let vm = (try? home.vms())?.first(where: { ([$0.disk] + $0.extraDisks).contains { $0.resolvingSymlinksInPath().path == path } }) {
            owner = vm.name
            ownerRuns = vm.isRunning
        }
    }

    /// Reads the start record of the CD (El Torito) and the small FAT image for UEFI that it names. That image holds BOOTX64.EFI
    /// for PCs and BOOTAA64.EFI for Arm. Nothing is mounted, and it reads at most a few MB.
    static func start(of iso: URL) -> Start {
        guard let file = try? FileHandle(forReadingFrom: iso) else { return .unknown }
        defer { try? file.close() }
        func read(_ block: Int, _ count: Int) -> [UInt8] {
            guard (try? file.seek(toOffset: UInt64(block) * 2048)) != nil, let data = try? file.read(upToCount: count) else { return [] }
            return [UInt8](data)
        }
        func number(_ bytes: [UInt8], _ at: Int, _ count: Int) -> Int { (0..<count).reduce(0) { $0 | Int(bytes[at + $1]) << (8 * $1) } }

        let first = read(16, 6), record = read(17, 2048)
        guard first.count == 6, record.count == 2048, first[1...] == Array("CD001".utf8)[...] else { return .unknown }
        guard record[0] == 0, record[7..<30] == Array("EL TORITO SPECIFICATION".utf8)[...] else { return .nothing }
        let catalog = read(number(record, 0x47, 4), 2048)
        guard catalog.count == 2048, catalog[0] == 1, catalog[30] == 0x55, catalog[31] == 0xaa else { return .unknown }
        var platform = catalog[1], images: [Int] = []
        for at in stride(from: 32, to: 2048, by: 32) {
            switch catalog[at] {
            case 0x90, 0x91: platform = catalog[at + 1] // the entries that follow are for this kind of PC
            case 0x88 where platform == 0xef: images.append(number(catalog, at + 8, 4))
            default: break
            }
        }
        guard !images.isEmpty else { return .nothing }
        var names = Set<String>()
        for block in images {
            let head = read(block, 512)
            guard head.count == 512 else { continue }
            let sectors = number(head, 19, 2) > 0 ? number(head, 19, 2) : number(head, 32, 4), size = number(head, 11, 2) * sectors
            let image = read(block, min(max(size, 1 << 20), 4 << 20))
            for at in stride(from: 0, to: image.count - 31, by: 32) where image[at] == 0x42 && image[at + 1] == 0x4f { // "BO"
                names.insert(String(decoding: image[at..<at + 11], as: UTF8.self))
            }
        }
        return names.contains("BOOTX64 EFI") ? .pc : names.contains("BOOTAA64EFI") ? .arm : names.contains("BOOTIA32EFI") ? .pc32 : .unknown
    }
}

// MARK: - The sheet

struct NewVMSheet: View {
    @Bindable var new: NewVM
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var showsHardware = false
    @State private var showsFormat = false
    @State private var showsMore = false
    @State private var content: CGFloat = 480

    private var place: URL { new.place ?? library.home.folder }
    private var result: String { Say.path(place.appendingPathComponent(new.cleanName).path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("New VM").font(.system(size: 20, weight: .semibold)).padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 6)
            Form {
                Section { nameRow; folderRow }
                Section { systemRow; isoRow }
                Section { diskRows }
                Section { hardwareRows }
                Section { toolsRow; moreRows }
            }
            .formStyle(.grouped).scrollContentBackground(.hidden).disabled(new.working)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { content = $1 }
            .frame(height: min(content, new.problem == nil ? 536 : 490))
            Divider()
            footer.padding(.horizontal, 24).padding(.vertical, 16)
        }
        .frame(width: 620)
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first, !new.working else { return false }
            new.take(file)
            return true
        }
        .task(id: new.question(in: library.home)) { await new.lookAtSpot(in: library.home) }
        .task(id: new.iso) { await new.lookAtISO(in: library.home) }
        .task(id: new.image) { await new.lookAtImage(in: library.home) }
        .interactiveDismissDisabled(new.working)
    }

    // MARK: Rows

    private var nameRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Name", text: $new.name, prompt: Text("Required"))
            Notes(new.notes(.name))
        }
    }

    private var folderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileRow("Folder", path: place.path, isFolder: true) {
                let panel = NSOpenPanel()
                panel.message = "The VM gets a folder of its own in the folder that you choose."
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.canCreateDirectories = true
                panel.directoryURL = place
                panel.prompt = "Use This Folder"
                if panel.runModal() == .OK, let folder = panel.url { new.place = folder.path == library.home.folder.path ? nil : folder }
            }
            if !new.notes(.name).contains(where: { $0.level == .missing || $0.level == .wrong && new.spot?.isTaken != true }) {
                Text("The VM will be in \(result)").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true).help(result)
            }
            Notes(new.notes(.folder))
        }
    }

    private var systemRow: some View {
        LabeledContent("System") { // a Picker with its own label puts the choices on the left
            Picker("System", selection: $new.system) { ForEach(GuestSystem.allCases, id: \.self) { Text($0.name).tag($0) } }
                .pickerStyle(.radioGroup).horizontalRadioGroupLayout().labelsHidden()
        }
    }

    private var isoRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileRow("CD (ISO)", path: new.iso?.path, clear: { new.iso = nil }) { choose("Choose an ISO for the CD drive of the VM.", NewVM.isoTypes) { new.iso = $0 } }
            Notes(new.notes(.iso))
        }
    }

    @ViewBuilder private var diskRows: some View {
        Picker("Disk", selection: $new.disk) {
            Text("New disk").tag(NewVM.DiskChoice.new)
            Text("A disk that exists").tag(NewVM.DiskChoice.existing)
            Text("No disk").tag(NewVM.DiskChoice.none)
        }
        .pickerStyle(.radioGroup)
        switch new.disk {
        case .new: newDiskRows
        case .existing: existingDiskRows
        case .none: EmptyView()
        }
    }

    @ViewBuilder private var existingDiskRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            FileRow("File", path: new.image?.path) { choose("Choose a disk with \(new.system.name) for Intel and AMD PCs (\(new.system.edition)).", NewVM.diskTypes) { new.image = $0 } }
            Notes(new.notes(.image))
        }
        VStack(alignment: .leading, spacing: 6) {
            Picker("Use it", selection: $new.copies) {
                Text("Read the file, never change it").tag(false)
                Text("Copy it into the VM").tag(true)
            }
            .pickerStyle(.radioGroup)
            Text(new.copies ? "The VM gets one disk with all of \(new.system.name) and does not need the file afterwards. The copy takes some minutes."
                : "Ready at once. What \(new.system.name) changes goes to a new disk in the VM. The VM needs the file at every start, so leave it where it is and keep its drive connected.")
                .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Notes(new.notes(.copy))
        }
        if new.copies {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Format of the copy", selection: $new.format) { ForEach(DiskFormat.choices, id: \.self) { Text($0.title).tag($0) } }
                Notes(new.notes(.format))
            }
        }
    }

    @ViewBuilder private var newDiskRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Size") {
                HStack(spacing: 6) {
                    TextField("Size of the disk in GB", text: $new.size).labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).monospacedDigit().frame(width: 72)
                    Text("GB")
                    Stepper("Size of the disk", value: Binding(get: { new.gigabytes ?? new.system.usualDisk }, set: { new.size = String($0) }), in: new.system.leastDisk...8192, step: new.system.leastDisk).labelsHidden()
                }
            }
            Notes(new.notes(.size))
        }
        FoldRow("Disk file", "\(new.format == .img ? "Raw image" : new.format.rawValue.uppercased()), \(new.fixed ? "takes all of its space now" : "grows as \(new.system.name) writes")", isOpen: $showsFormat)
        if showsFormat {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Format", selection: $new.format) { ForEach(DiskFormat.choices, id: \.self) { Text($0.title).tag($0) } }
                Notes(new.notes(.format))
            }
            Toggle(isOn: $new.fixed) {
                Text("Take all of the space now")
                Text("The drive cannot run out of space for this disk later. Creating it can take minutes.")
            }
        }
    }

    @ViewBuilder private var hardwareRows: some View {
        FoldRow("Hardware", "\(new.memory) GB of memory, \(new.cores) processor \(new.cores == 1 ? "core" : "cores")", isOpen: $showsHardware)
        if showsHardware {
            SliderRow("Memory", value: $new.memory, in: 2...max(3, SettingKey.ramLimit / 1024), unit: "GB",
                      about: "This Mac has \(ProcessInfo.processInfo.physicalMemory >> 30) GB. WVM itself takes about 2.5 GB more.")
            SliderRow("Processor cores", value: $new.cores, in: 1...max(2, SettingKey.cpuLimit), unit: "",
                      about: MacChip.this.efficient > 0 ? "This Mac has \(MacChip.this.fast) fast cores and \(MacChip.this.efficient) that save power." : "This Mac has \(MacChip.this.fast) cores.")
        }
    }

    private var toolsRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if new.system == .linux { linuxTools } else { windowsTools }
        }
    }
    @ViewBuilder private var linuxTools: some View {
        Text("Tools for Linux")
        Text("With a desktop, for the screen size, clipboard and the shared folder. Type in Linux:\n\(GuestSystem.toolsCommand)")
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
    @ViewBuilder private var windowsTools: some View {
        FileRow("VMware Tools", path: new.driverCD?.path, none: new.spot?.toolsFrom.map { "The ISO of \($0)" } ?? "None", clear: { new.driverCD = nil }) {
            choose("Choose the ISO of VMware Tools for Windows.", NewVM.isoTypes) { new.driverCD = $0 }
        }
        Text("For graphics, clipboard and the shared folder. [Free download](\(NewVM.toolsPage.absoluteString)): VMware-tools-windows (.iso).")
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var moreRows: some View {
        if new.canSkipChecks {
            FoldRow("Advanced", new.skipChecks ? "Skips the hardware checks of Windows 11" : "Windows 11 checks the hardware", isOpen: $showsMore)
            if showsMore {
                Toggle(isOn: $new.skipChecks) {
                    Text("Skip the hardware checks of Windows 11")
                    Text("Windows 11 Setup stops on a PC without a TPM chip and Secure Boot. Both are off in a new VM; turn them on in its settings, under System. Microsoft does not support Windows 11 without them.")
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem = new.problem {
                Text(problem).font(.system(size: 13)).foregroundStyle(.red).lineLimit(5).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).help(problem)
            }
            HStack(spacing: 12) {
                if new.working { ProgressRow(text: doing, part: new.stopping ? nil : new.progress) }
                else if new.canStart { Toggle("Start it now", isOn: Binding(get: { new.startsNow }, set: { new.startsNow = $0 })).toggleStyle(.checkbox) }
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { if new.working { new.stop() } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(new.stopping && new.working)
                Button("Create") { new.create(in: library) }.keyboardShortcut(.defaultAction).disabled(!new.isReady || new.working)
            }
        }
    }
    private var doing: String {
        new.stopping ? "Removing what was made" : new.disk == .existing && new.copies ? "Copying the disk into the VM" : new.disk == .new && new.fixed ? "Taking the space for the disk" : "Creating the VM"
    }

    private func choose(_ text: String, _ types: [UTType], then: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.message = text
        panel.allowedContentTypes = types
        if panel.runModal() == .OK, let file = panel.url { then(file) }
    }
}

/// What is missing or wrong with a field, or what it means.
private struct Notes: View {
    let notes: [NewVM.Note]
    init(_ notes: [NewVM.Note]) { self.notes = notes }
    var body: some View {
        ForEach(notes) { note in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if note.level == .caution { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Warning") }
                if note.level == .wrong { Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("Problem") }
                Text(note.text).foregroundStyle(note.level == .wrong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 12)).monospacedDigit().accessibilityElement(children: .combine)
        }
    }
}

/// A file or folder and the button that chooses it.
private struct FileRow: View {
    let title: String, path: String?, isFolder: Bool, none: String, clear: (() -> Void)?, choose: () -> Void
    init(_ title: String, path: String?, isFolder: Bool = false, none: String = "None", clear: (() -> Void)? = nil, choose: @escaping () -> Void) {
        self.title = title; self.path = path; self.isFolder = isFolder; self.none = none; self.clear = clear; self.choose = choose
    }
    var body: some View {
        HStack { // LabeledContent would put a long name below the title
            Text(title).fixedSize()
            Spacer(minLength: 12)
            Text(path.map(shown) ?? none).lineLimit(1).truncationMode(.middle).foregroundStyle(path == nil ? .secondary : .primary).help(path ?? "")
            if path != nil, let clear { Button("Remove", action: clear).accessibilityLabel("Remove \(title)") }
            Button("Choose…", action: choose).accessibilityLabel("Choose \(title)")
        }
    }
    private func shown(_ path: String) -> String { isFolder ? Say.path(path) : (path as NSString).lastPathComponent }
}

/// A line with the values that hides the rows below it.
private struct FoldRow: View {
    let title: String, values: String
    @Binding var isOpen: Bool
    init(_ title: String, _ values: String, isOpen: Binding<Bool>) { self.title = title; self.values = values; _isOpen = isOpen }
    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(values).monospacedDigit().lineLimit(1).truncationMode(.tail)
                Button(isOpen ? "Done" : "Change…") { isOpen.toggle() }.accessibilityLabel(isOpen ? "Hide \(title)" : "Change \(title)")
            }
        }
    }
}

private struct SliderRow: View {
    let title: String, range: ClosedRange<Int>, unit: String, about: String
    @Binding var value: Int
    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, unit: String, about: String) { self.title = title; _value = value; self.range = range; self.unit = unit; self.about = about }
    var body: some View {
        LabeledContent {
            HStack {
                // Without steps, or macOS draws a mark for each of them.
                Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }), in: Double(range.lowerBound)...Double(range.upperBound)) { Text(title) }.labelsHidden().frame(width: 180)
                Text(unit.isEmpty ? "\(value)" : "\(value) \(unit)").monospacedDigit().frame(width: 52, alignment: .trailing)
                Stepper(title, value: $value, in: range).labelsHidden()
            }
        } label: {
            Text(title)
            Text(about)
        }
    }
}

private struct ProgressRow: View {
    let text: String, part: Double?
    var body: some View {
        HStack(spacing: 10) {
            if let part {
                ProgressView(value: part).frame(width: 130)
                Text("\(text), \(Int(part * 100)) %").monospacedDigit()
            } else {
                ProgressView().controlSize(.small)
                Text(text)
            }
        }
        .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).accessibilityElement(children: .combine)
    }
}
