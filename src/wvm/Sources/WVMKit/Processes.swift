import Darwin
import Foundation
import os

/// What macOS says about running processes. A VM runs when a WVM process has the VM's folder as its working directory.
enum Processes {
    static func path(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    /// False too for a process that has ended and still waits for its parent to notice.
    static func isAlive(_ pid: pid_t) -> Bool { started(pid) != nil }

    /// The QEMU of WVM. It has no path any more when WVM.app was thrown away while Windows runs, but it keeps its name.
    static func isEngine(_ pid: pid_t) -> Bool {
        if let path = path(of: pid) { return path.hasSuffix("/MacOS/WVM") || path.hasSuffix("/MacOS/ChimeraVM") }
        var name = [CChar](repeating: 0, count: 64)
        return proc_name(pid, &name, UInt32(name.count)) > 0 && ["WVM", "ChimeraVM"].contains(String(cString: name))
    }

    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) } }
    }

    static func started(_ pid: pid_t) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec))
    }

    /// CPU time in seconds since the start, and memory in bytes.
    static func use(of pid: pid_t) -> (cpu: Double, memory: Int64)? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) } }
        guard result == 0, let memory = memory(of: pid) else { return nil }
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return (Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(base.denom) / 1e9, memory)
    }

    private static let counted = OSAllocatedUnfairLock(initialState: [pid_t: (bytes: Int64, time: Date)]())
    /// To count takes about 40 ms for a VM with 8 GB, so an answer stays good for five seconds.
    private static func memory(of pid: pid_t) -> Int64? {
        if let last = counted.withLock({ $0[pid] }), abs(last.time.timeIntervalSinceNow) < 5 { return last.bytes }
        guard let bytes = countMemory(of: pid) else { return nil }
        counted.withLock { all in all = all.filter { abs($0.value.time.timeIntervalSinceNow) < 5 }; all[pid] = (bytes, Date()) }
        return bytes
    }

    /// Every page once, whether it is in RAM, compressed or swapped out. Activity Monitor shows more for a VM: macOS counts a page of Windows'
    /// memory twice when both Windows and a device of the VM have used it.
    static func countMemory(of pid: pid_t) -> Int64? {
        var region = proc_regioninfo(), next: UInt64 = 0, pages: Int64 = 0
        let size = Int32(MemoryLayout<proc_regioninfo>.size)
        while proc_pidinfo(pid, PROC_PIDREGIONINFO, next, &region, size) == size {
            pages += Int64(region.pri_pages_dirtied) + Int64(region.pri_pages_swapped_out)
            next = region.pri_address + region.pri_size
        }
        guard errno == EINVAL else { return nil } // not the end of its memory: the process has ended while WVM counted
        return pages * Int64(getpagesize())
    }

    static func all() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let found = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return Array(pids.prefix(Int(max(0, found)))).filter { $0 > 0 }
    }

    /// Processes that have this file open.
    static func using(_ file: String) -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let bytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, file, 0, &pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return bytes > 0 ? Array(pids.prefix(Int(bytes) / MemoryLayout<pid_t>.size)).filter { $0 > 0 } : []
    }
}

/// Runs a program to its end and returns what it wrote.
@discardableResult
func run(_ program: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: program)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { throw WVMError("Cannot run \(program): \(error.localizedDescription)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}
