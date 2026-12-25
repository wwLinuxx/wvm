import Foundation
import WVMKit

struct Option { let name: String, value: String?, about: String }

struct Command {
    let name: String, group: String, arguments: String, about: String
    var options: [Option] = []
    var details: [String] = []
    var examples: [(String, String)] = []
    let run: (Input) throws -> Int32
}

struct UsageError: Error { let message: String, command: String? }

/// The words behind the command, sorted into options and the rest.
struct Input {
    let command: Command, words: [String], options: [String: String]
    func has(_ name: String) -> Bool { options[name] != nil }

    init(_ command: Command, _ arguments: [String]) throws {
        var words: [String] = [], options: [String: String] = [:], rest = arguments[...]
        while let word = rest.popFirst() {
            if word == "--" { words += rest; break }
            guard word.hasPrefix("-"), word != "-" else { words.append(word); continue }
            let parts = word.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let option = command.options.first(where: { $0.name.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains(parts[0]) }) else {
                throw UsageError(message: "\(command.name) has no option \(parts[0]).", command: command.name)
            }
            let key = option.name.split(separator: ",").last!.trimmingCharacters(in: .whitespaces)
            if option.value == nil {
                guard parts.count == 1 else { throw UsageError(message: "\(key) takes no value.", command: command.name) }
                options[key] = ""
            } else {
                guard let value = parts.count == 2 ? parts[1] : rest.popFirst(), !value.isEmpty else { throw UsageError(message: "\(key) needs a value: \(key) \(option.value!)", command: command.name) }
                options[key] = value
            }
        }
        (self.command, self.words, self.options) = (command, words, options)
    }

    /// All words together are a part of the VM's name, so that it needs no quotes.
    func vm(_ words: [String]? = nil) throws -> VM { try Home.find().vm(named: (words ?? self.words).joined(separator: " ")) }
}

enum Help {
    static func overview() {
        let s = Style.out
        print("\(s.bold("wvm")) runs ordinary amd64 Windows and Linux on this Mac.\n")
        print("\(s.bold("Usage"))  wvm COMMAND [VM] [options]\n")
        var groups: [String] = []
        for command in commands where !groups.contains(command.group) { groups.append(command.group) }
        let width = commands.map(\.name.count).max() ?? 0
        for group in groups {
            print(s.bold(group))
            for command in commands where command.group == group {
                print("  " + s.blue(command.name) + String(repeating: " ", count: width - command.name.count + 3) + command.about)
            }
            print()
        }
        print(s.bold("Examples"))
        var table = Table()
        for (line, about) in [("wvm start", "start the only VM"), ("wvm stop office", "shut down the VM with \"office\" in its name"), ("wvm set CPU=8 RAM=12G", "change two settings"), ("wvm help backup", "how backups work")] {
            table.add([(line, { $0 }), (about, s.dim)])
        }
        table.show(indent: "  ")
        print("\nVM is a part of the VM's name. Leave it out when there is only one VM.")
        print("The VMs are in \(short(Home.find().folder.path)). Set WVM_HOME to use another folder.")
    }

    static func page(_ command: Command) {
        let s = Style.out
        print("\(s.bold("wvm " + command.name))  \(command.about)\n")
        print("\(s.bold("Usage"))  wvm \(command.name)\(command.arguments.isEmpty ? "" : " " + command.arguments)")
        for paragraph in command.details { print("\n" + paragraph) }
        if !command.options.isEmpty {
            print("\n" + s.bold("Options"))
            var table = Table()
            for option in command.options { table.add([(option.name + (option.value.map { " " + $0 } ?? ""), s.blue), (option.about, { $0 })]) }
            table.show(indent: "  ")
        }
        if !command.examples.isEmpty {
            print("\n" + s.bold("Examples"))
            var table = Table()
            for (line, about) in command.examples { table.add(about.isEmpty ? [(line, { $0 })] : [(line, { $0 }), (about, s.dim)]) }
            table.show(indent: "  ")
        }
    }

    /// The command that was probably meant.
    static func nearest(to word: String) -> String? {
        let best = commands.map { ($0.name, distance(word.lowercased(), $0.name)) }.min { $0.1 < $1.1 }
        return best.flatMap { $0.1 <= (word.count < 4 ? 1 : 2) ? $0.0 : nil }
    }
    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        var row = Array(0...b.count)
        for i in 0..<a.count {
            var last = row[0]
            row[0] = i + 1
            for j in 0..<b.count { (last, row[j + 1]) = (row[j + 1], min(row[j + 1] + 1, row[j] + 1, last + (a[i] == b[j] ? 0 : 1))) }
        }
        return row[b.count]
    }
}

func short(_ path: String) -> String { Text.path(path) }
