import Darwin
import Foundation
import WVMKit

/// Colours only for a person who is looking: not in files, pipes, or with NO_COLOR set.
struct Style {
    let on: Bool
    static let out = Style(on: usable(STDOUT_FILENO)), err = Style(on: usable(STDERR_FILENO))
    static func usable(_ fd: Int32) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        return isatty(fd) == 1 && (environment["NO_COLOR"] ?? "").isEmpty && environment["TERM"] != "dumb"
    }
    private func wrap(_ code: String, _ text: String) -> String { on && !text.isEmpty ? "\u{1B}[\(code)m\(text)\u{1B}[0m" : text }
    func bold(_ text: String) -> String { wrap("1", text) }
    func dim(_ text: String) -> String { wrap("2", text) }
    func green(_ text: String) -> String { wrap("32", text) }
    func yellow(_ text: String) -> String { wrap("33", text) }
    func red(_ text: String) -> String { wrap("1;31", text) }
    func blue(_ text: String) -> String { wrap("34", text) }
}

/// Columns that line up. Widths are counted before colours are added.
struct Table {
    var rows: [[(text: String, style: (String) -> String)]] = []
    mutating func add(_ cells: [(String, (String) -> String)]) { rows.append(cells.map { (text: $0.0, style: $0.1) }) }
    mutating func add(_ cells: [String], _ style: @escaping (String) -> String = { $0 }) { add(cells.map { ($0, style) }) }
    func lines(indent: String = "", gap: Int = 2) -> [String] {
        let columns = rows.map(\.count).max() ?? 0
        let widths = (0..<columns).map { column in rows.map { $0.count > column ? $0[column].text.count : 0 }.max() ?? 0 }
        return rows.map { row in
            indent + row.enumerated().map { index, cell in
                cell.style(cell.text) + (index == row.count - 1 ? "" : String(repeating: " ", count: widths[index] - cell.text.count + gap))
            }.joined()
        }
    }
    func show(indent: String = "") { lines(indent: indent).forEach { print($0) } }
}

func complain(_ text: String) { FileHandle.standardError.write(Data((Style.err.red("wvm: ") + text + "\n").utf8)) }

/// A dot per second behind a message, while a person is looking.
final class Waiting {
    private var timer: DispatchSourceTimer?
    init(_ text: String) {
        print(text, terminator: "")
        fflush(stdout)
        guard isatty(STDOUT_FILENO) == 1 else { return }
        let timer = DispatchSource.makeTimerSource(queue: .global())
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { print(".", terminator: ""); fflush(stdout) }
        timer.resume()
        self.timer = timer
    }
    func end(_ text: String) { timer?.cancel(); timer = nil; print(" " + text) }
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}
