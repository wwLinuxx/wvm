import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WVMKit

// MARK: Work on disks

/// Work on disks that takes minutes. It lives as long as the app, so closing a window or a sheet does not stop it.
@MainActor @Observable final class DiskJobs {
    static let shared = DiskJobs()

    @MainActor @Observable final class Job: Identifiable {
        enum State: Equatable { case running, done, cancelled, failed(String) }
        let title: String, files: [URL]
        fileprivate(set) var state = State.running
        /// Nil until the first number comes.
        fileprivate(set) var progress: Double?
        fileprivate(set) var isStopping = false
        /// A sheet shows how it goes. Otherwise an error comes as an alert.
        var isWatched = false
        @ObservationIgnored fileprivate var stop: () -> Void = {}
        fileprivate init(_ title: String, _ files: [URL], isWatched: Bool) { self.title = title; self.files = files; self.isWatched = isWatched }
        /// The work ends a moment later, after it has cleaned up.
        func cancel() { isStopping = true; stop() }
    }
    struct Note: Identifiable {
        let id = UUID()
        let file: URL, text: String
    }

    private(set) var running: [Job] = []
    /// What the last jobs did, until the person closes the line.
    private(set) var notes: [Note] = []
    /// Counts the jobs that ended, so that the list knows when to read the disks again.
    private(set) var ended = 0

    /// Compares the paths only: views ask this all the time, and a drive that sleeps would hold them up.
    func job(on file: URL) -> Job? { running.first { $0.files.contains { $0.path == file.path } } }
    /// Work on a disk that this VM writes to. It must not start before that ends.
    func job(of vm: VM) -> Job? { ([vm.disk] + vm.extraDisks).lazy.compactMap { self.job(on: $0) }.first }

    /// Nil: one of the files is being worked on already.
    @discardableResult
    func start<Value: Sendable>(_ title: String, on files: [URL], isWatched: Bool = false, work: @escaping @Sendable (@escaping DiskImage.Progress) throws -> Value,
                                then: @escaping @MainActor (Value) -> Void) -> Job? {
        guard !files.contains(where: { file in running.contains { $0.files.contains { $0.isSame(as: file) } } }) else { return nil }
        let job = Job(title, files, isWatched: isWatched)
        running.append(job)
        notes.removeAll { note in files.contains { $0.path == note.file.path } }
        let awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: title) // the Mac does not fall asleep meanwhile
        let worker = Task.detached { try work { value in DispatchQueue.main.async { job.progress = min(max(value, 0), 1) } } }
        job.stop = { worker.cancel() }
        Task {
            let result = await worker.result
            ProcessInfo.processInfo.endActivity(awake)
            running.removeAll { $0 === job }
            switch result {
            case .success(let value):
                job.state = .done
                then(value)
            case .failure(let error) where error is CancellationError: job.state = .cancelled
            case .failure(let error):
                job.state = .failed(error.words)
                if !job.isWatched { Self.tell("\(title) did not work", error.words) }
            }
            ended += 1
        }
        return job
    }

    func note(_ text: String, on file: URL) {
        notes.removeAll { $0.file.path == file.path }
        notes.append(Note(file: file, text: text))
    }
    func close(_ note: Note) { notes.removeAll { $0.id == note.id } }

    /// An alert that needs no window of ours, because the window may be closed when the work ends.
    static func tell(_ title: String, _ text: String) {
        // From the run loop and not from a task: a task that waits here would stop all others on the main thread.
        RunLoop.main.perform(inModes: [.common]) {
            MainActor.assumeIsolated {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = text
                alert.runModal()
            }
        }
    }

    /// For applicationShouldTerminate: asks before work is lost.
    func mayQuit() -> NSApplication.TerminateReply {
        guard !running.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Stop the work on your disks?"
        alert.informativeText = running.map(\.title).joined(separator: "\n") + "\n\nIf you quit now, this work stops and the disks stay as they were."
        alert.addButton(withTitle: "Keep Working")
        alert.addButton(withTitle: "Stop and Quit")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        guard !running.isEmpty else { return .terminateNow }
        running.forEach { $0.cancel() }
        Task {
            for _ in 0..<150 where !running.isEmpty { try? await Task.sleep(for: .milliseconds(100)) } // a drive that does not answer must not hold the app
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

// MARK: The list

/// A disk, and the VMs that need it.
struct DiskRow: Identifiable, Sendable {
    let disk: DiskImage
    /// The VMs that write to it, and those that only read it as their base image.
    var owners: [VM] = [], readers: [VM] = []
    var isBase = false
    /// The owner starts from this disk.
    var isMain = false

    var id: String { disk.id }
    var name: String { disk.file.lastPathComponent }
    var folder: String { Say.path(disk.file.deletingLastPathComponent().path) }
    var users: String { Self.names(owners + readers) }
    var format: String { disk.format.rawValue.uppercased() }
    var size: Int64 { disk.size }
    var used: Int64 { disk.used }
    static func names(_ vms: [VM]) -> String { vms.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en"))) }

    func fits(_ text: String) -> Bool { text.isEmpty || [name, folder, users, format].contains { $0.localizedStandardContains(text) } }

    enum Action: CaseIterable { case grow, convert, compact, check, attach, detach, trash }

    /// Why this cannot be done now. Nil: it can.
    func obstacle(to action: Action, isBusy: Bool, isOn: (VM) -> Bool) -> String? {
        if isBusy { return "WVM is working on this disk now." }
        if let vm = owners.first(where: isOn) { return "\(vm.name) is running and writes to this disk. Shut it down first." }
        if action == .detach {
            if owners.isEmpty { return "The disk is not attached to a VM." }
            return isMain ? "\(Self.names(owners)) starts from this disk, so it stays with the VM." : nil
        }
        if isBase, action != .convert, action != .check {
            return readers.isEmpty ? "Another disk is based on this one, so WVM only reads it." : "This is the base image of \(Self.names(readers)). WVM only reads it."
        }
        switch action {
        case .grow where disk.isUnreadable, .compact where disk.isUnreadable, .convert where disk.isUnreadable: return "WVM cannot read this file. Check says why."
        case .grow where disk.isDamaged, .compact where disk.isDamaged: return "The disk is damaged. Check says what is wrong."
        case .compact where disk.isFixed: return "The disk has a fixed size, so its file always takes all of its space."
        case .grow where disk.gigabytes >= disk.format.limit: return "The disk has the largest size already."
        case .attach where !owners.isEmpty: return "The disk belongs to \(Self.names(owners)) already."
        case .trash where !owners.isEmpty: return isMain ? "\(Self.names(owners)) starts from this disk." : "\(Self.names(owners)) uses this disk. Detach it first."
        default: return nil
        }
    }

    /// One sentence for the line below the table.
    func about(isOn: (VM) -> Bool) -> String {
        if let vm = owners.first(where: isOn) { return "\(vm.name) is running, so the disk cannot be changed now. Shut it down first." }
        if disk.isUnreadable { return "WVM cannot read this file. Check says why." }
        if disk.isDamaged { return "The disk is damaged. Check says what is wrong." }
        if isBase { return readers.isEmpty ? "Another disk is based on this one. WVM only reads it." : "Base image of \(Self.names(readers)). WVM only reads it and never changes it." }
        if isMain { return "\(Self.names(owners)) starts from this disk." }
        return owners.isEmpty ? "No VM uses this disk." : "One more disk of \(Self.names(owners))."
    }
}

@MainActor @Observable final class DiskList {
    struct Found: Sendable {
        var rows: [DiskRow] = [], running: Set<String> = []
        /// All VMs, and whether one more disk fits in.
        var vms: [(vm: VM, hasRoom: Bool)] = []
    }
    private(set) var found: Found?
    private(set) var problem: String?
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private let source: @Sendable (Home, [String]) throws -> Found
    init(source: @escaping @Sendable (Home, [String]) throws -> Found = { try DiskList.read($0, elsewhere: $1) }) { self.source = source }

    func refresh(_ home: Home) async {
        asked += 1
        let mine = asked, source = source, more = Self.elsewhere
        let result = await Task.detached { Result { try source(home, more) } }.value
        guard mine == asked else { return } // a newer answer is on its way
        switch result {
        case .success(let new): found = new; problem = nil
        case .failure(let error): problem = error.localizedDescription
        }
    }

    /// A disk that no VM uses, in a folder where WVM does not look by itself, stays in the list, too.
    func add(_ file: URL, _ home: Home) async {
        await refresh(home)
        guard let found, !found.rows.contains(where: { $0.disk.file.isSame(as: file) }), !Self.elsewhere.contains(file.path) else { return }
        Self.elsewhere.append(file.path)
        await refresh(home)
    }

    static func forget(_ file: URL) { if elsewhere.contains(file.path) { elsewhere.removeAll { $0 == file.path } } }

    private static var elsewhere: [String] {
        get { UserDefaults.standard.stringArray(forKey: "disks") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "disks") }
    }

    /// Takes a moment: every file is opened, and a drive may have to wake up.
    nonisolated static func read(_ home: Home, elsewhere: [String]) throws -> Found {
        var disks = try home.disks()
        for file in elsewhere.map({ URL(fileURLWithPath: $0) }) where FileManager.default.fileExists(atPath: file.path) && !disks.contains(where: { $0.file.isSame(as: file) }) {
            if let disk = try? DiskImage.read(file, with: home) { disks.append(disk) }
        }
        let vms = try home.vms(), bases = disks.compactMap(\.base).map { URL(fileURLWithPath: $0) }
        let rows = try disks.map { disk in
            var row = DiskRow(disk: disk)
            for vm in try home.users(of: disk.file) {
                let starts = vm.disk.isSame(as: disk.file)
                if starts { row.isMain = true }
                if starts || vm.extraDisks.contains(where: { $0.isSame(as: disk.file) }) { row.owners.append(vm) } else { row.readers.append(vm) }
            }
            row.isBase = !row.readers.isEmpty || bases.contains { $0.isSame(as: disk.file) }
            return row
        }
        return Found(rows: rows, running: Set(vms.filter(\.isRunning).map(\.folder.path)), vms: vms.map { ($0, $0.extraDisks.count < 4) })
    }
}

/// The window "Disks": every disk file that WVM knows, and what can be done with it.
struct DisksWindow: View {
    @State var list = DiskList()
    @State var selected: DiskRow.ID?
    @Environment(Library.self) private var library
    @Environment(\.controlActiveState) private var windowState
    @State private var order = [KeyPathComparator(\DiskRow.name, comparator: .localizedStandard)]
    @State private var search = ""
    @State private var sheet: Sheet?
    @State private var toTrash: DiskRow?
    private let jobs = DiskJobs.shared

    private enum Sheet: Identifiable {
        case new, grow(DiskRow), convert(DiskRow)
        var id: String { switch self { case .new: "new"; case .grow(let row): "grow \(row.id)"; case .convert(let row): "convert \(row.id)" } }
    }

    private var rows: [DiskRow] { (list.found?.rows ?? []).filter { $0.fits(search) }.sorted(using: order) }
    private var row: DiskRow? { rows.first { $0.id == selected } }
    private func isOn(_ vm: VM) -> Bool { library.machines.first { $0.id == vm.folder.path }.map { $0.state != .off } ?? list.found?.running.contains(vm.folder.path) ?? false }

    var body: some View {
        VStack(spacing: 0) {
            if let found = list.found, !found.rows.isEmpty {
                table
                Divider()
                JobLines(jobs: jobs)
                footer
            } else {
                empty.frame(maxWidth: .infinity, maxHeight: .infinity)
                JobLines(jobs: jobs)
            }
        }
        .frame(minWidth: 860, minHeight: 420)
        .navigationTitle("Disks")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { sheet = .new } label: { Label("New Disk…", systemImage: "plus").labelStyle(.titleAndIcon) }.help("Create an empty disk")
            }
        }
        .searchable(text: $search, prompt: "Name, VM or format")
        .task(id: library.home.folder) { await list.refresh(library.home) }
        .onChange(of: windowState) { _, now in if now == .key { refresh() } }
        .onChange(of: jobs.ended) { refresh() }
        .onChange(of: library.machines.map { "\($0.id) \($0.state != .off)" }) { refresh() }
        .sheet(item: $sheet) { which in
            switch which {
            case .new: NewDiskSheet(folder: library.home.folder, home: library.home, created: show)
            case .grow(let row): GrowDiskSheet(disk: row.disk, home: library.home, done: refresh)
            case .convert(let row): ConvertDiskSheet(row: row, home: library.home, created: show)
            }
        }
        .confirmationDialog("Move \(toTrash?.name ?? "") to the Trash?", isPresented: Binding(get: { toTrash != nil }, set: { if !$0 { toTrash = nil } }), presenting: toTrash) { row in
            Button("Move to Trash", role: .destructive) { throwAway(row) }
        } message: { row in Text("Everything on this disk goes with it (\(Say.bytes(row.used))). You can put it back until you empty the Trash.") }
    }

    private func refresh() { Task { await list.refresh(library.home) } }
    private func show(_ file: URL) {
        Task {
            await list.add(file, library.home)
            if let new = list.found?.rows.first(where: { $0.disk.file.isSame(as: file) }) { search = ""; selected = new.id }
        }
    }

    // MARK: Table

    private var table: some View {
        Table(rows, selection: $selected, sortOrder: $order) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                TwoLines(row.name, row.folder, symbol: row.disk.isDamaged ? "exclamationmark.triangle" : row.isBase ? "lock" : "internaldrive", color: row.disk.isDamaged ? .orange : .secondary)
                    .help(row.disk.file.path).accessibilityLabel(row.disk.isUnreadable ? "\(row.name), cannot be read" : row.disk.isDamaged ? "\(row.name), damaged" : row.name)
            }.width(min: 200, ideal: 290)
            TableColumn("Used by", value: \.users, comparator: .localizedStandard) { row in
                TwoLines(row.users.isEmpty ? row.isBase ? "Another disk" : "No VM" : row.users, row.isBase ? "Base image, only read" : row.owners.contains(where: isOn) ? "Running" : nil, isFaint: row.users.isEmpty)
                    .help(row.about(isOn: isOn))
            }.width(min: 130, ideal: 176)
            TableColumn("Format", value: \.format) { Text($0.format).help($0.disk.format.title) }.width(min: 56, ideal: 64)
            TableColumn("Size in the VM", value: \.size) { Text($0.size > 0 ? Say.bytes($0.size) : "Unknown").monospacedDigit() }.width(min: 108, ideal: 112).alignment(.trailing)
            TableColumn("Size on the Mac", value: \.used) { Text(Say.bytes($0.used)).monospacedDigit() }.width(min: 104, ideal: 108).alignment(.trailing)
        }
        .contextMenu(forSelectionType: DiskRow.ID.self) { ids in
            if let row = rows.first(where: { ids.contains($0.id) }) {
                actions(for: row)
                Divider()
                Button("Show in Finder") { reveal(row) }
                button("Move to Trash…", .trash, row, help: "") { toTrash = row }
            } else { Button("New Disk…") { sheet = .new } }
        } primaryAction: { ids in if let row = rows.first(where: { ids.contains($0.id) }) { reveal(row) } }
        .onDeleteCommand { if let row, obstacle(.trash, row) == nil { toTrash = row } }
        .overlay { if rows.isEmpty { Text("No disk fits \u{201C}\(search)\u{201D}.").foregroundStyle(.secondary) } }
    }

    private var empty: some View {
        VStack(spacing: 14) {
            if let problem = list.problem {
                Text("WVM cannot read the disks. \(problem)").foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled).frame(maxWidth: 440)
                Button("Try Again") { refresh() }
            } else if list.found == nil { ProgressView("Reading the disks") } else {
                Text("There are no disks yet: a new VM brings its own, or you create one here.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("New Disk…") { sheet = .new }.controlSize(.large)
            }
        }
        .padding(30)
    }

    // MARK: Actions

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let problem = list.problem { Text("This list may be old. \(problem)").foregroundStyle(.red).lineLimit(2) } else if let row {
                    let about = jobs.job(on: row.disk.file) == nil ? row.about(isOn: isOn) : "WVM is working on this disk now."
                    Text(about).lineLimit(1).truncationMode(.middle).help(about)
                    Text(Say.path(row.disk.file.path) + (row.disk.base.map { ", based on \(($0 as NSString).lastPathComponent)" } ?? "")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                } else {
                    Text("\(rows.count) \(rows.count == 1 ? "disk takes" : "disks take") \(Say.bytes(rows.reduce(0) { $0 + $1.used })) on the Mac.").monospacedDigit()
                    Text("Choose a disk to work with it.").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
            HStack(spacing: 8) {
                actions(for: row)
                Spacer(minLength: 12)
                Button("Show in Finder") { if let row { reveal(row) } }.disabled(row == nil)
                button("Move to Trash…", .trash, row, help: "The file goes to the Trash.") { toTrash = row }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    @ViewBuilder private func actions(for row: DiskRow?) -> some View {
        button("Make Larger…", .grow, row, help: "Give the VM more space on this disk.") { if let row { sheet = .grow(row) } }
        button("Convert…", .convert, row, help: "Make a copy in another format. This disk stays as it is.") { if let row { sheet = .convert(row) } }
        button("Compact", .compact, row, help: "Make the file smaller where the disk is empty. Files that were deleted in the VM leave their data behind. In Windows, SDelete -z from Microsoft clears it first.") { if let row { compact(row) } }
        button("Check", .check, row, help: "Look for damage. Nothing is changed.") { if let row { check(row) } }
        if let row, !row.owners.isEmpty, !row.isMain {
            button("Detach", .detach, row, help: "Take the disk out of \(row.users). The file stays.") { detach(row) }
        } else {
            let off = (list.found?.vms ?? []).filter { !isOn($0.vm) }
            let reason = obstacle(.attach, row) ?? (off.isEmpty ? list.found?.vms.isEmpty == false ? "All VMs are running. Shut one down first." : "There is no VM yet." : nil)
            Menu("Attach to VM") {
                ForEach(off, id: \.vm.folder.path) { choice in
                    Button(choice.hasRoom ? choice.vm.name : "\(choice.vm.name) (has five disks already)") { if let row { attach(row, to: choice.vm) } }.disabled(!choice.hasRoom)
                }
            }
            .fixedSize().disabled(reason != nil).help(reason ?? "Give the disk to a VM that is off.")
        }
    }

    private func obstacle(_ action: DiskRow.Action, _ row: DiskRow?) -> String? {
        guard let row else { return "Choose a disk first." }
        return row.obstacle(to: action, isBusy: jobs.job(on: row.disk.file) != nil, isOn: isOn)
    }
    private func button(_ title: String, _ action: DiskRow.Action, _ row: DiskRow?, help: String, run: @escaping () -> Void) -> some View {
        let reason = obstacle(action, row)
        return Button(title, action: run).disabled(reason != nil).help(reason ?? help)
    }

    private func reveal(_ row: DiskRow) { NSWorkspace.shared.activateFileViewerSelecting([row.disk.file]) }

    private func compact(_ row: DiskRow) {
        let disk = row.disk, home = library.home
        jobs.start("Compacting \(row.disk.label)", on: [disk.file]) { progress in
            try disk.compact(with: home, progress: progress)
            return try DiskImage.read(disk.file, with: home).used
        } then: { used in
            jobs.note(disk.used - used > 1 << 20 ? "\(row.disk.label) takes \(Say.bytes(used)) now, \(Say.bytes(disk.used - used)) less than before." : "\(row.disk.label) was as small as it can be.", on: disk.file)
        }
    }

    private func check(_ row: DiskRow) {
        let disk = row.disk, home = library.home
        jobs.start("Checking \(row.disk.label)", on: [disk.file]) { _ in try disk.damage(with: home) } then: { damage in
            if let damage { DiskJobs.tell("The check of \(row.disk.label) found a problem", damage) } else { jobs.note("\(row.disk.label) has no damage.", on: disk.file) }
        }
    }

    private func attach(_ row: DiskRow, to vm: VM) {
        let file = row.disk.file, system = vm.system
        change("\(row.disk.label) is not attached") { try vm.attach(file) } then: {
            jobs.note("\(row.disk.label) is attached to \(vm.name). \(system.name) shows it after the next start. If the disk is new, set it up there with \(system == .linux ? "fdisk and mkfs.ext4, or with GParted" : "Disk Management").", on: file)
        }
    }
    private func detach(_ row: DiskRow) {
        let file = row.disk.file, owners = row.owners
        change("\(row.disk.label) is still attached") { for vm in owners { try vm.detach(file) } } then: {
            jobs.note("\(row.disk.label) belongs to no VM now. The file is still there.", on: file)
            show(file)
        }
    }
    private func throwAway(_ row: DiskRow) {
        let file = row.disk.file, home = library.home
        // The list may be some minutes old, so look once more who needs the disk.
        change("\(row.disk.label) is still there") {
            let users = try home.users(of: file)
            guard users.isEmpty else { throw WVMError("\(DiskRow.names(users)) \(users.count == 1 ? "needs" : "need") this disk.") }
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
        } then: { DiskList.forget(file) }
    }
    private func change(_ problem: String, _ work: @escaping @Sendable () throws -> Void, then: @escaping () -> Void = {}) {
        Task {
            let result = await Task.detached { Result { try work() } }.value
            await list.refresh(library.home)
            switch result { case .success: then(); case .failure(let error): DiskJobs.tell(problem, error.words) }
        }
    }
}

/// A name with something smaller below it.
private struct TwoLines: View {
    let first: String, second: String?
    var symbol: String?, color = Color.secondary, isFaint = false
    init(_ first: String, _ second: String?, symbol: String? = nil, color: Color = .secondary, isFaint: Bool = false) {
        self.first = first; self.second = second; self.symbol = symbol; self.color = color; self.isFaint = isFaint
    }
    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).foregroundStyle(color).frame(width: 18).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 1) {
                Text(first).foregroundStyle(isFaint ? .secondary : .primary)
                if let second { Text(second).font(.system(size: 11)).foregroundStyle(.secondary) }
            }
            .lineLimit(1).truncationMode(.middle)
        }
        .frame(minHeight: 34)
    }
}

/// What WVM is doing with disks now, and what came out of it.
private struct JobLines: View {
    let jobs: DiskJobs
    var body: some View {
        if !jobs.running.isEmpty || !jobs.notes.isEmpty {
            ViewThatFits(in: .vertical) {
                lines
                ScrollView { lines }
            }
            .frame(maxHeight: 150).fixedSize(horizontal: false, vertical: jobs.running.count + jobs.notes.count < 5)
            Divider()
        }
    }
    private var lines: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(jobs.running) { job in
                HStack(spacing: 12) {
                    Text(job.isStopping ? "Stopping: \(job.title)" : job.title).lineLimit(1).truncationMode(.middle).help(job.title).frame(maxWidth: .infinity, alignment: .leading)
                    JobProgress(job: job).frame(width: 260)
                    Button("Cancel") { job.cancel() }.controlSize(.small).disabled(job.isStopping).accessibilityLabel("Cancel: \(job.title)")
                }
            }
            ForEach(jobs.notes) { note in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark").foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(note.text).lineLimit(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    Button { jobs.close(note) } label: { Image(systemName: "xmark") }.buttonStyle(.borderless).controlSize(.small).help("Close").accessibilityLabel("Close: \(note.text)")
                }
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 16).padding(.vertical, 10)
    }
}

struct JobProgress: View {
    let job: DiskJobs.Job
    var body: some View {
        HStack(spacing: 8) {
            if let progress = job.progress {
                ProgressView(value: progress).accessibilityLabel(job.title)
                Text("\(Int(progress * 100))%").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing).accessibilityHidden(true)
            } else { ProgressView().accessibilityLabel(job.title) }
        }
        .progressViewStyle(.linear)
    }
}

// MARK: Sheets

/// Where a new disk file goes and what it is, for a new disk and for a converted one.
private struct DiskTarget {
    var name: String, folder: URL, format: DiskFormat, fixed = false
    /// The name that WVM proposed; `number` is what it added to it because the name was taken.
    private var proposed: String, number = 1

    init(name: String, folder: URL, format: DiskFormat) { self.name = name; self.folder = folder; self.format = format; proposed = name }
    private func numbered(_ number: Int) -> String { number == 1 ? proposed : "\(proposed) \(number)" }
    /// "New Disk 2" when there is a "New Disk". A name that the person typed stays.
    mutating func propose(besides place: Place) {
        guard name == numbered(number) else { return }
        number = (1...999).first { !place.names.contains("\(numbered($0)).\(format.rawValue)".lowercased()) } ?? 1
        name = numbered(number)
    }

    /// The name without an ending that says the same as the format.
    private var stem: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), ending = "." + format.rawValue
        return name.lowercased().hasSuffix(ending) ? String(name.dropLast(ending.count)) : name
    }
    var file: URL { folder.appendingPathComponent("\(stem).\(format.rawValue)") }

    /// `gigabytes` is the size in the VM. Nil: a file can be made here.
    func problem(in place: Place?, gigabytes: Int) -> String? {
        let name = file.lastPathComponent
        if stem.isEmpty { return "The disk needs a name." }
        if stem.contains("/") || stem.contains(":") { return "A name cannot contain / or :" }
        if stem.contains(where: { "\"`$\\".contains($0) }) { return "A name cannot contain \", `, $ or \\" }
        if stem.hasPrefix(".") { return "A name cannot begin with a dot." }
        if name.utf8.count > 240 { return "The name is too long." }
        if stem.lowercased() == "disk", folder.lastPathComponent == "disk" { return "The VM in this folder would take the file for its own disk. Choose another name." }
        guard let place else { return nil }
        if place.names.contains(name.lowercased()) { return "\(name) exists already." }
        if fixed, let free = place.free, Int64(gigabytes) << 30 > free { return "The disk needs \(gigabytes) GB, but only \(Say.bytes(free)) are free on \(place.drive)." }
        return nil
    }
}

/// What a folder says about itself. Read away from the main thread, because a drive may be asleep.
private struct Place: Sendable {
    let names: Set<String>, drive: String, free: Int64?
    init(_ folder: URL) {
        names = Set(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).map { $0.lowercased() })
        var there = folder // a folder that WVM will create is on the drive of the one above it
        while !FileManager.default.fileExists(atPath: there.path), there.path != "/" { there.deleteLastPathComponent() }
        let about = try? there.resourceValues(forKeys: [.volumeLocalizedNameKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        drive = about?.volumeLocalizedName ?? "this drive"
        // The first number counts what macOS can clear away, but some external drives only have the second.
        free = about?.volumeAvailableCapacityForImportantUsage.flatMap { $0 > 0 ? $0 : nil } ?? about?.volumeAvailableCapacity.map(Int64.init)
    }
    static func look(at folder: URL) async -> Place { await Task.detached { Place(folder) }.value }
}

/// Name, folder and format of a new disk file, as rows of a form.
private struct TargetRows: View {
    @Binding var target: DiskTarget
    @Binding var place: Place?
    let problem: String?

    var body: some View {
        LabeledContent {
            TextField("Name", text: $target.name).labelsHidden().multilineTextAlignment(.trailing)
        } label: {
            Text("Name")
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        LabeledContent {
            HStack {
                Text(Say.path(target.folder.path)).lineLimit(1).truncationMode(.middle).help(target.folder.path)
                Button("Choose…") { choose() }
            }
        } label: {
            Text("Folder")
            Text(place.map { place in place.free.map { "\(Say.bytes($0)) free on \(place.drive)" } ?? place.drive } ?? " ").monospacedDigit()
        }
        .task(id: target.folder) {
            place = nil
            let found = await Place.look(at: target.folder)
            target.propose(besides: found)
            place = found
        }
        .onChange(of: target.format) { if let place { target.propose(besides: place) } }
        Picker(selection: $target.format) {
            ForEach(DiskFormat.choices, id: \.self) { Text($0.title).tag($0) }
        } label: {
            Text("Format")
            Text(target.format.use)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = target.folder
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let folder = panel.url { target.folder = folder }
    }
}

/// Gigabytes as a field to type in, with a stepper.
private struct SizeField: View {
    @Binding var text: String
    let range: ClosedRange<Int>
    static func number(_ text: String) -> Int? { Int(text.filter { !$0.isWhitespace }) }
    var body: some View {
        HStack(spacing: 6) {
            TextField("Size in gigabytes", text: $text).labelsHidden().multilineTextAlignment(.trailing).monospacedDigit().frame(width: 72)
            Text("GB")
            Stepper("Size in gigabytes", onIncrement: { step(1) }, onDecrement: { step(-1) }).labelsHidden()
        }
    }
    /// To the next multiple of 16.
    private func step(_ by: Int) {
        let now = Self.number(text) ?? range.lowerBound, next = by > 0 ? (now / 16 + 1) * 16 : (now - 1) / 16 * 16
        text = String(min(max(next, range.lowerBound), range.upperBound))
    }
}

/// The frame that the sheets for disks share: a title, a form, an explanation, and the buttons.
private struct DiskSheet<Rows: View, Buttons: View>: View {
    let title: String, explanation: String
    var problem: String?
    @ViewBuilder var rows: Rows
    @ViewBuilder var buttons: Buttons
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(.system(size: 20, weight: .semibold)).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true).padding(.bottom, 16)
            Form { rows }.formStyle(.grouped).scrollDisabled(true).scrollContentBackground(.hidden).fixedSize(horizontal: false, vertical: true).padding(.horizontal, -20).padding(.vertical, -12)
            Text(explanation).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 12) }
            HStack { buttons }.padding(.top, 20)
        }
        .padding(24).frame(width: 540)
    }
}

/// Asks for name, folder, format and size, creates the disk and hands the file over.
struct NewDiskSheet: View {
    let folder: URL, home: Home, created: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: DiskTarget
    @State private var place: Place?
    @State private var size = "128"
    @State private var job: DiskJobs.Job?

    init(folder: URL, home: Home, created: @escaping (URL) -> Void) {
        self.folder = folder; self.home = home; self.created = created
        _target = State(initialValue: DiskTarget(name: "New Disk", folder: folder, format: .usual))
    }

    private var gigabytes: Int? { SizeField.number(size).flatMap { (1...target.format.limit).contains($0) ? $0 : nil } }
    private var works: Bool { job?.state == .running }

    var body: some View {
        let problem = target.problem(in: place, gigabytes: gigabytes ?? 0)
        DiskSheet(title: "New Disk", explanation: explanation, problem: failure) {
            Group {
                TargetRows(target: $target, place: $place, problem: problem)
                LabeledContent {
                    SizeField(text: $size, range: 1...target.format.limit)
                } label: {
                    Text("Size in the VM")
                    Text("1 to \(String(target.format.limit)) GB").foregroundStyle(gigabytes == nil ? .red : .secondary).monospacedDigit()
                }
                Toggle(isOn: $target.fixed) {
                    Text("Take all of the space now")
                    Text("The file has its full size from the start, so there is always room for what the VM writes. Creating it takes longer.")
                }
            }
            .disabled(works)
        } buttons: {
            if let job, works { JobProgress(job: job) } else { Spacer() }
            Button("Cancel", role: .cancel) { if let job, works { job.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(job?.isStopping == true && works)
            Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(problem != nil || place == nil || gigabytes == nil || works)
        }
        .interactiveDismissDisabled(works)
        .onDisappear { job?.isWatched = false }
    }

    private var failure: String? { if case .failed(let text) = job?.state { text } else { nil } }
    private var explanation: String {
        if target.fixed { return "The file takes \(gigabytes.map(String.init) ?? "all") GB on the Mac at once." }
        if let gigabytes, let free = place?.free, Int64(gigabytes) << 30 > free { return "The file starts small and grows as the VM writes. It can become larger than the free space on \(place?.drive ?? "the drive"); when that is full, the VM is paused." }
        return "The file starts small and grows as the VM writes."
    }

    private func create() {
        guard let gigabytes else { return }
        let target = target, file = target.file, home = home
        job = DiskJobs.shared.start("Creating \(file.lastPathComponent)", on: [file], isWatched: true) { progress in
            try FileManager.default.createDirectory(at: target.folder, withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: file.path) else { throw WVMError("\(file.lastPathComponent) exists already. Choose another name.") }
            try DiskImage.create(file, format: target.format, gigabytes: gigabytes, fixed: target.fixed, with: home, progress: progress)
        } then: { created(file); dismiss() }
    }
}

/// Makes one disk larger.
struct GrowDiskSheet: View {
    let disk: DiskImage, home: Home, done: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var size: String
    @State private var place: Place?
    @State private var running: String?
    @State private var job: DiskJobs.Job?
    /// That of the VM with this disk.
    @State private var system = GuestSystem.windows
    /// The disk before the change: the owner of the sheet may read it again when the work is done.
    @State private var before: Int

    init(disk: DiskImage, home: Home, done: @escaping () -> Void) {
        self.disk = disk; self.home = home; self.done = done
        _before = State(initialValue: disk.gigabytes)
        _size = State(initialValue: String(min(disk.gigabytes + 64, disk.format.limit)))
    }

    private var name: String { disk.label }
    private var range: ClosedRange<Int> { min(before + 1, disk.format.limit)...disk.format.limit }
    private var gigabytes: Int? { SizeField.number(size).flatMap { range.contains($0) && $0 > before ? $0 : nil } }
    private var works: Bool { job?.state == .running }

    var body: some View {
        if job?.state == .done { finished } else { form }
    }

    private var form: some View {
        DiskSheet(title: "Make \(name) Larger", explanation: explanation, problem: problem) {
            LabeledContent("Size now") { Text("\(String(before)) GB").monospacedDigit() }
            LabeledContent {
                SizeField(text: $size, range: range).disabled(works)
            } label: {
                Text("New size")
                Text("\(String(range.lowerBound)) to \(String(range.upperBound)) GB").foregroundStyle(gigabytes == nil ? .red : .secondary).monospacedDigit()
            }
        } buttons: {
            if let job, works {
                JobProgress(job: job)
                Button("Continue in Background") { dismiss() }.fixedSize()
            } else { Spacer() }
            Button("Cancel", role: .cancel) { if let job, works { job.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(job?.isStopping == true && works)
            if !works { Button("Make Larger") { grow() }.keyboardShortcut(.defaultAction).disabled(gigabytes == nil || running != nil || lacksSpace) }
        }
        .onDisappear { job?.isWatched = false }
        .task {
            let file = disk.file, home = home
            place = await Place.look(at: file.deletingLastPathComponent())
            (running, system) = await Task.detached {
                let users = (try? home.users(of: file)) ?? []
                return (users.first(where: \.isRunning)?.name, users.first?.system ?? .windows)
            }.value
        }
    }

    private var lacksSpace: Bool { !disk.format.growsInPlace && place?.free.map { $0 < disk.used } == true }
    private var problem: String? {
        if case .failed(let text) = job?.state { return text }
        if let running { return "\(running) is running. Shut it down first." }
        return lacksSpace ? "There is not enough free space for the copy on \(place?.drive ?? "the drive"). Make room there first." : nil
    }
    private var explanation: String {
        let after = "The VM must be off. \(system.name) then has free space behind the last partition. To use it, "
            + (system == .linux ? "make the partition larger with growpart, and its file system with resize2fs." : "open Disk Management in Windows, right-click the partition and choose Extend Volume.")
        if disk.format.growsInPlace { return after }
        let free = place?.free.map { ", and \(Say.bytes($0)) are free on \(place?.drive ?? "the drive")" } ?? ""
        return after + "\n\nA \(disk.format.rawValue.uppercased()) file cannot grow by itself. WVM writes a larger copy and then puts it in place of the old file. Until then the copy needs about \(Say.bytes(disk.used))\(free)."
    }

    private func grow() {
        guard let gigabytes else { return }
        let disk = disk, home = home, name = name, done = done, way = system == .linux ? "In Linux, use growpart and resize2fs." : "In Windows, use Disk Management > Extend Volume."
        var started: DiskJobs.Job?
        started = DiskJobs.shared.start("Making \(name) larger", on: [disk.file], isWatched: true) { progress in try disk.grow(to: gigabytes, with: home, progress: progress) } then: {
            if started?.isWatched == false { DiskJobs.shared.note("\(name) has \(gigabytes) GB now. \(way)", on: disk.file) }
            done()
        }
        job = started
        if started == nil { DiskJobs.tell("WVM is working on \(name) now", "Wait until that is done.") }
    }

    private var steps: [String] {
        system == .linux ? ["Start Linux and find the partition with lsblk, for example number 2 of vda.",
                            "Make it larger: sudo growpart /dev/vda 2 (from the package cloud-guest-utils).",
                            "Make its file system larger: sudo resize2fs /dev/vda2, or for XFS sudo xfs_growfs /."]
            : ["Start Windows, right-click the Start button and open Disk Management.", "Right-click the partition, usually C:, and choose Extend Volume."]
    }
    private var finished: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(name) Has \(size) GB Now").font(.system(size: 20, weight: .semibold)).lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
            Text("The new space is still empty. To use it in \(system.name):")
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { number, step in GridRow { Text("\(number + 1)."); Text(step) } }
            }
            .textSelection(.enabled)
            Text(system == .linux ? "This does not work when another partition, often the one for swap, lies behind it. Then make a new partition in the free space instead. With LVM, pvresize and lvextend -r follow growpart."
                : "Extend Volume is grey when another partition, often the one for recovery, lies between C: and the free space. Then make a new volume in the free space instead.").font(.system(size: 12)).foregroundStyle(.secondary)
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }.padding(.top, 6)
        }
        .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 540).closesWithEscape(dismiss)
    }
}

/// Copies a disk into another format. The work goes on in the window after the sheet has closed.
private struct ConvertDiskSheet: View {
    let row: DiskRow, home: Home, created: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var target: DiskTarget
    @State private var place: Place?

    init(row: DiskRow, home: Home, created: @escaping (URL) -> Void) {
        self.row = row; self.home = home; self.created = created
        // The disk of a VM is always called "disk"; outside of its folder the name of the VM says more.
        let file = row.disk.file, name = row.isMain ? row.owners.first?.name : nil
        _target = State(initialValue: DiskTarget(name: name ?? file.deletingPathExtension().lastPathComponent, folder: row.isMain ? home.folder : file.deletingLastPathComponent(), format: row.disk.format != .usual ? .usual : row.disk.gigabytes > DiskFormat.vhd.limit ? .qcow2 : .vhd))
    }

    private var problem: String? {
        if target.format.limit < 8192, row.disk.gigabytes > target.format.limit { return "\(target.format.rawValue.uppercased()) holds up to \(String(target.format.limit)) GB, and this disk has \(String(row.disk.gigabytes)) GB. Choose VHDX." }
        return target.problem(in: place, gigabytes: row.disk.gigabytes)
    }

    var body: some View {
        DiskSheet(title: "Convert \(row.disk.label)", explanation: explanation) {
            TargetRows(target: $target, place: $place, problem: problem)
            Toggle(isOn: $target.fixed) {
                Text("Take all of the space now")
                Text("The new file has its full size of \(Say.bytes(row.size)) from the start. Otherwise it only holds what is on the disk.").monospacedDigit()
            }
        } buttons: {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Convert") { convert() }.keyboardShortcut(.defaultAction).disabled(problem != nil || place == nil)
        }
    }

    private var explanation: String {
        var text = "WVM makes a copy. \(row.name) stays as it is, and the copy belongs to no VM until you attach it."
        if let base = row.disk.base { text += " What the VM reads from the base image \((base as NSString).lastPathComponent) is in the copy, too." }
        if !target.fixed, let place, let free = place.free, free < row.used { text += " It may need more than the \(Say.bytes(free)) that are free on \(place.drive)." }
        return text
    }

    private func convert() {
        let disk = row.disk, target = target, file = target.file, home = home, name = row.disk.label, created = created
        DiskJobs.shared.start("Converting \(name) to \(target.format.rawValue.uppercased())", on: [disk.file, file]) { progress in
            guard !FileManager.default.fileExists(atPath: file.path) else { throw WVMError("\(file.lastPathComponent) exists already. Choose another name.") }
            try disk.convert(to: file, format: target.format, fixed: target.fixed, with: home, progress: progress)
        } then: {
            DiskJobs.shared.note("\(file.lastPathComponent) is ready. \(name) is unchanged.", on: file)
            created(file)
        }
        dismiss()
    }
}

// MARK: Small things

extension DiskImage {
    /// The file name, and for the disk that a VM starts from also the VM, because those files are all called "disk".
    var label: String {
        let folder = file.deletingLastPathComponent(), name = file.lastPathComponent
        return folder.lastPathComponent == "disk" && name.hasPrefix("disk.") ? "\(name) of \(folder.deletingLastPathComponent().lastPathComponent)" : name
    }
    /// The size in the VM. VHD rounds a little, hence no exact number.
    var gigabytes: Int { Int((Double(size) / Double(1 << 30)).rounded()) }
}

extension DiskFormat {
    /// The largest disk in gigabytes. VHD and VMDK have no numbers for more.
    var limit: Int { self == .vhd || self == .vmdk ? 2040 : 8192 }
    /// qemu-img can only do that with these two.
    var growsInPlace: Bool { self == .qcow2 || self == .img }
    /// What it is good for.
    var use: String {
        switch self {
        case .qcow2: "For WVM and QEMU, quick to enlarge."
        case .vhdx: "Windows and Hyper-V can open it."
        case .vhd: "For Virtual PC and old Windows."
        case .vmdk: "For VMware Fusion and Workstation."
        case .vdi: "For VirtualBox."
        case .img: "The bare contents, for other programs."
        }
    }
}

private extension URL {
    /// The path without links. The folder comes first, because macOS leaves the path of a file that does not exist yet as it is.
    private var real: String { deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(lastPathComponent).resolvingSymlinksInPath().path }
    /// The same file, also when one path goes through a link such as /tmp.
    func isSame(as other: URL) -> Bool { path == other.path || real == other.real }
}
