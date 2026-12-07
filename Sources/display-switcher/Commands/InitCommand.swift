import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct InitCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "init",
        abstract: "Interactive setup wizard to bind your secondary display and configure two input sources."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Option(name: .long, help: "Alias name for the first input (non-interactive mode or default override, e.g. mac).")
    var firstAlias: String?

    @Option(name: .long, help: "Value for the first input (e.g. usbc, dp1, 0x1b).")
    var firstValue: String?

    @Option(name: .long, help: "Alias name for the second input (e.g. pc).")
    var secondAlias: String?

    @Option(name: .long, help: "Value for the second input (e.g. hdmi1, dp2, 0x11).")
    var secondValue: String?

    @Option(name: .long, help: "Default VCP code (default: 0x60).")
    var vcp: String = "0x60"

    @Flag(name: .long, help: "Overwrite existing config without asking.")
    var force: Bool = false

    func run() {
        do {
            let service = global.makeService()
            let defaultVCPByte = try InputSourceCatalog.parseUInt8(vcp)
            let displays = try service.listDisplays(includeEmbedded: false)

            guard !displays.isEmpty else {
                throw DisplaySwitcherError.noExternalDisplaysFound
            }

            let nonInteractive = (firstAlias != nil && firstValue != nil && secondAlias != nil && secondValue != nil)

            if FileManager.default.fileExists(atPath: service.store.configURL.path) && !force && !nonInteractive {
                print("Config already exists at \(service.store.configURL.path).")
                let answer = prompt("Overwrite existing config? [y/N]: ")
                guard answer.lowercased() == "y" || answer.lowercased() == "yes" else {
                    print("Aborted.")
                    return
                }
            }

            // 1. Choose target display.
            let selectedDisplay: DiscoveredDisplay
            if let query = target.display {
                selectedDisplay = try DisplayDiscovery.matchDisplay(in: displays, query: query)
            } else if displays.count == 1 || nonInteractive {
                selectedDisplay = displays[0]
            } else {
                print("Detected external displays:")
                for d in displays {
                    print("  [\(d.index)] \(d.displayName)  (\(d.fingerprint ?? d.registryEntryIDHex))")
                }
                let rawIdx = prompt("Select secondary display index [0]: ")
                let query = rawIdx.isEmpty ? "0" : rawIdx
                selectedDisplay = try DisplayDiscovery.matchDisplay(in: displays, query: query)
            }

            // 2. Probe display in interactive mode to show current input and MCCS supported inputs.
            var detectedCurrentHex: String?
            var supportedInputs: [ProbeInputOption] = []
            if !nonInteractive {
                print("\nSelected display: \(selectedDisplay.displayName) (\(selectedDisplay.fingerprint ?? selectedDisplay.registryEntryIDHex))")
                print("Probing DDC/CI capabilities...")
                if let report = try? service.probe(
                    displayQuery: String(selectedDisplay.index),
                    vcpOverride: defaultVCPByte,
                    includeCapabilities: true
                ) {
                    if let cur = report.currentInput {
                        detectedCurrentHex = cur.currentHex
                        print("  Current \(report.vcpCodeHex) : \(cur.currentHex) (\(report.currentInputName ?? "Unknown"))")
                    } else if let err = report.currentInputError {
                        print("  Current \(report.vcpCodeHex) : Could not read (\(err))")
                    }
                    supportedInputs = report.supportedInputs
                    if !supportedInputs.isEmpty {
                        print("  Monitor-reported inputs:")
                        for opt in supportedInputs {
                            print("    - \(opt.hex)  \(opt.name)")
                        }
                    }
                }
            }

            // 3. Collect two input aliases & values.
            let alias1: String
            let value1Raw: String
            let alias2: String
            let value2Raw: String

            if nonInteractive {
                alias1 = firstAlias!
                value1Raw = firstValue!
                alias2 = secondAlias!
                value2Raw = secondValue!
            } else {
                let suggested1 = detectedCurrentHex ?? supportedInputs.first?.hex ?? "0x0F"
                let suggested2 = supportedInputs.first(where: { $0.hex.lowercased() != suggested1.lowercased() })?.hex ?? "0x11"

                let inAlias1 = prompt("\nFirst input alias (this Mac) [mac]: ")
                alias1 = inAlias1.isEmpty ? "mac" : inAlias1
                let inVal1 = prompt("First input value (alias like dp1/hdmi1/usbc or hex) [\(suggested1)]: ")
                value1Raw = inVal1.isEmpty ? suggested1 : inVal1

                let inAlias2 = prompt("Second input alias (other computer) [other]: ")
                alias2 = inAlias2.isEmpty ? "other" : inAlias2
                let inVal2 = prompt("Second input value (alias like dp1/hdmi1/usbc or hex) [\(suggested2)]: ")
                value2Raw = inVal2.isEmpty ? suggested2 : inVal2
            }

            // Validate inputs resolve cleanly.
            let target1 = try InputSourceCatalog.resolve(value1Raw, defaultVCP: defaultVCPByte)
            let target2 = try InputSourceCatalog.resolve(value2Raw, defaultVCP: defaultVCPByte)

            let config = AppConfig(
                display: DisplaySelector(from: selectedDisplay),
                defaultVCP: String(format: "0x%02X", defaultVCPByte),
                inputs: [
                    alias1: ConfiguredInput(value: target1.valueHex),
                    alias2: ConfiguredInput(value: target2.valueHex)
                ],
                togglePair: [alias1, alias2],
                timing: .default
            )

            try service.store.saveConfig(config)

            if global.json {
                struct InitOutput: Encodable {
                    let configPath: String
                    let config: AppConfig
                }
                try CLIOutput.printJSON(InitOutput(configPath: service.store.configURL.path, config: config))
                return
            }

            print("\nSaved configuration to \(service.store.configURL.path)")
            print("  Display : \(selectedDisplay.displayName) (\(selectedDisplay.fingerprint ?? selectedDisplay.registryEntryIDHex))")
            print("  \(alias1) -> \(target1.valueHex) (\(InputSourceCatalog.describe(vcp: defaultVCPByte, value: target1.value)))")
            print("  \(alias2) -> \(target2.valueHex) (\(InputSourceCatalog.describe(vcp: defaultVCPByte, value: target2.value)))")
            print("\nNext step: verify two-way switching with:")
            print("  display-switcher probe pullback --to \(alias2) --back \(alias1) --delay 5")
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }

    private func prompt(_ message: String) -> String {
        FileHandle.standardOutput.write(Data(message.utf8))
        return readLine()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
