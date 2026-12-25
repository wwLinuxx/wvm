import SwiftUI
import UniformTypeIdentifiers
import WVMKit

@main struct WVMApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @State private var library = Library()

    var body: some Scene {
        Window("WVM", id: "main") {
            Group { if Library.mustMove { MoveView() } else { MainView() } }
                .environment(library)
                .frame(minWidth: 940, minHeight: 620)
                .onAppear { delegate.open = { library.open($0) } }
        }
        .defaultSize(width: 1180, height: 832)
        .commands {
            CommandGroup(replacing: .newItem) { FileCommands(library: library) }
            CommandMenu("Machine") { MachineCommands(library: library) }
            CommandMenu("Devices") { DeviceCommands(library: library) }
            CommandGroup(replacing: .help) {
                Button("Licences") { NSWorkspace.shared.open(library.home.runtime.appendingPathComponent("licenses")) }
            }
        }
        Window("Disks", id: "disks") { DisksWindow().environment(library) }
            .defaultSize(width: 980, height: 520).defaultLaunchBehavior(.suppressed)
        Window("Activity", id: "activity") { ActivityWindow().environment(library) }
            .defaultSize(width: 860, height: 680).defaultLaunchBehavior(.suppressed)
        Settings { SettingsView().environment(library) }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    /// A file that came before there was a window: the one that WVM was started with.
    @MainActor private var waiting: URL?
    @MainActor var open: ((URL) -> Void)? { didSet { if let open, let file = waiting { waiting = nil; open(file) } } }
    func application(_ application: NSApplication, open urls: [URL]) { if let file = urls.first { if let open { open(file) } else { waiting = file } } }
    /// The VMs are programs of their own and keep running.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { DiskJobs.shared.running.isEmpty }
    /// Work on a disk ends with the app, so ask first.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply { DiskJobs.shared.mayQuit() }
}

struct FileCommands: View {
    let library: Library
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("New VM…") { openWindow(id: "main"); library.makeVM() }.keyboardShortcut("n").disabled(library.isAsking)
        Button("Add VM…") { openWindow(id: "main"); library.chooseVM() }.keyboardShortcut("a", modifiers: [.command, .shift]).disabled(library.isAsking)
    }
}

struct MachineCommands: View {
    let library: Library
    @Environment(\.openWindow) private var openWindow
    /// Sheets, questions and errors belong to the main window, which may be closed or behind another one.
    private func inWindow(_ work: () -> Void) { openWindow(id: "main"); work() }

    var body: some View { items.disabled(library.isAsking) }
    @ViewBuilder private var items: some View {
        let machine = library.current, state = machine?.state
        Button("Start") { inWindow { machine?.start(in: library) } }.keyboardShortcut("r").disabled(state != .off)
        Button("Shut Down") { machine?.shutDown(in: library) }.keyboardShortcut("d", modifiers: [.command, .shift]).disabled(state != .running)
        Button(machine?.isPaused == true ? "Resume" : "Pause") { machine?.pauseOrResume(in: library) }.keyboardShortcut("p", modifiers: [.command, .shift]).disabled(state != .running)
        Button("Reset…") { inWindow { library.asksToReset = true } }.disabled(state != .running)
        Button("Switch Off…") { inWindow { library.asksToSwitchOff = true } }.disabled(state != .running && state != .stopping)
        Divider()
        Button("VM Settings…") { inWindow { library.showsSettings = true } }.keyboardShortcut("e").disabled(machine == nil)
        Button("Clone…") { if let machine { inWindow { library.naming = Naming(kind: .clone, machine: machine) } } }.disabled(state != .off)
        Button("Rename…") { if let machine { inWindow { library.naming = Naming(kind: .rename, machine: machine) } } }.disabled(state != .off)
        Divider()
        Button("Open Window") { machine?.openWindow() }.keyboardShortcut("o").disabled(state != .running && state != .stopping)
        Button("Save Picture of the Screen…") { machine?.savePicture(in: library) }.keyboardShortcut("s", modifiers: [.command, .shift]).disabled(state != .running)
        Divider()
        Button("Check") { inWindow { library.showsCheck = true } }.keyboardShortcut("k").disabled(machine == nil)
        Button("Logs") { inWindow { library.showsLogs = true } }.keyboardShortcut("l").disabled(machine == nil)
        Button("Show in Finder") { if let machine { NSWorkspace.shared.activateFileViewerSelecting([machine.vm.folder]) } }.disabled(machine == nil)
        Divider()
        if let machine, library.home.added.contains(where: { $0.path == machine.id }) { Button("Remove from the List") { library.takeOffTheList(machine.vm.folder) } }
        Button("Move to Trash…") { inWindow { library.asksToThrowAway = true } }.disabled(state != .off)
    }
}

struct DeviceCommands: View {
    let library: Library
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        let machine = library.current, asks = library.isAsking, running = machine?.state == .running && !asks, plugged = machine?.now.hasCable != false
        let cd = machine?.now.settings.path("INSTALL_CD") ?? ""
        Button("Insert CD…") { insert() }.disabled(machine == nil || asks)
        Button(cd.isEmpty ? "Take CD Out" : "Take Out \((cd as NSString).lastPathComponent)") { machine?.insertCD(nil, in: library) }.disabled(cd.isEmpty || asks)
        Divider()
        Button("Connect Network Cable") { machine?.ask("The network was not connected", in: library, { try $0.connectNetwork(true) }) }.disabled(!running || plugged)
        Button("Disconnect Network Cable") { machine?.ask("The network was not disconnected", in: library, { try $0.connectNetwork(false) }) }.disabled(!running || !plugged)
        Divider()
        Button("Send Control-Alt-Delete") { machine?.ask("The keys were not sent", in: library, { try $0.pressCtrlAltDelete() }) }.disabled(!running)
        Divider()
        Button("Disks") { openWindow(id: "disks") }.keyboardShortcut("k", modifiers: [.command, .option]) // macOS hides the Dock with D
        Button("Activity") { openWindow(id: "activity") }.keyboardShortcut("a", modifiers: [.command, .option])
    }
    private func insert() {
        guard let machine = library.current else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose an ISO for the CD drive of \(machine.name)."
        panel.allowedContentTypes = [UTType(filenameExtension: "iso")].compactMap { $0 }
        panel.prompt = "Insert"
        if panel.runModal() == .OK, let file = panel.url { machine.insertCD(file, in: library) }
    }
}

struct MainView: View {
    @Environment(Library.self) private var library
    @State private var dropping = false
    @Environment(\.openWindow) private var openWindow
    private var system: String { (library.current?.system ?? .windows).name }

    var body: some View {
        @Bindable var library = library
        NavigationSplitView {
            List(selection: $library.selected) {
                ForEach(library.machines) { MachineRow(machine: $0).tag($0.id) }
                if !library.missing.isEmpty {
                    Section("Not Found") {
                        ForEach(library.missing, id: \.path) { place in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(place.lastPathComponent).lineLimit(1)
                                Text(place.path.hasPrefix("/Volumes/") ? "Connect its drive" : "Its folder is not there").font(.system(size: 12)).foregroundStyle(.secondary)
                            }
                            .help(place.path).selectionDisabled()
                            .contextMenu { Button("Remove from the List") { library.takeOffTheList(place) } }
                        }
                    }
                }
            }
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 320)
                .safeAreaInset(edge: .bottom) {
                    Button { library.makeVM() } label: { Label("New VM", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading) }
                        .buttonStyle(.borderless).padding(14)
                }
        } detail: {
            if let machine = library.current { MachineView(machine: machine).id(machine.id) } else if library.wasRead { EmptyLibrary(dropping: dropping) } else { ProgressView("Looking for the VMs").frame(maxWidth: .infinity, maxHeight: .infinity) }
        }
        .navigationTitle(library.current?.name ?? "WVM")
        .toolbar(removing: .title)
        .toolbar {
            ToolbarSpacer(.flexible)
            if let machine = library.current {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button { library.showsSettings = true } label: { Label("Settings", systemImage: "gearshape") }.help("Settings of this VM")
                    Button { openWindow(id: "disks") } label: { Label("Disks", systemImage: "internaldrive") }.help("All disks: create, make larger, convert")
                    Button { openWindow(id: "activity") } label: { Label("Activity", systemImage: "waveform.path.ecg") }.help("CPU, memory and disk use")
                    Button { library.showsCheck = true } label: { Label("Check", systemImage: "stethoscope") }.help("Look for problems")
                    Button { NSWorkspace.shared.activateFileViewerSelecting([machine.vm.folder]) } label: { Label("Show in Finder", systemImage: "folder") }.help("Show in Finder")
                }
            }
        }
        .dropDestination(for: URL.self) { files, _ in
            guard let file = files.first else { return false }
            library.open(file)
            return true
        } isTargeted: { dropping = $0 }
        .sheet(item: $library.newVM) { NewVMSheet(new: $0).environment(library) }
        .sheet(isPresented: $library.showsCheck) { if let machine = library.current { CheckSheet(machine: machine).environment(library) } }
        .sheet(isPresented: $library.showsSettings) { if let machine = library.current { MachineSettingsSheet(machine: machine).environment(library) } }
        .sheet(isPresented: $library.showsLogs) { if let machine = library.current { LogsSheet(machine: machine) } }
        .sheet(item: $library.naming) { NameSheet(naming: $0).environment(library) }
        .alert(library.message?.title ?? "", isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } }), presenting: library.message) { _ in
            Button("OK") {}
        } message: { Text($0.text) }
        .confirmationDialog("Switch \(library.current?.name ?? "") off without saving?", isPresented: $library.asksToSwitchOff) {
            Button("Switch Off", role: .destructive) { library.current?.switchOff(in: library) }
        } message: { Text("This is like pulling the power cord. Unsaved work in \(system) is lost.") }
        .confirmationDialog("Reset \(library.current?.name ?? "")?", isPresented: $library.asksToReset) {
            Button("Reset", role: .destructive) { library.current?.ask("\(system) was not reset", in: library, { try $0.reset() }) { library.current?.runsAgain() } }
        } message: { Text("\(system) starts again at once. Unsaved work in it is lost.") }
        .confirmationDialog("Move \(library.current?.name ?? "") to the Trash?", isPresented: $library.asksToThrowAway) {
            Button("Move to Trash", role: .destructive) { if let machine = library.current { library.throwAway(machine) } }
        } message: { Text("Its folder goes to the Trash, with the disk and the settings. The base image or ISO stays where it is.") }
    }
}

struct MachineRow: View {
    let machine: Machine
    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Color.black
                if let picture = machine.screen { Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).saturation(machine.state == .off ? 0 : 1).opacity(machine.state == .off ? 0.35 : 1) }
            }
            .frame(width: 58, height: 36).clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(machine.name).font(.system(size: 13, weight: .medium)).lineLimit(2)
                HStack(spacing: 5) {
                    Circle().fill(machine.state == .running && !machine.isPaused ? Plate.on : machine.state == .off ? Color.secondary.opacity(0.5) : Plate.wait).frame(width: 7, height: 7)
                    Text(machine.state == .running ? (machine.isPaused ? "Paused" : "On") : machine.state == .off ? "Off" : machine.state == .starting ? "Starting" : "Shutting down").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 5).accessibilityElement(children: .combine)
    }
}

struct EmptyLibrary: View {
    let dropping: Bool
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(spacing: 10) {
            PlateStack(open: dropping ? 1.5 : 0.7)
                .animation(still ? nil : .spring(duration: 0.45, bounce: 0.25), value: dropping).padding(.bottom, 18)
            Text("Drop a disk or an ISO here").font(.system(size: 24, weight: .semibold))
            Text("WVM runs Windows and Linux for Intel and AMD PCs. A disk (.vhdx, .vhd, .vmdk, .vdi, .qcow2) starts at once; from an ISO you install the system first.")
                .font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 440)
            Button("New VM…") { library.makeVM() }.controlSize(.large).buttonStyle(.borderedProminent).tint(Plate.blue).padding(.top, 12)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(Plate.stage(scheme).ignoresSafeArea())
    }
}
