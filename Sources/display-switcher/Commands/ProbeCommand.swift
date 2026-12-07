import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct ProbeCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "probe",
        abstract: "Probe DDC/CI connectivity, current input source, MCCS capabilities, or pullback behavior.",
        subcommands: [
            ProbeInfoCommand.self,
            ProbePullbackCommand.self
        ],
        defaultSubcommand: ProbeInfoCommand.self
    )
}

struct ProbeInfoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Read current VCP 0x60 input source and MCCS capabilities (0xF3) from the target display."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Option(name: .long, help: "Override VCP code to probe (default: configured defaultVCP or 0x60).")
    var vcp: String?

    @Flag(name: .long, help: "Skip reading the MCCS capabilities string (0xF3).")
    var noCapabilities: Bool = false

    @Flag(name: .long, help: "Print the full raw MCCS capabilities string.")
    var rawCapabilities: Bool = false

    func run() {
        do {
            let service = global.makeService()
            let vcpByte = try vcp.map { try InputSourceCatalog.parseUInt8($0) }
            let report = try service.probe(
                displayQuery: target.display,
                vcpOverride: vcpByte,
                includeCapabilities: !noCapabilities
            )

            if global.json {
                try CLIOutput.printJSON(report)
                return
            }

            print("Display     : \(report.display.displayName) (\(report.display.fingerprint ?? report.display.registryEntryIDHex))")
            print("IOAVService : \(report.display.canOpenIOAVService ? "OK" : "UNAVAILABLE") [\(report.display.location)]")
            if let current = report.currentInput {
                let name = report.currentInputName ?? "Unknown"
                let checksumTag = current.checksumValid ? "" : " [checksum warning]"
                print("Current \(report.vcpCodeHex): \(current.currentHex) (\(name), max=\(current.max))\(checksumTag)")
            } else if let err = report.currentInputError {
                print("Current \(report.vcpCodeHex): Failed (\(err))")
            }

            if !noCapabilities {
                if let model = report.capabilitiesModel {
                    let ver = report.mccsVersion ?? "unknown"
                    print("MCCS Info   : model=\(model), mccs_ver=\(ver)")
                }
                if !report.supportedInputs.isEmpty {
                    print("Supported VCP 0x60 inputs declared by monitor:")
                    for option in report.supportedInputs {
                        print("  - \(option.hex)  \(option.name)")
                    }
                } else if let capErr = report.capabilitiesError {
                    print("Capabilities: Failed (\(capErr))")
                } else {
                    print("Capabilities: Read succeeded, but monitor did not enumerate VCP 0x60 values.")
                }

                if rawCapabilities, let raw = report.capabilitiesRaw {
                    print("Raw MCCS    : \(raw)")
                }
            }
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}

struct ProbePullbackCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "pullback",
        abstract: "Safely test switching away to another input, waiting, and pulling the display back via IOAVService."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Option(name: .long, help: "Input source to switch away to (alias, standard name like hdmi1/dp2, or hex like 0x11).")
    var to: String

    @Option(name: .long, help: "Input source to pull back to (optional if monitor reports current VCP 0x60 before switch).")
    var back: String?

    @Option(name: .long, help: "Seconds to stay on the other input before attempting pullback (default: 5).")
    var delay: Int = 5

    func run() {
        do {
            let service = global.makeService()
            if !global.json {
                print("Starting pullback diagnostic (switch to '\(to)', wait \(max(1, delay))s, then pull back)...")
            }
            let report = try service.probePullback(
                displayQuery: target.display,
                toRaw: to,
                backRaw: back,
                delaySeconds: delay
            )

            if global.json {
                try CLIOutput.printJSON(report)
                return
            }

            print("\nPullback Diagnostic Report")
            print("Display : \(report.display.displayName) (\(report.display.fingerprint ?? report.display.registryEntryIDHex))")
            print("Out     : \(report.targetOut.label)")
            print("Back    : \(report.targetBack.label)")
            print("Steps   :")
            for step in report.steps {
                let mark = step.success ? "PASS" : "FAIL"
                print("  [\(mark)] \(step.step): \(step.detail)")
            }
            print("\nVerdict : \(report.verdict.rawValue)")
            print("Advice  : \(report.recommendation)")
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}
