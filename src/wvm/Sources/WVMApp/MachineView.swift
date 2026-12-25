import SwiftUI
import WVMKit

/// One VM as the logo shows it: its system on top, WVM below it, and the Mac at the bottom.
struct MachineView: View {
    let machine: Machine
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ScrollView {
            VStack(spacing: -Plate.tuck) {
                guest.zIndex(3)
                wvm.zIndex(2)
                mac.zIndex(1)
            }
            .frame(maxWidth: 1080)
            .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 28)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Plate.stage(scheme).ignoresSafeArea())
    }

    // MARK: The system in the VM

    private var system: String { machine.system.name }

    private var guest: some View {
        HStack(alignment: .top, spacing: 22) {
            screen
            VStack(alignment: .leading, spacing: 0) {
                Text(machine.name).font(.system(size: 21, weight: .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text(stateText).font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)).monospacedDigit().padding(.top, 5)
                Spacer(minLength: 16)
                HStack(spacing: 14) {
                    PowerButton(state: machine.state, system: system) { machine.state == .off ? machine.start(in: library) : machine.shutDown(in: library) }
                    Text(powerText).font(.system(size: 14, weight: .medium)).foregroundStyle(.white.opacity(0.9))
                }
                if machine.state == .running {
                    Button(machine.isPaused ? "Resume" : "Pause") { machine.pauseOrResume(in: library) }.buttonStyle(PlateButton()).padding(.top, 14)
                }
                if let note { noteView(note).padding(.top, 16) }
            }
            .frame(width: 214, alignment: .leading).frame(maxHeight: .infinity, alignment: .top)
            .padding(.vertical, 4)
        }
        .foregroundStyle(.white)
        .fixedSize(horizontal: false, vertical: true)
        .padding(18)
        .background(PlateBackground(color: Plate.windows))
    }

    private var screen: some View {
        // Also while the VM shuts down: a program in it may be asking to save.
        let on = machine.state == .running || machine.state == .stopping && machine.now.pid != nil, shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let hidden = on && machine.isOn("HEADLESS", unset: "off")
        return Button { on ? machine.openWindow() : machine.start(in: library) } label: {
            ZStack {
                Color.black
                if let picture = machine.screen {
                    Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        .saturation(on ? 1 : 0).opacity(on ? 1 : 0.22)
                } else {
                    Text(on ? "" : "The screen of \(system) appears here").font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit).clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.12), lineWidth: 1))
            .overlay(alignment: .bottomTrailing) {
                if on {
                    Label(hidden ? "Runs without a window" : "Open window", systemImage: hidden ? "eye.slash" : "macwindow").font(.system(size: 12, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 7, style: .continuous)).padding(10)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain).disabled(hidden || !on && machine.state != .off)
        .animation(.easeOut(duration: 0.4), value: on)
        .accessibilityLabel(hidden ? "\(system) runs without a window" : on ? "Open the window of \(system)" : "Start \(system)")
    }

    private var stateText: String {
        switch machine.state {
        case .off: return "Off"
        case .starting: return "Starting"
        case .stopping: return "Shutting down"
        case .running:
            let up = machine.now.started.map { Say.duration(Int(Date().timeIntervalSince($0))) } ?? ""
            return (machine.isPaused ? "Paused, on for \(up)" : "On for \(up)") + (machine.screenPixels.map { "\n\(Int($0.width)) x \(Int($0.height)) pixels" } ?? "")
        }
    }
    private var powerText: String {
        switch machine.state { case .off: "Start"; case .running: "Shut down"; case .starting: "One moment"; case .stopping: "\(system) closes\nits programs" }
    }

    /// The one thing that needs attention now.
    private struct Note { var text: String, button: String? = nil, action: () -> Void = {} }
    private var note: Note? {
        let now = machine.now
        if !now.imageConnected { return Note(text: "The drive with \(now.image.map { ($0 as NSString).lastPathComponent } ?? "the image") is not connected.") }
        if machine.isOutOfSpace { return Note(text: "The drive with this VM is full, so \(system) was paused. Make room on it, then click Resume.") }
        if machine.state == .stopping, now.taken.timeIntervalSince(machine.stoppedAt) > 20 {
            return Note(text: "\(system) is still on. A program in it may be asking to save. To switch it off without saving, choose Machine > Switch Off.", button: "Open window") { machine.openWindow() }
        }
        if now.setupCDIsIn, now.diskBytes > (machine.system == .linux ? 1 : 6) << 30, machine.state == .off {
            return Note(text: "Is \(system) installed? Then the setup CD can go.", button: "Take the CD out") { machine.set("INSTALL_CD", "", in: library) }
        }
        if machine.state == .starting, now.taken.timeIntervalSince(machine.startedAt) > 8 {
            return Note(text: "Waiting for \(now.image.map { ($0 as NSString).lastPathComponent } ?? "the disk"). A drive that slept needs a moment.")
        }
        if now.settingsWait { return Note(text: "New settings start to work after you shut down and start again.") }
        if machine.state == .running, !now.toolsRun, machine.system == .windows, now.hasDriverCD, !now.setupCDIsIn, (now.started ?? .now).timeIntervalSinceNow < -240 {
            return Note(text: "VMware Tools do not run in Windows. Open its CD drive and start setup64.exe for fast graphics, copy and paste and the shared folder.")
        }
        return nil
    }
    private func noteView(_ note: Note) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note.text).font(.system(size: 12)).foregroundStyle(Plate.wait).fixedSize(horizontal: false, vertical: true)
            if let button = note.button { Button(button, action: note.action).buttonStyle(PlateButton()) }
        }
    }

    // MARK: WVM

    private var wvm: some View {
        HStack(alignment: .top, spacing: 30) {
            part("Processor", machine.state == .running ? String(format: "%.1f of %d cores busy", min(machine.busyCores, Double(MacChip.this.cores)), machine.cpus) : "\(machine.cpus) of \(MacChip.this.cores) cores, \(MacChip.this.name)") {
                CoreMap(cores: machine.cpus, busy: machine.busyCores, system: system)
            }.fixedSize(horizontal: true, vertical: false)
            part("Memory", "\(Say.bytes(Int64(ProcessInfo.processInfo.physicalMemory))) in this Mac") {
                MemoryBar(megabytes: machine.ram, system: system)
            }.frame(minWidth: 230)
            part("Disk", machine.now.hasDisk ? Say.bytes(machine.now.diskBytes) + (machine.now.image == nil ? " used" : " of changes") : "none") {
                if machine.now.hasDisk { HStack(spacing: 10) {
                    DiskSheets(hasImage: machine.now.image != nil)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(machine.vm.disk.lastPathComponent).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                        if let free = machine.now.freeBytes { Text("\(Say.bytes(free)) free on its drive").font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true) }
                    }
                } } else {
                    Text("The VM starts from its CD. Add a disk in Settings > Storage.").font(.system(size: 12)).foregroundStyle(.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(width: 214, alignment: .leading)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 22).padding(.top, 20 + Plate.tuck).padding(.bottom, 22)
        .background(PlateBackground(color: Plate.blue))
    }

    private func part(_ title: String, _ about: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(about).font(.system(size: 12)).monospacedDigit().foregroundStyle(.white.opacity(0.78)).lineLimit(1)
            }
            content()
        }
    }

    // MARK: The Mac

    /// Everything here is to read. A click in passing must not change a VM, so changes are made in the settings, with Save.
    private var mac: some View {
        HStack(alignment: .bottom, spacing: 24) {
            Grid(alignment: .topLeading, horizontalSpacing: 34, verticalSpacing: 18) {
                GridRow {
                    Connection("Copy and paste", onOff(machine.isOn("CLIPBOARD")), "Text, in both directions")
                    VStack(alignment: .leading, spacing: 6) {
                        Connection("Shared folder", onOff(machine.sharedFolder != nil), machine.sharedFolder.map { Say.path($0.path) } ?? "\(system) sees no folder of the Mac")
                        if machine.sharedFolder != nil { Button("Open in Finder") { openShared() }.buttonStyle(.link).font(.system(size: 12)) }
                    }
                    screenRow
                }
                GridRow {
                    networkRow
                    Connection("Sound", onOff(machine.isOn("SOUND")), "On the speakers of the Mac")
                    Connection("Full screen", onOff(machine.isOn("FULLSCREEN", unset: "off")), "From the start. Command-F changes it")
                }
            }
            Button("Settings…") { library.showsSettings = true }.controlSize(.large)
        }
        .padding(.horizontal, 22).padding(.top, 20 + Plate.tuck).padding(.bottom, 22)
        .background(PlateBackground(color: Plate.mac(scheme)))
    }
    private func onOff(_ on: Bool) -> String { on ? "On" : "Off" }

    private var networkRow: Connection {
        let ports = machine.text("PORTS")
        return switch machine.text("NETWORK") {
        case "bridged": Connection("Network", "Bridged", "Address from the router")
        case "host": Connection("Network", "Host only", "Only \(system) and this Mac")
        case "isolated": Connection("Network", "Ports only", ports.isEmpty ? "\(system) reaches nothing" : "Only ports \(ports)")
        case "off": Connection("Network", "Off", "No network adapter")
        default: Connection("Network", "NAT", ports.isEmpty ? "Internet and your network, through the Mac" : "Through the Mac, ports \(ports)")
        }
    }

    private var screenRow: Connection {
        let now = machine.text("SCREEN")
        return now.isEmpty || now == "auto" ? Connection("Screen", "Window", "Follows the window, one pixel for one")
            : Connection("Screen", now.replacingOccurrences(of: "x", with: " x "), "The window scales it")
    }

    private func openShared() {
        guard let folder = machine.sharedFolder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }
}
