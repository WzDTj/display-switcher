import ArgumentParser
import DisplaySwitcherCore
import Foundation

@main
struct DisplaySwitcherCLI: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "display-switcher",
        abstract: "Switch external display input sources on Apple Silicon macOS via private IOKit IOAVService DDC/CI.",
        version: "0.1.0",
        subcommands: [
            ListCommand.self,
            ProbeCommand.self,
            InitCommand.self,
            SwitchCommand.self,
            ToggleCommand.self,
            VCPCommand.self
        ]
    )
}

struct GlobalOptions: ParsableArguments {
    @Flag(name: .long, help: "Output result as formatted JSON.")
    var json: Bool = false

    @Option(name: .long, help: "Custom path to config.json (default: ~/.config/display-switcher/config.json).")
    var config: String?

    func makeService() -> DisplaySwitcherService {
        DisplaySwitcherService(store: ConfigStore(configPathOverride: config))
    }
}

struct DisplayTargetOptions: ParsableArguments {
    @Option(name: [.short, .long], help: "Target display override (index, EDID fingerprint, product name, serial, or registry ID).")
    var display: String?
}

enum CLIOutput {
    static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(value)
        if let text = String(data: data, encoding: .utf8) {
            print(text)
        }
    }

    static func fail(_ error: Error, json: Bool) -> Never {
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if json {
            struct JSONError: Encodable {
                let ok = false
                let error: String
            }
            if let data = try? JSONEncoder().encode(JSONError(error: message)),
               let text = String(data: data, encoding: .utf8) {
                print(text)
            }
        } else {
            FileHandle.standardError.write(Data("Error: \(message)\n".utf8))
        }
        Darwin.exit(EXIT_FAILURE)
    }
}
