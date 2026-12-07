import Foundation

public enum DisplaySwitcherError: Error, LocalizedError, Sendable {
    case ioAVServiceSymbolsUnavailable
    case noExternalDisplaysFound
    case ambiguousDisplays(count: Int, hint: String)
    case displayNotFound(query: String)
    case cannotOpenIOAVService(displayName: String, registryEntryID: UInt64)
    case i2cWriteFailed(vcp: UInt8, value: UInt16, ioReturn: Int32)
    case i2cReadFailed(vcp: UInt8, ioReturn: Int32)
    case invalidDDCReply(reason: String)
    case unsupportedVCP(vcp: UInt8)
    case invalidInputSource(raw: String)
    case invalidHexValue(raw: String)
    case configNotFound(path: String)
    case invalidConfig(reason: String)
    case toggleRequiresTwoInputs

    public var errorDescription: String? {
        switch self {
        case .ioAVServiceSymbolsUnavailable:
            return "Unable to resolve Apple Silicon IOAVService private IOKit symbols. Make sure you are running on Apple Silicon macOS."
        case .noExternalDisplaysFound:
            return "No external IOAVService displays found. Check your cable connection or run `display-switcher list --all` for diagnostics."
        case let .ambiguousDisplays(count, hint):
            return "Found \(count) external displays and no target display is configured. \(hint)"
        case let .displayNotFound(query):
            return "Target display matching '\(query)' was not found. Run `display-switcher list` to inspect available displays."
        case let .cannotOpenIOAVService(displayName, registryEntryID):
            return "Failed to open IOAVService for display '\(displayName)' (registryEntryID=0x\(String(registryEntryID, radix: 16))). If running in a sandboxed terminal, disable sandboxing."
        case let .i2cWriteFailed(vcp, value, ioReturn):
            return String(format: "IOAVServiceWriteI2C failed for VCP 0x%02X = 0x%04X (IOReturn=0x%08X).", vcp, value, UInt32(bitPattern: ioReturn))
        case let .i2cReadFailed(vcp, ioReturn):
            return String(format: "IOAVServiceReadI2C failed for VCP 0x%02X (IOReturn=0x%08X).", vcp, UInt32(bitPattern: ioReturn))
        case let .invalidDDCReply(reason):
            return "Invalid DDC/CI reply from display: \(reason)"
        case let .unsupportedVCP(vcp):
            return String(format: "Display reported VCP 0x%02X as unsupported.", vcp)
        case let .invalidInputSource(raw):
            return "Unknown input source '\(raw)'. Use a configured alias, standard name (dp1, dp2, hdmi1, hdmi2, usbc), or hex code (e.g. 0x0f, 0x11, 0x1b)."
        case let .invalidHexValue(raw):
            return "Invalid numeric/hex value '\(raw)'. Expected decimal (e.g. 15) or hex (e.g. 0x0f)."
        case let .configNotFound(path):
            return "Config file not found at \(path). Run `display-switcher init` to create one."
        case let .invalidConfig(reason):
            return "Invalid configuration: \(reason)"
        case .toggleRequiresTwoInputs:
            return "Toggle requires at least two inputs configured in config.json (or explicit `togglePair`). Run `display-switcher init`."
        }
    }
}
