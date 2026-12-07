import Foundation

public struct InputTarget: Codable, Sendable, Equatable {
    public let alias: String?
    public let vcp: UInt8
    public let value: UInt16

    public init(alias: String? = nil, vcp: UInt8 = InputSourceCatalog.defaultVCPCode, value: UInt16) {
        self.alias = alias
        self.vcp = vcp
        self.value = value
    }

    public var vcpHex: String {
        String(format: "0x%02X", vcp)
    }

    public var valueHex: String {
        value <= 0xFF ? String(format: "0x%02X", value) : String(format: "0x%04X", value)
    }

    public var label: String {
        let standard = InputSourceCatalog.describe(vcp: vcp, value: value)
        if let alias, !alias.isEmpty {
            return "\(alias) [\(vcpHex)=\(valueHex), \(standard)]"
        }
        return "\(vcpHex)=\(valueHex) (\(standard))"
    }
}

public enum InputSourceCatalog {
    public static let defaultVCPCode: UInt8 = 0x60

    public static let standardNamesByCode: [UInt16: String] = [
        0x01: "VGA-1",
        0x02: "VGA-2",
        0x03: "DVI-1",
        0x04: "DVI-2",
        0x05: "Composite-1",
        0x06: "Composite-2",
        0x07: "S-Video-1",
        0x08: "S-Video-2",
        0x09: "Tuner-1",
        0x0A: "Tuner-2",
        0x0B: "Tuner-3",
        0x0C: "Component-1",
        0x0D: "Component-2",
        0x0E: "Component-3",
        0x0F: "DisplayPort-1",
        0x10: "DisplayPort-2",
        0x11: "HDMI-1",
        0x12: "HDMI-2",
        0x13: "HDMI-3",
        0x14: "HDMI-4",
        0x19: "USB-C / Alt-DP (0x19)",
        0x1A: "USB-C / Alt-DP-2 (0x1A)",
        0x1B: "USB-C / Thunderbolt",
        0x1C: "USB-C-2"
    ]

    public static let builtinAliases: [String: UInt16] = [
        "vga": 0x01,
        "vga1": 0x01,
        "vga2": 0x02,
        "dvi": 0x03,
        "dvi1": 0x03,
        "dvi2": 0x04,
        "dp": 0x0F,
        "dp1": 0x0F,
        "displayport": 0x0F,
        "displayport1": 0x0F,
        "dp2": 0x10,
        "displayport2": 0x10,
        "hdmi": 0x11,
        "hdmi1": 0x11,
        "hdmi2": 0x12,
        "hdmi3": 0x13,
        "hdmi4": 0x14,
        "usbc": 0x1B,
        "usb-c": 0x1B,
        "usbc1": 0x1B,
        "usb-c1": 0x1B,
        "typec": 0x1B,
        "type-c": 0x1B,
        "tb": 0x1B,
        "thunderbolt": 0x1B,
        "usbc2": 0x1C,
        "usb-c2": 0x1C
    ]

    public static func describe(vcp: UInt8 = defaultVCPCode, value: UInt16) -> String {
        if vcp == defaultVCPCode, let known = standardNamesByCode[value] {
            return known
        }
        return "Custom/Vendor"
    }

    public static func parseUInt8(_ raw: String) throws -> UInt8 {
        let value = try parseUInt16(raw)
        guard value <= UInt16(UInt8.max) else {
            throw DisplaySwitcherError.invalidHexValue(raw: raw)
        }
        return UInt8(value)
    }

    public static func parseUInt16(_ raw: String) throws -> UInt16 {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.hasPrefix("0x") {
            guard let parsed = UInt16(trimmed.dropFirst(2), radix: 16) else {
                throw DisplaySwitcherError.invalidHexValue(raw: raw)
            }
            return parsed
        }
        if let parsed = UInt16(trimmed, radix: 10) {
            return parsed
        }
        throw DisplaySwitcherError.invalidHexValue(raw: raw)
    }

    /// Resolves an input specification against configured aliases first, then built-in names, then hex/decimal numbers.
    public static func resolve(
        _ raw: String,
        configuredInputs: [String: ConfiguredInput] = [:],
        defaultVCP: UInt8 = defaultVCPCode
    ) throws -> InputTarget {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw DisplaySwitcherError.invalidInputSource(raw: raw)
        }

        // 1. Configured alias match (case-insensitive).
        if let match = configuredInputs.first(where: { $0.key.lowercased() == trimmed.lowercased() }) {
            let vcp = try match.value.resolvedVCP(defaultVCP: defaultVCP)
            let value = try match.value.resolvedValue()
            return InputTarget(alias: match.key, vcp: vcp, value: value)
        }

        // 2. Built-in standard alias match (dp1, hdmi1, usbc, ...).
        let normalized = trimmed.lowercased()
        if let code = builtinAliases[normalized] {
            return InputTarget(alias: nil, vcp: defaultVCP, value: code)
        }

        // 3. Explicit hex or decimal numeric code.
        if let parsed = try? parseUInt16(trimmed) {
            return InputTarget(alias: nil, vcp: defaultVCP, value: parsed)
        }

        throw DisplaySwitcherError.invalidInputSource(raw: raw)
    }
}
