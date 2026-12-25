import XCTest
@testable import wvm
@testable import WVMKit

final class CommandTests: XCTestCase {
    /// The examples in the help are what people copy, so they have to be right.
    func testExamplesInTheHelpAreValid() throws {
        for command in commands {
            XCTAssertFalse(command.examples.isEmpty, command.name)
            for (line, _) in command.examples {
                for part in line.components(separatedBy: " && ") {
                    var words = part.replacingOccurrences(of: "\"[^\"]*\"", with: "quoted", options: .regularExpression).split(separator: " ").map(String.init)
                    XCTAssertEqual(words.removeFirst(), "wvm", line)
                    let name = words.removeFirst(), used = try XCTUnwrap(commands.first { $0.name == name }, line)
                    let input = try Input(used, words)
                    for change in input.words where change.contains("=") { XCTAssertNoThrow(try SettingKey.find(String(change.split(separator: "=")[0])), line) }
                }
            }
        }
    }

    func testReadsOptions() throws {
        let logs = try XCTUnwrap(commands.first { $0.name == "logs" })
        let input = try Input(logs, ["office", "-n", "5", "pro", "-f"])
        XCTAssertEqual(input.words, ["office", "pro"]); XCTAssertEqual(input.options["--lines"], "5"); XCTAssertTrue(input.has("--follow"))
        XCTAssertEqual(try Input(logs, ["--lines=7"]).options["--lines"], "7"); XCTAssertEqual(try Input(logs, ["--", "-f"]).words, ["-f"])
        for wrong in [["-n"], ["--follow=1"], ["--color"]] { XCTAssertThrowsError(try Input(logs, wrong)) }
    }

    func testFindsTheCommandThatWasMeant() {
        for (typed, meant) in [("strat", "start"), ("statsu", "status"), ("bakcup", "backup"), ("Stop", "stop")] { XCTAssertEqual(Help.nearest(to: typed), meant) }
        XCTAssertNil(Help.nearest(to: "frobnicate"))
    }

    func testTableLinesUp() {
        var table = Table()
        table.add(["a", "one"]); table.add([("long name", Style(on: true).bold), ("two", { $0 })])
        XCTAssertEqual(table.lines().map { $0.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression) }, ["a          one", "long name  two"])
    }
}
