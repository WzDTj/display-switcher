import ArgumentParser
import DisplaySwitcherCore
import Foundation

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List detected displays, EDID metadata, and IOAVService status."
    )

    @OptionGroup var global: GlobalOptions

    @Flag(name: .long, help: "Include embedded/internal displays alongside external displays.")
    var all: Bool = false

    @Flag(name: [.short, .long], help: "Show full IORegistry path and extra technical details.")
    var verbose: Bool = false

    func run() {
        do {
            let service = global.makeService()
            let displays = try service.listDisplays(includeEmbedded: all)

            if global.json {
                try CLIOutput.printJSON(displays)
                return
            }

            if displays.isEmpty {
                print("No external IOAVService displays found.")
                print("Tip: Re-run with `--all` to inspect embedded display services, or verify your cable connection.")
                return
            }

            for display in displays {
                let status = display.canOpenIOAVService ? "OK" : "UNAVAILABLE"
                print("[\(display.index)] \(display.displayName)  (IOAVService: \(status))")
                if let edid = display.edid {
                    let serial = edid.preferredSerial ?? "N/A"
                    print("    EDID       : \(edid.fingerprint)  (Mfg=\(edid.manufacturerID), Product=\(edid.productCodeHex), Serial=\(serial))")
                } else {
                    print("    EDID       : Unavailable")
                }
                var meta: [String] = ["Location=\(display.location)", "Class=\(display.serviceClass)"]
                if let transport = display.transport {
                    meta.append("Transport=\(transport)")
                }
                if let cgID = display.cgDisplayID {
                    meta.append("CGDisplayID=\(cgID)")
                }
                print("    Metadata   : \(meta.joined(separator: ", "))")
                if verbose {
                    print("    EntryID    : \(display.registryEntryIDHex)")
                    print("    Path       : \(display.registryPath)")
                }
            }
        } catch {
            CLIOutput.fail(error, json: global.json)
        }
    }
}
