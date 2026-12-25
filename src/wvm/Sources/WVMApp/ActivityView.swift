import AppKit
import Charts
import SwiftUI
import WVMKit

// MARK: History

/// What the VMs did in the last minutes. It lives as long as the app, so a window that opens has something to show.
/// Library.tick() calls `take` once a second.
@MainActor @Observable final class ActivityHistory {
    static let shared = ActivityHistory()
    nonisolated static let span: TimeInterval = 300, limit = 300

    enum Condition { case on, paused, off }
    /// `run` counts the pieces without a gap; a line is drawn through one piece only.
    struct Moment { var time: Date, condition: Condition, cores: Double?, gigabytes: Double?, run: Int }
    struct Transfer { var time: Date, read: Double, written: Double, run: Int }

    struct Track {
        fileprivate(set) var moments: [Moment] = []
        /// Bytes per second of all disks. QEMU is asked less often than macOS.
        fileprivate(set) var transfers: [Transfer] = []
        fileprivate(set) var isPaused = false, diskFails = false
        fileprivate var process: (pid: pid_t, cpu: Double, taken: Date)?
        fileprivate var counters: (pid: pid_t, read: Int64, written: Int64, time: Date)?
        fileprivate var nextQuestion = Date.distantPast, isAsking = false

        var condition: Condition { moments.last?.condition ?? .off }

        mutating func add(_ now: Snapshot) {
            let last = moments.last, before = last?.time ?? .distantPast
            guard now.taken > before else { return }
            let same = now.pid == process?.pid && now.taken.timeIntervalSince(before) < 6 // or the Mac slept in between
            if now.pid != process?.pid { isPaused = false; counters = nil }
            let condition: Condition = now.pid == nil ? .off : isPaused ? .paused : .on
            let run = (last?.run ?? 0) + (same && last?.condition == condition ? 0 : 1)
            var cores: Double?
            if same, condition == .on, let process { cores = max(0, now.cpuSeconds - process.cpu) / now.taken.timeIntervalSince(process.taken) }
            moments.append(Moment(time: now.taken, condition: condition, cores: cores, gigabytes: condition == .on ? Double(now.memory) / Double(1 << 30) : nil, run: run))
            if moments.count > ActivityHistory.limit { moments.removeFirst(moments.count - ActivityHistory.limit) }
            transfers.removeAll { now.taken.timeIntervalSince($0.time) > ActivityHistory.span + 5 }
            process = now.pid.map { ($0, now.cpuSeconds, now.taken) }
        }

        mutating func add(_ activity: VM.Activity, of pid: pid_t, at time: Date) {
            if activity.isPaused, !isPaused {
                // It was paused some time after the last answer. The CPU says when.
                for index in moments.indices where moments[index].time > counters?.time ?? time && moments[index].cores ?? 0 < 0.1 {
                    moments[index].condition = .paused; moments[index].cores = nil; moments[index].gigabytes = nil
                }
            }
            isPaused = activity.isPaused
            diskFails = false
            if !activity.isPaused, let old = counters, old.pid == pid, activity.read >= old.read, activity.written >= old.written, time > old.time {
                let seconds = time.timeIntervalSince(old.time), last = transfers.last
                transfers.append(Transfer(time: time, read: Double(activity.read - old.read) / seconds, written: Double(activity.written - old.written) / seconds,
                                          run: (last?.run ?? 0) + (last.map { time.timeIntervalSince($0.time) < 15 } ?? false ? 0 : 1)))
            }
            counters = activity.isPaused ? nil : (pid, activity.read, activity.written, time)
        }
    }

    var tracks: [Machine.ID: Track] = [:]
    var now = Date()

    func take(_ machines: [Machine]) {
        now = Date()
        for id in tracks.keys where !machines.contains(where: { $0.id == id }) { tracks[id] = nil }
        for machine in machines {
            tracks[machine.id, default: Track()].add(machine.now)
            if machine.state == .running, let pid = machine.now.pid { ask(machine, pid) }
        }
    }

    /// QEMU's control socket serves one client at a time, and other parts of the app need it too: one question every two seconds, and a pause after an error.
    private func ask(_ machine: Machine, _ pid: pid_t) {
        let id = machine.id, vm = machine.vm
        guard let track = tracks[id], !track.isAsking, Date() >= track.nextQuestion else { return }
        tracks[id]?.isAsking = true
        tracks[id]?.nextQuestion = Date().addingTimeInterval(2)
        Task {
            let asked = Date()
            let (result, time) = await Task.detached(priority: .utility) { (Result { try vm.activity() }, Date()) }.value
            tracks[id]?.isAsking = false
            guard machine.now.pid == pid else { return }
            switch result {
            case .success(let activity):
                tracks[id]?.add(activity, of: pid, at: time)
                machine.learn(activity, askedAt: asked)
            case .failure: tracks[id]?.diskFails = true; tracks[id]?.nextQuestion = Date().addingTimeInterval(10)
            }
        }
    }
}

// MARK: Window

/// CPU, memory and disk use of the running VMs over the last minutes.
struct ActivityWindow: View {
    @Environment(Library.self) private var library
    @State private var chosen: Machine.ID?
    @State private var pointer = ChartPointer()
    private var history: ActivityHistory { .shared }
    /// What was chosen here, or else what is chosen in the main window.
    private var machine: Machine? { library.machines.first { $0.id == chosen } ?? library.current }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if let machine {
                overview(machine)
                charts(machine)
            } else {
                Text("There are no VMs yet.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20).frame(minWidth: 640, idealWidth: 780, maxWidth: .infinity, minHeight: 600, idealHeight: 740, maxHeight: .infinity)
        .navigationTitle("Activity")
    }

    private func selection(_ machine: Machine) -> Binding<Machine.ID?> { Binding(get: { machine.id }, set: { if let new = $0 { chosen = new } }) }

    private struct Row: Identifiable { let id: Machine.ID, name: String, state: String, cpu: String, memory: String, read: String, written: String }
    private func row(_ machine: Machine) -> Row {
        let track = history.tracks[machine.id], last = track?.moments.last, disk = track.flatMap(transfer)
        return Row(id: machine.id, name: machine.name, state: state(machine), cpu: last?.cores.map { String(format: "%.1f of %d", $0, machine.cpus) } ?? "–",
                   memory: last?.gigabytes.map(Amount.memory) ?? "–", read: disk.map { Amount.rate($0.read) } ?? "–", written: disk.map { Amount.rate($0.written) } ?? "–")
    }
    /// The last answer about the disks, unless it is old.
    private func transfer(_ track: ActivityHistory.Track) -> ActivityHistory.Transfer? {
        track.condition == .on ? track.transfers.last.flatMap { history.now.timeIntervalSince($0.time) < 8 ? $0 : nil } : nil
    }
    private func state(_ machine: Machine) -> String {
        if machine.state == .starting { return "Starting" }
        if machine.state == .stopping { return "Shutting down" }
        switch history.tracks[machine.id]?.condition ?? .off { case .on: return "On"; case .paused: return "Paused"; case .off: return "Off" }
    }

    private func overview(_ machine: Machine) -> some View {
        let rows = library.machines.map(row)
        return Table(rows, selection: selection(machine)) {
            TableColumn("Name") { Text($0.name).lineLimit(1).truncationMode(.middle).help($0.name) }.width(min: 110, ideal: 270)
            TableColumn("State") { Text($0.state) }.width(88)
            TableColumn("CPU cores") { Text($0.cpu) }.width(72).alignment(.trailing)
            TableColumn("Memory") { Text($0.memory) }.width(60).alignment(.trailing)
            TableColumn("Disk read") { Text($0.read) }.width(72).alignment(.trailing)
            TableColumn("Disk written") { Text($0.written) }.width(78).alignment(.trailing)
        }
        .monospacedDigit().tableStyle(.bordered).scrollBounceBehavior(.basedOnSize)
        .frame(height: 32 + 24 * CGFloat(min(max(rows.count, 2), 5)))
        .accessibilityLabel("All VMs")
    }

    @ViewBuilder private func charts(_ machine: Machine) -> some View {
        let track = history.tracks[machine.id] ?? .init(), last = track.moments.last, disk = transfer(track)
        let nothing = switch track.condition { case .on: ""; case .paused: "Paused"; case .off: "Off" } // the first value of a VM that just started takes a second
        let showsDisk = !track.diskFails || !track.transfers.isEmpty
        HStack(spacing: 12) {
            Picker("VM", selection: selection(machine)) { ForEach(library.machines) { Text($0.name).tag(Optional($0.id)) } }
                .labelsHidden().frame(maxWidth: 380, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Text(up(machine)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
            Spacer(minLength: 0)
        }
        VStack(spacing: 16) {
            HistoryChart(title: "CPU", now: last?.cores.map { String(format: "%.1f of %d cores", $0, machine.cpus) } ?? nothing,
                         lines: [.init(name: "Cores in use", color: Ink.first, points: track.moments.compactMap { m in m.cores.map { .init(time: m.time, value: $0, run: m.run) } })],
                         least: Double(machine.cpus), text: Amount.cores, track: track, end: history.now, pointer: pointer, showsGaps: true, showsTime: false)
            HistoryChart(title: "Memory on the Mac", now: last?.gigabytes.map(Amount.memory) ?? nothing,
                         lines: [.init(name: "Memory", color: Ink.first, points: track.moments.compactMap { m in m.gigabytes.map { .init(time: m.time, value: $0, run: m.run) } })],
                         least: Double(machine.ram) / 1024, text: Amount.memory, track: track, end: history.now, pointer: pointer, showsGaps: false, showsTime: !showsDisk)
            if showsDisk {
                HistoryChart(title: "Disk", now: disk.map { "\(Amount.rate($0.read)) read, \(Amount.rate($0.written)) written" } ?? nothing,
                             lines: [.init(name: "Read", color: Ink.first, points: track.transfers.map { .init(time: $0.time, value: $0.read, run: $0.run) }),
                                     .init(name: "Written", color: Ink.second, points: track.transfers.map { .init(time: $0.time, value: $0.written, run: $0.run) })],
                             least: 1_000_000, text: Amount.rate, track: track, end: history.now, pointer: pointer, showsGaps: false, showsTime: true)
            }
        }
    }

    private func up(_ machine: Machine) -> String {
        let state = state(machine)
        guard state == "On", let started = machine.now.started else { return state }
        return "On for \(Say.duration(max(0, Int(history.now.timeIntervalSince(started)))))"
    }
}

/// Numbers as the charts write them.
private enum Amount {
    static func plain(_ value: Double) -> String { value == value.rounded() || value >= 100 ? String(Int(value.rounded())) : String(format: "%.1f", value) }
    static func cores(_ value: Double) -> String { let text = plain(value); return "\(text) \(text == "1" ? "core" : "cores")" }
    static func memory(_ gigabytes: Double) -> String { "\(plain(gigabytes)) GB" }
    static func rate(_ bytes: Double) -> String {
        bytes >= 999_500_000 ? "\(plain(bytes / 1e9)) GB/s" : bytes >= 100_000 ? "\(plain((bytes / 1e5).rounded() / 10)) MB/s" : "\(Int((bytes / 1000).rounded())) KB/s"
    }
}

/// The colours of the lines. The first is the blue of the plate, a lighter step of it on a dark window. The charcoal and the aluminium of the logo are
/// too grey for a line, so the second is an orange that stays apart from the blue for colour-blind people, too.
private enum Ink {
    static let first = pair(NSColor(Plate.blue), NSColor(srgbRed: 0.357, green: 0.502, blue: 1, alpha: 1))
    static let second = pair(NSColor(srgbRed: 0.761, green: 0.341, blue: 0.047, alpha: 1), NSColor(srgbRed: 0.851, green: 0.439, blue: 0.169, alpha: 1))
    static func pair(_ light: NSColor, _ dark: NSColor) -> Color { Color(nsColor: dynamic(light, dark)) }
    static func dynamic(_ light: NSColor, _ dark: NSColor) -> NSColor { NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light } }
}

// MARK: Chart

/// Where the mouse is, as a part of the width. All charts show their values at that time.
@MainActor @Observable final class ChartPointer { var place: CGFloat? }

private struct HistoryChart: View {
    struct Point { let time: Date, value: Double, run: Int }
    struct Line: Identifiable { let name: String, color: Color, points: [Point]; var id: String { name } }

    let title: String, now: String, lines: [Line], least: Double
    let text: (Double) -> String
    let track: ActivityHistory.Track, end: Date, pointer: ChartPointer, showsGaps: Bool, showsTime: Bool

    private var begin: Date { end.addingTimeInterval(-ActivityHistory.span) }

    /// The upper end of the axis: `least`, or a round number above the highest value.
    static func top(for peak: Double, least: Double) -> Double {
        guard peak > least else { return least }
        let step = steps(peak, [1, 2, 5, 10]).first ?? peak
        return (peak / step).rounded(.up) * step
    }
    /// At most five numbers for the axis, the last one at its end if possible.
    static func marks(to top: Double) -> [Double] {
        let all = steps(top, [1, 2, 3, 4, 5, 6, 8, 10])
        let step = all.first { abs((top / $0).rounded() - top / $0) < 0.001 } ?? all.first ?? top
        return Array(stride(from: 0, through: top * 1.001, by: step))
    }
    private static func steps(_ top: Double, _ numbers: [Double]) -> [Double] {
        let least = top / 4, power = pow(10, floor(log10(least)))
        return numbers.map { $0 * power }.filter { $0 >= least * 0.999 }
    }

    var body: some View {
        let lines = lines.map { line in Line(name: line.name, color: line.color, points: line.points.filter { $0.time >= begin }) }
        let peak = lines.flatMap(\.points).map(\.value).max() ?? 0, top = Self.top(for: peak, least: least)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if lines.count > 1 {
                    ForEach(lines) { line in
                        HStack(spacing: 5) { Capsule().fill(line.color).frame(width: 12, height: 3); Text(line.name).font(.system(size: 12)).foregroundStyle(.secondary) }
                    }
                }
                Spacer(minLength: 8)
                Text(now).font(.system(size: 13)).monospacedDigit().lineLimit(1)
            }
            chart(lines, top: top)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), last 5 minutes").accessibilityValue(summary(lines))
    }

    private func chart(_ lines: [Line], top: Double) -> some View {
        Chart {
            ForEach(lines) { line in
                ForEach(line.points, id: \.time) { point in
                    if lines.count == 1 {
                        AreaMark(x: .value("Time", point.time.timeIntervalSince(end)), yStart: .value(line.name, 0), yEnd: .value(line.name, point.value), series: .value("Part", point.run))
                            .foregroundStyle(line.color.opacity(0.12))
                    }
                    LineMark(x: .value("Time", point.time.timeIntervalSince(end)), y: .value(line.name, point.value), series: .value("Part", "\(line.name) \(point.run)"))
                        .foregroundStyle(line.color).lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: -ActivityHistory.span...0).chartYScale(domain: 0...top)
        .chartYAxis {
            AxisMarks(position: .leading, values: Self.marks(to: top)) { mark in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.10))
                AxisValueLabel { if let value = mark.as(Double.self) { Text(value == 0 ? "0" : text(value)).modifier(AxisText()).frame(width: 58, alignment: .trailing) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: (0...5).map { -60.0 * Double($0) }) { _ in AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(Color.primary.opacity(0.06)) }
        }
        .chartOverlay { proxy in
            GeometryReader { space in
                if let frame = proxy.plotFrame.map({ space[$0] }) {
                    ChartReading(lines: lines, top: top, text: text, track: track, end: end, pointer: pointer, showsGaps: showsGaps)
                        .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
                    if showsTime { times(width: frame.width).offset(x: frame.minX, y: frame.maxY + 5) }
                }
            }
        }
        .padding(.bottom, showsTime ? 18 : 0)
        .frame(minHeight: showsTime ? 102 : 84, maxHeight: .infinity)
    }

    /// Charts puts such labels to the right of their lines; here they stand below them, and the outer two inside of the chart.
    private func times(width: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(0..<6) { minutes in
                Text(minutes == 0 ? "Now" : "\(minutes) min ago").modifier(AxisText()).fixedSize()
                    .frame(width: 0, alignment: minutes == 0 ? .trailing : minutes == 5 ? .leading : .center).offset(x: width * (1 - CGFloat(minutes) / 5))
            }
        }
    }

    private func summary(_ lines: [Line]) -> String {
        var parts = [now.isEmpty ? "No value now" : "Now \(now)"]
        for line in lines where !line.points.isEmpty {
            let values = line.points.map(\.value), name = lines.count > 1 ? "\(line.name): " : ""
            parts.append("\(name)average \(text(values.reduce(0, +) / Double(values.count))), highest \(text(values.max() ?? 0))")
        }
        let paused = track.moments.filter { $0.time >= begin && $0.condition == .paused }.count, off = track.moments.filter { $0.time >= begin && $0.condition == .off }.count
        if paused > 0 { parts.append("Paused for \(Say.duration(paused))") }
        if off > 0 { parts.append("Off for \(Say.duration(off))") }
        return parts.joined(separator: ". ")
    }
}

/// Charts makes its labels pale on its own; a named colour keeps them readable.
private struct AxisText: ViewModifier {
    func body(content: Content) -> some View { content.font(.system(size: 11)).monospacedDigit().foregroundStyle(Color(nsColor: .secondaryLabelColor)) }
}

/// The line under the mouse and what the chart says there. A view of its own, so that moving the mouse does not draw the charts again.
private struct ChartReading: View {
    let lines: [HistoryChart.Line], top: Double
    let text: (Double) -> String
    let track: ActivityHistory.Track, end: Date, pointer: ChartPointer, showsGaps: Bool
    @State private var label = CGSize.zero

    var body: some View {
        GeometryReader { space in
            let size = space.size
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let point) = phase { pointer.place = min(1, max(0, point.x / max(1, size.width))) } else { pointer.place = nil }
                }
                if let place = pointer.place { reading(place, size) } else if showsGaps { gaps(size) }
            }
        }
    }

    /// Says why there is no line, where there is room for the word.
    private func gaps(_ size: CGSize) -> some View {
        let begin = end.addingTimeInterval(-ActivityHistory.span)
        var found: [(condition: ActivityHistory.Condition, from: Date, to: Date)] = []
        for moment in track.moments where moment.time >= begin {
            if found.last?.condition == moment.condition { found[found.count - 1].to = moment.time } else { found.append((moment.condition, moment.time, moment.time)) }
        }
        return ForEach(Array(found.enumerated()), id: \.offset) { _, gap in
            let left = gap.from.timeIntervalSince(begin) / ActivityHistory.span * size.width, right = gap.to.timeIntervalSince(begin) / ActivityHistory.span * size.width
            if gap.condition != .on, right - left > 48 {
                Text(gap.condition == .paused ? "Paused" : "Off").font(.system(size: 12)).foregroundStyle(.secondary).position(x: (left + right) / 2, y: size.height / 2)
            }
        }
    }

    @ViewBuilder private func reading(_ place: CGFloat, _ size: CGSize) -> some View {
        let time = end.addingTimeInterval(-ActivityHistory.span * (1 - place)), found = lines.map { ($0, Self.nearest($0.points, time)) }, x = place * size.width
        Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 1, height: size.height).offset(x: x)
        ForEach(found, id: \.0.id) { line, point in
            if let point {
                Circle().fill(line.color).frame(width: 8, height: 8).padding(2).background(Color(nsColor: .windowBackgroundColor), in: Circle())
                    .position(x: point.time.timeIntervalSince(end.addingTimeInterval(-ActivityHistory.span)) / ActivityHistory.span * size.width, y: size.height * (1 - point.value / top))
            }
        }
        VStack(alignment: .leading, spacing: 2) {
            Text(time, format: .dateTime.hour().minute().second()).foregroundStyle(.secondary)
            if found.contains(where: { $0.1 != nil }) {
                ForEach(found, id: \.0.id) { line, point in
                    if let point {
                        HStack(spacing: 5) {
                            if lines.count > 1 { Capsule().fill(line.color).frame(width: 10, height: 3) }
                            Text(text(point.value)).fontWeight(.semibold)
                            if lines.count > 1 { Text(line.name.lowercased()).foregroundStyle(.secondary) }
                        }
                    }
                }
            } else { Text(missing(time)).fontWeight(.semibold) }
        }
        .font(.system(size: 11)).monospacedDigit().fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 1))
        .onGeometryChange(for: CGSize.self) { $0.size } action: { label = $0 }
        .offset(x: x + 10 + label.width > size.width ? x - 10 - label.width : x + 10, y: 4)
        .allowsHitTesting(false)
    }

    static func nearest(_ points: [HistoryChart.Point], _ time: Date) -> HistoryChart.Point? {
        points.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }.flatMap { abs($0.time.timeIntervalSince(time)) < 2.5 ? $0 : nil }
    }
    private func missing(_ time: Date) -> String {
        let moment = track.moments.min { abs($0.time.timeIntervalSince(time)) < abs($1.time.timeIntervalSince(time)) }
        guard let moment, abs(moment.time.timeIntervalSince(time)) < 2.5 else { return "Not measured" }
        switch moment.condition { case .off: return "Off"; case .paused: return "Paused"; case .on: return "Not measured" }
    }
}

// MARK: Logs

/// What QEMU, the tools and the start wrote, to read and to copy.
struct LogsSheet: View {
    let machine: Machine
    @Environment(\.dismiss) private var dismiss
    @State private var log = Log.start
    @State private var choice = LogLine.Choice.useful
    @State private var search = ""
    @State private var lines: [LogLine] = []
    @State private var isCut = false
    @State private var wasRead = false
    @State private var error: String?

    var body: some View {
        let shown = LogLine.shown(lines, choice, search: search)
        VStack(alignment: .leading, spacing: 14) {
            Text("Logs of \(machine.name)").font(.system(size: 20, weight: .semibold)).lineLimit(2)
            HStack(spacing: 12) {
                Picker("Log", selection: $log) { ForEach(Log.allCases, id: \.self) { Text(Self.title($0)).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer(minLength: 0)
                Picker("Lines", selection: $choice) {
                    Text("Messages").tag(LogLine.Choice.useful)
                    Text("Only problems").tag(LogLine.Choice.problems)
                    Text("Every line").tag(LogLine.Choice.everything)
                }.labelsHidden().fixedSize()
                SearchField(text: $search).frame(minWidth: 130, maxWidth: 210)
            }
            Text(about(log)).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LogText(lines: shown, search: search, log: log)
                .overlay { if shown.isEmpty, wasRead { Text(emptyText).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(30).allowsHitTesting(false) } }
                .overlay(Rectangle().strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1))
            Text(status(shown)).font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            HStack {
                Button("Show in Finder") { reveal() }
                Spacer()
                Button("Copy All") { copy(shown) }.disabled(shown.isEmpty).help("Copy the lines that are shown")
                Button("Save…") { save() }.help("Save all logs in one file for a bug report")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(24).frame(minWidth: 720, idealWidth: 880, maxWidth: .infinity, minHeight: 480, idealHeight: 640, maxHeight: .infinity)
        .task(id: log) { await follow() }
        .alert("The logs were not saved", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }

    private static func title(_ log: Log) -> String { switch log { case .start: "Start"; case .engine: "Engine"; case .tools: "Tools"; case .graphics: "Graphics" } }
    private func about(_ log: Log) -> String {
        switch log {
        case .start: "The checks before the last start, and all messages after it. If a VM does not start, the reason is here."
        case .engine: "Messages of the engine that runs \(machine.system.name), since the last start."
        case .tools: "Clipboard, shared folders and the size of the screen: what WVM and \(machine.system.tools) in \(machine.system.name) tell each other."
        case .graphics: "Messages of the 3D graphics, since the last start."
        }
    }

    private func follow() async {
        lines = []; wasRead = false
        var reader = LogReader(machine.vm, log)
        while !Task.isCancelled {
            let old = reader
            let (new, changed) = await Task.detached { var next = old; let changed = next.update(); return (next, changed) }.value
            guard !Task.isCancelled else { return }
            reader = new
            if changed { lines = new.lines; isCut = new.isCut }
            wasRead = true
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private var hidden: Int { choice == .useful ? lines.filter { $0.level == .noise }.count : 0 }
    private var emptyText: String {
        if lines.isEmpty { return "Nothing was written yet." }
        if !search.isEmpty { return "No line contains \u{201C}\(search)\u{201D}." }
        return choice == .problems ? "No problems in this log." : "Nothing here needs your attention."
    }
    private func status(_ shown: [LogLine]) -> String {
        let count = shown.filter { $0.level != .file }.count, all = lines.filter { $0.level != .file }.count
        guard all > 0 else { return " " }
        var text = count == all ? "\(all) \(all == 1 ? "line" : "lines")" : "\(count) of \(all) lines"
        if hidden > 0 { text += ". \(hidden) technical \(hidden == 1 ? "line is" : "lines are") hidden" }
        return text + (isCut ? ". This is the end of a long log" : "")
    }

    private func reveal() {
        let files = log.files(of: machine.vm).filter { FileManager.default.fileExists(atPath: $0.path) }
        if files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting([machine.vm.folder]) } else { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }
    private func copy(_ shown: [LogLine]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(shown.map { $0.text + "\n" }.joined(), forType: .string)
    }
    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(machine.name) logs.txt"
        panel.allowedContentTypes = [.plainText]
        panel.message = "One file with all logs, for a bug report. Your user name and home folder are not in it. Names of shared folders and disks can be."
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let vm = machine.vm
        Task {
            let result = await Task.detached { Result { try Data(vm.logReport().utf8).write(to: file, options: .atomic) } }.value
            if case .failure(let problem) = result { error = problem.localizedDescription }
        }
    }
}

/// The search field of macOS. SwiftUI has it for toolbars only.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = "Search"
        field.sendsSearchStringImmediately = true
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }
    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    @MainActor final class Coordinator: NSObject {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func changed(_ field: NSSearchField) { text.wrappedValue = field.stringValue }
    }
}

/// Many thousand lines that can be selected. It adds what is new, and stays at the end while the end is in view.
private struct LogText: NSViewRepresentable {
    let lines: [LogLine], search: String, log: Log

    private static let problem = Ink.dynamic(NSColor(srgbRed: 0.72, green: 0.11, blue: 0.09, alpha: 1), NSColor(srgbRed: 1, green: 0.50, blue: 0.46, alpha: 1))
    private static let warning = Ink.dynamic(NSColor(srgbRed: 0.53, green: 0.32, blue: 0, alpha: 1), NSColor(srgbRed: 0.96, green: 0.74, blue: 0.33, alpha: 1))
    private static let paragraph: NSParagraphStyle = { let style = NSMutableParagraphStyle(); style.headIndent = 16; style.paragraphSpacing = 2; return style }()

    @MainActor final class Coordinator { var lines: [LogLine] = [], search = "", log: Log?, starts: [Int] = [] }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.isRichText = false
        view.usesFontPanel = false
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.backgroundColor = .textBackgroundColor
        view.setAccessibilityLabel("Log")
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let old = context.coordinator
        guard let view = scroll.documentView as? NSTextView, let storage = view.textStorage, old.lines != lines || old.search != search || old.log != log else { return }
        let atEnd = old.log != log || scroll.contentView.bounds.maxY >= view.frame.height - 24
        // What is the same at the beginning stays, with the selection in it.
        let same = old.search == search && old.log == log ? zip(old.lines, lines).prefix { $0 == $1 }.count : 0
        let from = same < old.starts.count ? old.starts[same] : storage.length
        let new = NSMutableAttributedString()
        old.starts.removeLast(old.starts.count - same)
        for line in lines[same...] {
            old.starts.append(from + new.length)
            new.append(NSAttributedString(string: line.text + "\n", attributes: attributes(line.level)))
        }
        if !search.isEmpty { mark(new) }
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: from, length: storage.length - from), with: new)
        storage.endEditing()
        old.lines = lines; old.search = search; old.log = log
        if atEnd { DispatchQueue.main.async { view.scrollToEndOfDocument(nil) } }
    }

    private func attributes(_ level: LogLine.Level) -> [NSAttributedString.Key: Any] {
        let strong = level == .problem || level == .file
        let color: NSColor = switch level { case .problem: Self.problem; case .warning: Self.warning; case .noise: .secondaryLabelColor; case .normal, .file: .labelColor }
        return [.font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: strong ? .semibold : .regular), .foregroundColor: color, .paragraphStyle: Self.paragraph]
    }
    private func mark(_ text: NSMutableAttributedString) {
        let all = text.string as NSString
        var place = 0
        while place < all.length {
            let found = all.range(of: search, options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: place, length: all.length - place))
            guard found.length > 0 else { return }
            text.addAttributes([.backgroundColor: NSColor.findHighlightColor.withAlphaComponent(0.45), .foregroundColor: NSColor.labelColor], range: found)
            place = NSMaxRange(found)
        }
    }
}
