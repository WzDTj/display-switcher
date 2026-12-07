import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct VCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vcp",
        abstract: "Low-level raw DDC/CI VCP read/write commands for debugging or non-standard monitors.",
        subcommands: [
            VCPGetCommand.self,
            VCPSetCommand.self
        ]
    )
}

struct VCPGetCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "get",
        abstract: "Read a raw VCP feature code from the target display."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Argument(help: "VCP feature code in hex or decimal (e.g. 0x60, 0x10).")
    var code: String

    func run() {
        do {
            let service = global.makeService()
            let codeByte = try InputSourceCatalog.parseUInt8(code)
            let (display, value) = try service.getRawVCP(code: codeByte, displayQuery: target.display)

            if global.json {
                struct VCPGetOutput: Encodable {
                    let display: DiscoveredDisplay
                    let vcp: VCPValue
                }
                try CLIOutput.printJSON(VCPGetOutput(display: display, vcp: value))
                return
            }

            let checksumNote = value.checksumValid ? "" : " [checksum warning]"
            print("Display : \(display.displayName)")
            print("VCP \(value.codeHex): current=\(value.currentHex) (\(value.current)), max=\(value.max), type=\(value.vcpType)\(checksumNote)")
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}

struct VCPSetCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "set",
        abstract: "Write a raw VCP feature code and value to the target display."
    )

    @OptionGroup var global: GlobalOptions
    @OptionGroup var target: DisplayTargetOptions

    @Argument(help: "VCP feature code in hex or decimal (e.g. 0x60, 0xF4).")
    var code: String

    @Argument(help: "16-bit value in hex or decimal (e.g. 0x0F, 0x11, 0x1B).")
    var value: String

    func run() {
        do {
            let service = global.makeService()
            let codeByte = try InputSourceCatalog.parseUInt8(code)
            let valueWord = try InputSourceCatalog.parseUInt16(value)
            let display = try service.setRawVCP(code: codeByte, value: valueWord, displayQuery: target.display)

            if global.json {
                struct VCPSetOutput: Encodable {
                    let display: DiscoveredDisplay
                    let code: UInt8
                    let value: UInt16
                }
                try CLIOutput.printJSON(VCPSetOutput(display: display, code: codeByte, value: valueWord))
                return
            }

            print(String(format: "Wrote VCP 0x%02X = 0x%04X to '%@'", codeByte, valueWord, display.displayName))
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}
