import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct SwitchCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "switch",
        abstract: "Switch the target display to a specific input source (alias, standard name, or hex code)."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Argument(help: "Input source alias (e.g. mac, other), standard name (dp1, hdmi1, usbc), or hex code (0x0f, 0x11, 0x1b).")
    var input: String

    @Option(name: .long, help: "Override VCP code for this switch (e.g. 0x60 or vendor VCP like 0xF4).")
    var vcp: String?

    func run() {
        do {
            let service = global.makeService()
            let vcpOverride = try vcp.map { try InputSourceCatalog.parseUInt8($0) }
            let result = try service.switchInput(
                targetRaw: input,
                displayQuery: target.display,
                vcpOverride: vcpOverride
            )

            if global.json {
                try CLIOutput.printJSON(result)
                return
            }

            print("Switched '\(result.display.displayName)' -> \(result.target.label)")
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}
