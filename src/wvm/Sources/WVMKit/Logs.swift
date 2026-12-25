import Foundation

/// What the last run of a VM wrote. A new start begins these files again.
public enum Log: String, CaseIterable, Sendable {
    /// The checks before the start, and then everything the engine says.
    case start
    case engine, tools, graphics

    public func files(of vm: VM) -> [URL] {
        guard self == .graphics else { return [vm.logs.appendingPathComponent(rawValue + ".log")] }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: vm.logs.path)) ?? []
        return names.filter { $0.hasPrefix("WVM_") && $0.hasSuffix(".log") }.sorted().map { vm.logs.appendingPathComponent($0) }
    }
}

public struct LogLine: Equatable, Sendable {
    /// `noise` says something only to those who write the engine. `file` is the name of the file that the lines below it come from.
    public enum Level: Sendable { case noise, normal, warning, problem, file }
    public let text: String, level: Level

    init(_ text: String, _ level: Level) { self.text = text; self.level = level }
    public init(_ text: String) { self.init(text, Self.level(of: text)) }

    /// Counters of the engine, and what the graphics say at every start about functions that only Windows has.
    private static let noise = ["[hvdbt-", "AERO-PIPELINE-COMPILE", "AERO-SHADER-CREATE", "D3DKMTOpenAdapterFromLuid: Not available", "Failed to open D3DKMT adapter",
                                "SetupFPU: not supported", "External memory features not supported", "[mvk-info]", "IMKClient", "IMKInputSession", "IMKCFRunLoop",
                                "vim-hgfs: op=", "vim-hgfs: CREATE_SESSION", "vim-vmport: enqueue"]
    private static let bad = ["error", "failed", "failure", "fatal", "cannot", "can't", "could not", "couldn't", "abort", "assertion", "panic", "no progress", "no space", "is missing", "denied", "crash"]

    static func level(of line: String) -> Level {
        if noise.contains(where: line.contains) || line.contains("hvdbt: vCPU ") && line.contains(" joins at rip") { return .noise }
        // The graphics card: a line per thing it did, and some that say what it could not draw.
        if line.hasPrefix("VMVGA-"), !line.contains("failed") { return ["FAIL", "DROP", "REJECT"].contains(where: line.contains) ? .warning : .noise }
        // Who writes also says how bad it is: DXVK, MoltenVK, start-vm and QEMU, whose errors have only its name in front.
        if line.hasPrefix("ERROR: ") || line.hasPrefix("err:") || line.contains("[mvk-error]") { return .problem }
        if line.hasPrefix("warn:") || line.contains("[mvk-warn]") { return .warning }
        if line.hasPrefix("info:") || line.contains("wvm-tools: sharing ") { return .normal }
        if let name = ["WVM: ", "qemu-system-x86_64: ", "qemu-img: "].first(where: line.hasPrefix) {
            let rest = line.dropFirst(name.count)
            return rest.hasPrefix("info: ") ? .normal : rest.hasPrefix("warning: ") || rest.hasPrefix("terminating on signal") ? .warning : .problem
        }
        let small = line.lowercased()
        return bad.contains(where: small.contains) ? .problem : small.contains("warning") ? .warning : .normal
    }

    public enum Choice: Sendable, CaseIterable { case useful, problems, everything }

    /// The lines to show. The name of a file stays only when a line below it does.
    public static func shown(_ lines: [LogLine], _ choice: Choice, search: String = "") -> [LogLine] {
        var shown: [LogLine] = [], file: LogLine?
        for line in lines {
            if line.level == .file { file = line; continue }
            switch choice {
            case .useful: if line.level == .noise { continue }
            case .problems: if line.level != .problem, line.level != .warning { continue }
            case .everything: break
            }
            guard search.isEmpty || line.text.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) != nil else { continue }
            if let name = file { shown.append(name); file = nil }
            shown.append(line)
        }
        return shown
    }
}

/// The end of a file that may grow. Only what is new is read again.
struct LogTail: Sendable {
    let file: URL, limit: Int
    private(set) var lines: [LogLine] = []
    /// The file has more lines than these.
    private(set) var isCut = false
    /// `place` is where the next line begins. `before` are the bytes in front of it: when they differ, a new run has written the file again.
    private var place: UInt64 = 0, before = Data(), held = 0, hasOpenLine = false

    init(_ file: URL, limit: Int) { self.file = file; self.limit = max(1, limit) }

    /// True when `lines` changed.
    mutating func update() -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let size = try? handle.seekToEnd() else {
            defer { self = LogTail(file, limit: limit) }
            return !lines.isEmpty
        }
        defer { try? handle.close() }
        let old = lines
        if size < place || size - place > UInt64(limit) || held > 2 * limit || !continues(handle) { start(at: size, handle) }
        guard size > place, (try? handle.seek(toOffset: place)) != nil, let data = try? handle.read(upToCount: Int(size - place)) else { return lines != old }
        if hasOpenLine { lines.removeLast(); hasOpenLine = false }
        let end = data.lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex, whole = data[..<end], rest = data[end...]
        lines += Self.lines(in: whole)
        if !rest.isEmpty { lines += Self.lines(in: rest); hasOpenLine = true } // a program that crashed does not end its last line
        place += UInt64(whole.count)
        held += whole.count
        before = Data((before + whole.suffix(64)).suffix(64))
        return lines != old
    }

    private func continues(_ handle: FileHandle) -> Bool {
        guard !before.isEmpty else { return true }
        return (try? handle.seek(toOffset: place - UInt64(before.count))) != nil && (try? handle.read(upToCount: before.count)) == before
    }

    /// Begins with the first complete line of the last `limit` bytes.
    private mutating func start(at size: UInt64, _ handle: FileHandle) {
        lines = []; before = Data(); held = 0; hasOpenLine = false; place = 0; isCut = false
        guard size > UInt64(limit) else { return }
        place = size - UInt64(limit)
        isCut = true
        // From one byte earlier, or a line that begins right here would be lost.
        guard (try? handle.seek(toOffset: place - 1)) != nil, let data = try? handle.read(upToCount: limit + 1), let end = data.firstIndex(of: 10), end + 1 < data.endIndex else { return }
        place += UInt64(end - data.startIndex)
    }

    /// No line of a person has thousands of letters; one that does would hold up the view.
    static func lines(in data: Data) -> [LogLine] {
        guard !data.isEmpty else { return [] }
        var parts = data.split(separator: 10, omittingEmptySubsequences: false)
        if data.last == 10 { parts.removeLast() }
        return parts.map { part in
            let text = String(decoding: part.prefix(4000), as: UTF8.self) + (part.count > 4000 ? "…" : "")
            return LogLine(String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 == "\t" || $0.value >= 32 && $0.value != 127 })))
        }
    }
}

/// One log for a view that looks at it again and again.
public struct LogReader: Sendable {
    public let vm: VM, log: Log
    private var tails: [LogTail] = [], limit: Int
    public init(_ vm: VM, _ log: Log, limit: Int = 1 << 20) { self.vm = vm; self.log = log; self.limit = limit }

    /// Reads what is new. True when `lines` changed.
    public mutating func update() -> Bool {
        let files = log.files(of: vm), other = files != tails.map(\.file)
        if other { tails = files.map { file in tails.first { $0.file == file } ?? LogTail(file, limit: limit) } }
        var changed = other
        for index in tails.indices where tails[index].update() { changed = true }
        return changed
    }
    public var isCut: Bool { tails.contains(where: \.isCut) }
    public var lines: [LogLine] {
        tails.count == 1 ? tails[0].lines : tails.flatMap { $0.lines.isEmpty ? [] : [LogLine($0.file.lastPathComponent, .file)] + $0.lines }
    }
}

extension VM {
    /// The logs as one text for a bug report, without the name and the home folder of the person.
    public func logReport(now: Date = Date()) -> String {
        let system = ProcessInfo.processInfo.operatingSystemVersion, settings = try? settings()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        // Only these: other settings name files, folders and ports of the person.
        let keys = ["RAM_MB", "CPU", "ENGINE", "GPU_3D", "SCREEN", "FULLSCREEN", "NETWORK", "SOUND", "CLIPBOARD"]
        var text = """
        Logs of \(name)
        Saved: \(Text.date(now))
        WVM: \(version ?? "unknown version")
        Mac: \(MacChip.this.name), \(ProcessInfo.processInfo.physicalMemory >> 30) GB, macOS \(system.majorVersion).\(system.minorVersion).\(system.patchVersion)
        Settings: \(keys.compactMap { key in settings?[key].map { "\(key)=\($0)" } }.joined(separator: " "))

        """
        for log in Log.allCases {
            for file in log.files(of: self) {
                var tail = LogTail(file, limit: 4 << 20)
                _ = tail.update()
                text += "\n===== \(file.lastPathComponent)\(tail.isCut ? " (only the end)" : "") =====\n"
                text += tail.lines.isEmpty ? "(empty)\n" : tail.lines.map { $0.text + "\n" }.joined()
            }
        }
        return LogPrivacy().clean(text)
    }
}

/// Takes the person out of a text: the home folder becomes ~, the user name "user".
struct LogPrivacy {
    var home = NSHomeDirectory(), names = [NSUserName(), NSFullUserName()]

    func clean(_ text: String) -> String {
        var text = text
        func replace(_ pattern: String, _ new: String) { text = text.replacingOccurrences(of: pattern, with: new, options: [.regularExpression, .caseInsensitive]) }
        let homes = Set([home, URL(fileURLWithPath: home).resolvingSymlinksInPath().path]).filter { $0.count > 1 }
        for home in homes.sorted(by: { $0.count > $1.count }) { replace(NSRegularExpression.escapedPattern(for: home) + #"(?![\p{L}\p{N}_.-])"#, "~") }
        // Whole words only: the name "al" is also in "all". The full name first, it may contain the short one.
        for name in names.sorted(by: { $0.count > $1.count }) where name.count > 1 {
            replace(#"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}])"#, "user")
        }
        replace(#"/Users/(?!Shared\b)[^/\s"']+"#, "/Users/user") // other people on this Mac
        return text
    }
}
