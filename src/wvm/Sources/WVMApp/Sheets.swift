import SwiftUI
import WVMKit

typealias Say = WVMKit.Text

struct CheckSheet: View {
    let machine: Machine
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Check of \(machine.name)").font(.system(size: 20, weight: .semibold))
            if let findings = machine.findings {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(findings.enumerated()), id: \.offset) { _, one in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: one.level == .good ? "checkmark" : one.level == .warning ? "exclamationmark.triangle" : "xmark.octagon")
                                .foregroundStyle(one.level == .good ? .green : one.level == .warning ? .orange : .red).frame(width: 18)
                                .accessibilityLabel(one.level == .good ? "Good" : one.level == .warning ? "Warning" : "Problem")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(one.text)
                                if let fix = one.inApp ?? one.fix { Text(fix).foregroundStyle(.secondary) }
                            }
                            .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
            } else { ProgressView("Looking at the VM").frame(maxWidth: .infinity, minHeight: 140) }
            HStack {
                Button("Logs") {
                    dismiss()
                    library.showsLogs = true
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 540)
        .closesWithEscape(dismiss)
        .onAppear { machine.check() }
    }
}

extension View {
    /// For a sheet whose only button to close it has the Return key. A button can have one key, and onExitCommand needs a view with the focus.
    func closesWithEscape(_ dismiss: DismissAction) -> some View {
        background { Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
    }
}

/// Asks for the name of a clone, or for a new name.
struct NameSheet: View {
    let naming: Naming
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    /// A job, because a clone on a drive that cannot clone files is a full copy and takes minutes.
    @State private var job: DiskJobs.Job?
    @State private var isBusy = false
    /// Disks that the clone does not get.
    @State private var others: [String] = []
    private var clones: Bool { naming.kind == .clone }
    private var working: Bool { job?.state == .running }
    private var problem: String? { if isBusy { "WVM is working on the disk of this VM now. Wait until that is done." } else if case .failed(let text) = job?.state { text } else { nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(clones ? "Clone \(naming.machine.name)" : "Rename \(naming.machine.name)").font(.system(size: 20, weight: .semibold)).lineLimit(2)
            Text(clones ? "The clone is a VM of its own, with its own copy of the disk. On a drive with the format APFS it takes space only as the two change."
                 : "The folder of the VM gets the new name, too.").font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !others.isEmpty { Text("The clone does not get \(others.formatted(.list(type: .and).locale(Locale(identifier: "en")))), because a disk outside of the folder of the VM can belong to one VM only.").font(.system(size: 13)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).onSubmit(run).disabled(working)
            if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack {
                if let job, working { JobProgress(job: job) } else { Spacer() }
                Button("Cancel", role: .cancel) { if let job, working { job.cancel() } else { dismiss() } }.keyboardShortcut(.cancelAction).disabled(working && (!clones || job?.isStopping == true))
                Button(clones ? "Clone" : "Rename", action: run).keyboardShortcut(.defaultAction)
                    .disabled(working || name.trimmingCharacters(in: .whitespaces).isEmpty || name == naming.machine.name)
            }
        }
        .padding(24).frame(width: 460)
        .onAppear { name = clones ? naming.machine.name + " copy" : naming.machine.name }
        .task { if clones { let vm = naming.machine.vm; others = await Task.detached { vm.disksOutside.map(\.lastPathComponent) }.value } }
        .interactiveDismissDisabled(working)
    }

    private func run() {
        let vm = naming.machine.vm, name = name.trimmingCharacters(in: .whitespaces), clones = clones, library = library
        guard !working, !name.isEmpty, name != vm.name else { return }
        job = DiskJobs.shared.start("\(clones ? "Cloning" : "Renaming") \(vm.name)", on: [vm.disk], isWatched: true) { progress in
            try clones ? vm.clone(as: name, progress: progress) : vm.rename(to: name)
        } then: { new in
            library.reload(selecting: new.folder.path)
            dismiss()
        }
        isBusy = job == nil
    }
}

struct SettingsView: View {
    @Environment(Library.self) private var library
    /// A new Mac has no folder /usr/local/bin.
    private var command: String { "sudo mkdir -p /usr/local/bin && sudo ln -sf \"\(library.home.runtime.appendingPathComponent("bin/wvm").path)\" /usr/local/bin/wvm" }

    var body: some View {
        Form {
            LabeledContent {
                HStack {
                    Text(Say.path(library.home.folder.path)).lineLimit(1).truncationMode(.middle)
                    Button("Change…") { choose() }
                }
            } label: {
                Text("Folder for new VMs")
                Text("Each new VM can also have another place. The VMs that you have stay where they are.")
            }
            LabeledContent {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(command, forType: .string) }
            } label: {
                Text("The wvm command")
                Text("Starts, stops and backs up VMs from the terminal. To install it, copy this line and run it in Terminal:")
                Text(command).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            }
        }
        .formStyle(.grouped).frame(width: 560).fixedSize(horizontal: false, vertical: true)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = library.home.folder
        panel.prompt = "Use This Folder"
        if panel.runModal() == .OK, let folder = panel.url { library.move(to: folder) }
    }
}

/// Before the app is in Applications.
struct MoveView: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 14) {
            PlateStack(open: 0.4, side: 130)
            Text("Drag WVM to Applications first").font(.system(size: 22, weight: .semibold))
            Text("WVM is still running from the place it was downloaded to. Close it, drag it to Applications and open it there.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("Quit WVM") { NSApp.terminate(nil) }.keyboardShortcut(.defaultAction).controlSize(.large).padding(.top, 6)
        }
        .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity).background(Plate.stage(scheme).ignoresSafeArea())
    }
}
