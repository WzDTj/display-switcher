import Foundation

public struct EDIDInfo: Codable, Sendable, Equatable {
    public let manufacturerID: String
    public let productCode: UInt16
    public let serialNumber: UInt32?
    public let alphanumericSerial: String?
    public let productName: String?
    public let manufactureYear: Int?
    public let manufactureWeek: Int?

    public init(
        manufacturerID: String,
        productCode: UInt16,
        serialNumber: UInt32? = nil,
        alphanumericSerial: String? = nil,
        productName: String? = nil,
        manufactureYear: Int? = nil,
        manufactureWeek: Int? = nil
    ) {
        self.manufacturerID = manufacturerID
        self.productCode = productCode
        self.serialNumber = serialNumber
        self.alphanumericSerial = alphanumericSerial
        self.productName = productName
        self.manufactureYear = manufactureYear
        self.manufactureWeek = manufactureWeek
    }

    public var productCodeHex: String {
        String(format: "0x%04X", productCode)
    }

    /// Best available serial string (prefers EDID alphanumeric serial over numeric 32-bit serial).
    public var preferredSerial: String? {
        if let alpha = alphanumericSerial, !alpha.isEmpty {
            return alpha
        }
        if let numeric = serialNumber, numeric != 0 {
            return String(numeric)
        }
        return nil
    }

    /// Stable identifier suitable for display matching in config.json.
    public var fingerprint: String {
        let code = String(format: "%04X", productCode)
        if let serial = preferredSerial {
            return "\(manufacturerID)-\(code)-\(serial)"
        }
        return "\(manufacturerID)-\(code)"
    }
}

public enum EDIDParser {
    private static let expectedHeader: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]

    public static func parse(_ data: Data) -> EDIDInfo? {
        guard data.count >= 128 else { return nil }
        let bytes = [UInt8](data.prefix(128))
        guard Array(bytes[0..<8]) == expectedHeader else { return nil }

        // Manufacturer ID: 2 bytes big-endian, 3 letters packed in 5 bits each (1='A' .. 26='Z').
        let mfgRaw = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])
        let c1 = decodeMfgChar((mfgRaw >> 10) & 0x1F)
        let c2 = decodeMfgChar((mfgRaw >> 5) & 0x1F)
        let c3 = decodeMfgChar(mfgRaw & 0x1F)
        let manufacturerID = "\(c1)\(c2)\(c3)"

        // Product code: 2 bytes little-endian.
        let productCode = UInt16(bytes[10]) | (UInt16(bytes[11]) << 8)

        // Serial number: 4 bytes little-endian.
        let rawSerial =
            UInt32(bytes[12]) |
            (UInt32(bytes[13]) << 8) |
            (UInt32(bytes[14]) << 16) |
            (UInt32(bytes[15]) << 24)
        let serialNumber: UInt32? = rawSerial == 0 ? nil : rawSerial

        let rawWeek = Int(bytes[16])
        let rawYear = Int(bytes[17])
        let manufactureWeek: Int? = (1...54).contains(rawWeek) ? rawWeek : nil
        let manufactureYear: Int? = rawYear > 0 ? (1990 + rawYear) : nil

        var productName: String?
        var alphanumericSerial: String?

        // 4 x 18-byte descriptor blocks starting at offset 54.
        for blockIndex in 0..<4 {
            let offset = 54 + blockIndex * 18
            if bytes[offset] == 0x00 && bytes[offset + 1] == 0x00 && bytes[offset + 2] == 0x00 {
                let tag = bytes[offset + 3]
                let textBytes = bytes[(offset + 5)..<(offset + 18)]
                if tag == 0xFC {
                    let parsed = decodeDescriptorString(textBytes)
                    if !parsed.isEmpty {
                        productName = parsed
                    }
                } else if tag == 0xFF {
                    let parsed = decodeDescriptorString(textBytes)
                    if !parsed.isEmpty {
                        alphanumericSerial = parsed
                    }
                }
            }
        }

        return EDIDInfo(
            manufacturerID: manufacturerID,
            productCode: productCode,
            serialNumber: serialNumber,
            alphanumericSerial: alphanumericSerial,
            productName: productName,
            manufactureYear: manufactureYear,
            manufactureWeek: manufactureWeek
        )
    }

    private static func decodeMfgChar(_ value: UInt16) -> Character {
        guard value >= 1 && value <= 26, let scalar = UnicodeScalar(64 + Int(value)) else {
            return "?"
        }
        return Character(scalar)
    }

    private static func decodeDescriptorString(_ slice: ArraySlice<UInt8>) -> String {
        var chars: [UInt8] = []
        for byte in slice {
            if byte == 0x0A || byte == 0x00 {
                break
            }
            if byte >= 0x20 && byte <= 0x7E {
                chars.append(byte)
            }
        }
        return String(bytes: chars, encoding: .ascii)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}
