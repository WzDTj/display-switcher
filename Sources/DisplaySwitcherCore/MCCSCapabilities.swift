import Foundation

public struct MCCSCapabilities: Codable, Sendable, Equatable {
    public let raw: String
    public let model: String?
    public let mccsVersion: String?
    public let vcpFeatures: [String: [UInt16]]

    public init(raw: String, model: String?, mccsVersion: String?, vcpFeatures: [String: [UInt16]]) {
        self.raw = raw
        self.model = model
        self.mccsVersion = mccsVersion
        self.vcpFeatures = vcpFeatures
    }

    /// Supported values reported for VCP 0x60 (Input Select), in order.
    public var supportedInputValues: [UInt16] {
        vcpFeatures["60"] ?? []
    }

    public func supportedValues(forVCP code: UInt8) -> [UInt16]? {
        let key = String(format: "%02X", code)
        return vcpFeatures[key]
    }
}

public enum MCCSCapabilitiesParser {
    public static func parse(_ raw: String) -> MCCSCapabilities {
        let model = extractNamedGroup(named: "model", from: raw)
        let mccsVersion = extractNamedGroup(named: "mccs_ver", from: raw)
        var features: [String: [UInt16]] = [:]

        if let vcpBody = extractNamedGroup(named: "vcp", from: raw) {
            features = parseVCPBlock(vcpBody)
        }

        return MCCSCapabilities(
            raw: raw,
            model: model,
            mccsVersion: mccsVersion,
            vcpFeatures: features
        )
    }

    private static func extractNamedGroup(named key: String, from raw: String) -> String? {
        let needle = "\(key)("
        let lowerRaw = raw.lowercased()
        guard let range = lowerRaw.range(of: needle.lowercased()) else {
            return nil
        }

        let startIdx = range.upperBound
        var depth = 1
        var cursor = startIdx

        while cursor < raw.endIndex {
            let ch = raw[cursor]
            if ch == "(" {
                depth += 1
            } else if ch == ")" {
                depth -= 1
                if depth == 0 {
                    return String(raw[startIdx..<cursor]).trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            cursor = raw.index(after: cursor)
        }

        return nil
    }

    /// Parses tokens inside `vcp(...)`, such as `02 04 60(0F 11 1B) D6(01 04 05)`.
    private static func parseVCPBlock(_ body: String) -> [String: [UInt16]] {
        var result: [String: [UInt16]] = [:]
        var idx = body.startIndex

        while idx < body.endIndex {
            // Skip whitespace.
            while idx < body.endIndex && body[idx].isWhitespace {
                idx = body.index(after: idx)
            }
            guard idx < body.endIndex else { break }

            // Read VCP code hex token until whitespace or '('.
            let tokenStart = idx
            while idx < body.endIndex && !body[idx].isWhitespace && body[idx] != "(" && body[idx] != ")" {
                idx = body.index(after: idx)
            }
            let codeToken = String(body[tokenStart..<idx]).uppercased()

            // Skip optional spaces before '('
            var probeIdx = idx
            while probeIdx < body.endIndex && body[probeIdx].isWhitespace {
                probeIdx = body.index(after: probeIdx)
            }

            var values: [UInt16] = []
            if probeIdx < body.endIndex && body[probeIdx] == "(" {
                let groupStart = body.index(after: probeIdx)
                var depth = 1
                var cursor = groupStart
                while cursor < body.endIndex && depth > 0 {
                    if body[cursor] == "(" {
                        depth += 1
                    } else if body[cursor] == ")" {
                        depth -= 1
                    }
                    if depth > 0 {
                        cursor = body.index(after: cursor)
                    }
                }
                let valuesStr = String(body[groupStart..<cursor])
                values = valuesStr
                    .split(whereSeparator: { $0.isWhitespace })
                    .compactMap { UInt16($0, radix: 16) }
                idx = cursor < body.endIndex ? body.index(after: cursor) : cursor
            }

            if let codeByte = UInt8(codeToken, radix: 16) {
                let normalizedKey = String(format: "%02X", codeByte)
                result[normalizedKey] = values
            }
        }

        return result
    }
}
