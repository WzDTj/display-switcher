import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct ToggleCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "toggle",
        abstract: "Toggle between the two configured input sources (reads live VCP 0x60 first, falls back to local state)."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    func run() {
        do {
            let service = global.makeService()
            let result = try service.toggle(displayQuery: target.display)

            if global.json {
                try CLIOutput.printJSON(result)
                return
            }

            print("Toggled '\(result.display.displayName)' -> \(result.target.label) (decided via \(result.decisionSource))")
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}
