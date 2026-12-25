import Foundation
import WVMKit

setvbuf(stdout, nil, _IOLBF, 0)
var arguments = Array(CommandLine.arguments.dropFirst())
let wantsHelp = arguments.prefix { $0 != "--" }.contains { $0 == "--help" || $0 == "-h" }
if arguments.first == "--version" || arguments.first == "-v" { arguments = ["version"] }
let word = arguments.first { !$0.hasPrefix("-") }

func main() -> Int32 {
    // For start-vm, not for people: uefi-keys UEFI-VARS.fd FOLDER puts the certificates for Secure Boot into the UEFI settings.
    if arguments.count == 3, arguments[0] == "uefi-keys" {
        do { try SecureBoot.enroll(URL(fileURLWithPath: arguments[1]), certificates: URL(fileURLWithPath: arguments[2])); return 0 } catch { print(error.localizedDescription); return 1 }
    }
    guard let word else {
        if let option = arguments.first, !wantsHelp { complain("There is no option \(option). See: wvm --help"); return 64 }
        Help.overview()
        return 0
    }
    guard let command = commands.first(where: { $0.name == word }) else {
        complain("There is no command \(word)." + (Help.nearest(to: word).map { " Did you mean: wvm \($0)" } ?? " See: wvm --help"))
        return 64
    }
    if wantsHelp, command.name != "help" { Help.page(command); return 0 }
    do {
        arguments.remove(at: arguments.firstIndex(of: word)!)
        return try command.run(Input(command, arguments.filter { command.name != "help" || !$0.hasPrefix("-") }))
    } catch let error as UsageError {
        complain(error.message + " See: wvm " + (error.command.map { "help \($0)" } ?? "--help"))
        return 64
    } catch {
        complain(error.localizedDescription)
        return 1
    }
}
exit(main())
