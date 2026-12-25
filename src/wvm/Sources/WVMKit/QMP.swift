import Darwin
import Foundation

/// QEMU's control socket. QEMU serves one client at a time, so connect, ask and let go.
public final class QMP {
    private let fd: Int32
    private var buffer = Data()

    public init(path: String, timeout: Int = 5) throws {
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw WVMError("Cannot open a socket: \(String(cString: strerror(errno)))") }
        var yes: Int32 = 1, wait = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        do {
            let end = Date().addingTimeInterval(Double(timeout))
            while try !Self.connect(fd, to: path) {
                let reason = errno // QEMU serves one client and a second one can wait. macOS refuses a third, which then asks again.
                guard reason == ECONNREFUSED, Date() < end else { throw WVMError("WVM does not answer (\(String(cString: strerror(reason)))).") }
                usleep(50_000)
            }
            guard try readObject()["QMP"] != nil else { throw WVMError("WVM gave an answer that is not QMP.") }
            try command("qmp_capabilities")
        } catch { close(fd); throw error }
    }

    deinit { close(fd) }

    /// A socket address holds 103 bytes; a longer path is reached from inside its folder.
    private static let folderLock = NSLock()
    private static func connect(_ fd: Int32, to path: String) throws -> Bool {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        var name = path, back: String?
        folderLock.lock()
        defer { if let back { FileManager.default.changeCurrentDirectoryPath(back) }; folderLock.unlock() }
        if name.utf8.count >= room {
            back = FileManager.default.currentDirectoryPath
            FileManager.default.changeCurrentDirectoryPath((path as NSString).deletingLastPathComponent)
            name = (path as NSString).lastPathComponent
        }
        withUnsafeMutablePointer(to: &address.sun_path) { $0.withMemoryRebound(to: CChar.self, capacity: room) { _ = strlcpy($0, name, room) } }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 } }
    }

    private func readObject() throws -> [String: Any] {
        while true {
            if let end = buffer.firstIndex(of: 10) {
                let line = Data(buffer[..<end])
                buffer = Data(buffer[(end + 1)...])
                if let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { return object }
                continue
            }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = recv(fd, &chunk, chunk.count, 0)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw WVMError(count == 0 ? "WVM closed the connection." : "WVM does not answer. Another program may be talking to it.") }
            buffer.append(contentsOf: chunk[0..<count])
        }
    }

    @discardableResult
    public func command(_ name: String, _ arguments: [String: Any] = [:]) throws -> Any? {
        var request: [String: Any] = ["execute": name]
        if !arguments.isEmpty { request["arguments"] = arguments }
        let data = try JSONSerialization.data(withJSONObject: request) + Data([10])
        let sent = data.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == data.count else { throw WVMError("WVM closed the connection.") }
        while true {
            let answer = try readObject()
            if let error = answer["error"] as? [String: Any] { throw WVMError("WVM refused \(name): \(error["desc"] ?? error)") }
            if let result = answer["return"] { return result } // anything else is an event
        }
    }
}
