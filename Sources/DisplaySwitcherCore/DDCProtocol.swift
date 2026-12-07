import CIOAVService
import Foundation
import IOKit

public struct DDCTimingOptions: Codable, Sendable, Equatable {
    public var writeRetries: Int
    public var writeRepeats: Int
    public var writeDelayMs: Int
    public var readDelayMs: Int
    public var readRetries: Int
    public var retryDelayMs: Int

    public static let `default` = DDCTimingOptions(
        writeRetries: 3,
        writeRepeats: 2,
        writeDelayMs: 15,
        readDelayMs: 45,
        readRetries: 4,
        retryDelayMs: 30
    )

    public init(
        writeRetries: Int = 3,
        writeRepeats: Int = 2,
        writeDelayMs: Int = 15,
        readDelayMs: Int = 45,
        readRetries: Int = 4,
        retryDelayMs: Int = 30
    ) {
        self.writeRetries = max(1, writeRetries)
        self.writeRepeats = max(1, writeRepeats)
        self.writeDelayMs = max(0, writeDelayMs)
        self.readDelayMs = max(10, readDelayMs)
        self.readRetries = max(1, readRetries)
        self.retryDelayMs = max(0, retryDelayMs)
    }
}

public struct VCPValue: Codable, Sendable, Equatable {
    public let code: UInt8
    public let current: UInt16
    public let max: UInt16
    public let vcpType: UInt8
    public let checksumValid: Bool

    public init(code: UInt8, current: UInt16, max: UInt16, vcpType: UInt8 = 0, checksumValid: Bool = true) {
        self.code = code
        self.current = current
        self.max = max
        self.vcpType = vcpType
        self.checksumValid = checksumValid
    }

    public var codeHex: String {
        String(format: "0x%02X", code)
    }

    public var currentHex: String {
        current <= 0xFF ? String(format: "0x%02X", current) : String(format: "0x%04X", current)
    }
}

public protocol DDCTransport: Sendable {
    func writeI2C(chipAddress: UInt32, offset: UInt32, data: [UInt8]) -> IOReturn
    func readI2C(chipAddress: UInt32, offset: UInt32, length: Int) -> (status: IOReturn, data: [UInt8])
}

public final class IOAVServiceDDCTransport: DDCTransport, @unchecked Sendable {
    private let handle: IOAVServiceHandle

    public init(handle: IOAVServiceHandle) {
        self.handle = handle
    }

    public func writeI2C(chipAddress: UInt32, offset: UInt32, data: [UInt8]) -> IOReturn {
        data.withUnsafeBufferPointer { ptr in
            guard let baseAddress = ptr.baseAddress else { return kIOReturnBadArgument }
            return ds_ioavservice_write_i2c(
                handle.rawHandle,
                chipAddress,
                offset,
                baseAddress,
                UInt32(data.count)
            )
        }
    }

    public func readI2C(chipAddress: UInt32, offset: UInt32, length: Int) -> (status: IOReturn, data: [UInt8]) {
        var buffer = [UInt8](repeating: 0, count: length)
        let status = buffer.withUnsafeMutableBufferPointer { ptr -> IOReturn in
            guard let baseAddress = ptr.baseAddress else { return kIOReturnBadArgument }
            return ds_ioavservice_read_i2c(
                handle.rawHandle,
                chipAddress,
                offset,
                baseAddress,
                UInt32(length)
            )
        }
        return (status, buffer)
    }
}

public enum DDCProtocol {
    public static let chipAddress: UInt32 = 0x37
    public static let dataAddress: UInt32 = 0x51
    public static let writeChecksumSeed: UInt8 = 0x6E // 0x37 << 1
    public static let readChecksumSeed: UInt8 = 0x50  // DDC/CI 1.1 virtual host address

    public static func computeWriteChecksum(payload: [UInt8]) -> UInt8 {
        var chk = writeChecksumSeed ^ UInt8(dataAddress & 0xFF)
        for byte in payload {
            chk ^= byte
        }
        return chk
    }

    public static func computeReadChecksum(bytes: ArraySlice<UInt8>) -> UInt8 {
        var chk = readChecksumSeed
        for byte in bytes {
            chk ^= byte
        }
        return chk
    }

    /// Builds a DDC/CI Set VCP Feature (0x03) payload (excluding chipAddress 0x37 and offset 0x51).
    public static func buildSetVCPPacket(vcp: UInt8, value: UInt16) -> [UInt8] {
        let hi = UInt8((value >> 8) & 0xFF)
        let lo = UInt8(value & 0xFF)
        let body: [UInt8] = [0x84, 0x03, vcp, hi, lo]
        return body + [computeWriteChecksum(payload: body)]
    }

    /// Builds a DDC/CI Get VCP Feature (0x01) payload.
    public static func buildGetVCPPacket(vcp: UInt8) -> [UInt8] {
        let body: [UInt8] = [0x82, 0x01, vcp]
        return body + [computeWriteChecksum(payload: body)]
    }

    /// Builds a DDC/CI Capabilities Request (0xF3) payload.
    public static func buildCapabilitiesRequestPacket(offset: UInt16) -> [UInt8] {
        let hi = UInt8((offset >> 8) & 0xFF)
        let lo = UInt8(offset & 0xFF)
        let body: [UInt8] = [0x83, 0xF3, hi, lo]
        return body + [computeWriteChecksum(payload: body)]
    }

    /// Parses an 11-byte DDC/CI VCP Feature Reply (0x02).
    public static func parseGetVCPReply(_ bytes: [UInt8], expectedVCP: UInt8) throws -> VCPValue {
        guard bytes.count >= 11 else {
            throw DisplaySwitcherError.invalidDDCReply(reason: "Reply too short (\(bytes.count) bytes, expected >= 11)")
        }
        guard bytes[0] == 0x6E else {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Unexpected source byte 0x%02X (expected 0x6E)", bytes[0]))
        }
        let lengthByte = bytes[1]
        let payloadLen = Int(lengthByte & 0x7F)
        guard payloadLen >= 8 else {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Unexpected length byte 0x%02X", lengthByte))
        }
        guard bytes[2] == 0x02 else {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Unexpected opcode 0x%02X (expected 0x02)", bytes[2]))
        }

        let resultCode = bytes[3]
        let repliedVCP = bytes[4]
        let vcpType = bytes[5]
        let maxVal = (UInt16(bytes[6]) << 8) | UInt16(bytes[7])
        let curVal = (UInt16(bytes[8]) << 8) | UInt16(bytes[9])

        let expectedChecksum = computeReadChecksum(bytes: bytes[0..<10])
        let checksumValid = (expectedChecksum == bytes[10])

        if resultCode == 0x01 {
            throw DisplaySwitcherError.unsupportedVCP(vcp: expectedVCP)
        }
        if resultCode != 0x00 {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Non-zero result code 0x%02X", resultCode))
        }
        if repliedVCP != expectedVCP {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Replied VCP 0x%02X does not match requested 0x%02X", repliedVCP, expectedVCP))
        }

        return VCPValue(
            code: repliedVCP,
            current: curVal,
            max: maxVal,
            vcpType: vcpType,
            checksumValid: checksumValid
        )
    }

    /// Parses a DDC/CI Capabilities Reply (0xE3).
    public static func parseCapabilitiesReply(_ bytes: [UInt8]) throws -> (offset: UInt16, fragment: Data, checksumValid: Bool) {
        guard bytes.count >= 6 else {
            throw DisplaySwitcherError.invalidDDCReply(reason: "Capabilities reply too short (\(bytes.count) bytes)")
        }
        guard bytes[0] == 0x6E else {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Unexpected source byte 0x%02X in capabilities reply", bytes[0]))
        }
        let payloadLen = Int(bytes[1] & 0x7F)
        guard payloadLen >= 3, (2 + payloadLen) < bytes.count else {
            throw DisplaySwitcherError.invalidDDCReply(reason: "Invalid capabilities payload length \(payloadLen)")
        }
        guard bytes[2] == 0xE3 else {
            throw DisplaySwitcherError.invalidDDCReply(reason: String(format: "Unexpected opcode 0x%02X (expected 0xE3)", bytes[2]))
        }

        let offset = (UInt16(bytes[3]) << 8) | UInt16(bytes[4])
        let dataLen = payloadLen - 3
        let checksumIndex = 2 + payloadLen
        let expectedChecksum = computeReadChecksum(bytes: bytes[0..<checksumIndex])
        let checksumValid = (expectedChecksum == bytes[checksumIndex])
        let fragment = dataLen > 0 ? Data(bytes[5..<(5 + dataLen)]) : Data()

        return (offset, fragment, checksumValid)
    }
}

public final class DDCClient: Sendable {
    private let transport: DDCTransport
    public let timing: DDCTimingOptions

    public init(transport: DDCTransport, timing: DDCTimingOptions = .default) {
        self.transport = transport
        self.timing = timing
    }

    public convenience init(handle: IOAVServiceHandle, timing: DDCTimingOptions = .default) {
        self.init(transport: IOAVServiceDDCTransport(handle: handle), timing: timing)
    }

    public func setVCP(_ code: UInt8, value: UInt16) throws {
        let packet = DDCProtocol.buildSetVCPPacket(vcp: code, value: value)
        var lastError: IOReturn = kIOReturnError

        for attempt in 0..<timing.writeRetries {
            var allRepeatsSucceeded = true
            for repeatIdx in 0..<timing.writeRepeats {
                let status = transport.writeI2C(
                    chipAddress: DDCProtocol.chipAddress,
                    offset: DDCProtocol.dataAddress,
                    data: packet
                )
                if status != kIOReturnSuccess {
                    lastError = status
                    allRepeatsSucceeded = false
                    break
                }
                if repeatIdx + 1 < timing.writeRepeats && timing.writeDelayMs > 0 {
                    sleepMilliseconds(timing.writeDelayMs)
                }
            }
            if allRepeatsSucceeded {
                return
            }
            if attempt + 1 < timing.writeRetries && timing.retryDelayMs > 0 {
                sleepMilliseconds(timing.retryDelayMs)
            }
        }

        throw DisplaySwitcherError.i2cWriteFailed(vcp: code, value: value, ioReturn: lastError)
    }

    public func getVCP(_ code: UInt8) throws -> VCPValue {
        let request = DDCProtocol.buildGetVCPPacket(vcp: code)
        var lastError: Error = DisplaySwitcherError.invalidDDCReply(reason: "No response received")
        var fallbackInvalidChecksum: VCPValue?

        for attempt in 0..<timing.readRetries {
            let writeStatus = transport.writeI2C(
                chipAddress: DDCProtocol.chipAddress,
                offset: DDCProtocol.dataAddress,
                data: request
            )
            if writeStatus != kIOReturnSuccess {
                lastError = DisplaySwitcherError.i2cWriteFailed(vcp: code, value: 0, ioReturn: writeStatus)
                if attempt + 1 < timing.readRetries {
                    sleepMilliseconds(timing.retryDelayMs)
                }
                continue
            }

            sleepMilliseconds(timing.readDelayMs)

            let (readStatus, reply) = transport.readI2C(
                chipAddress: DDCProtocol.chipAddress,
                offset: 0x00,
                length: 12
            )
            if readStatus != kIOReturnSuccess {
                lastError = DisplaySwitcherError.i2cReadFailed(vcp: code, ioReturn: readStatus)
                if attempt + 1 < timing.readRetries {
                    sleepMilliseconds(timing.retryDelayMs)
                }
                continue
            }

            do {
                let parsed = try DDCProtocol.parseGetVCPReply(reply, expectedVCP: code)
                if parsed.checksumValid {
                    return parsed
                }
                // Some monitors use a slightly non-standard checksum seed; retry first, keep as last-resort fallback.
                fallbackInvalidChecksum = parsed
                lastError = DisplaySwitcherError.invalidDDCReply(reason: "Checksum mismatch on VCP reply")
            } catch let error as DisplaySwitcherError {
                if case .unsupportedVCP = error {
                    throw error
                }
                lastError = error
            } catch {
                lastError = error
            }

            if attempt + 1 < timing.readRetries {
                sleepMilliseconds(timing.retryDelayMs)
            }
        }

        if let fallbackInvalidChecksum {
            return fallbackInvalidChecksum
        }
        throw lastError
    }

    /// Reads the monitor's full MCCS capabilities string using DDC/CI opcode 0xF3.
    public func readCapabilitiesString(maxBytes: Int = 2048) throws -> String {
        var accumulated = Data()
        var offset: UInt16 = 0

        while accumulated.count < maxBytes {
            let request = DDCProtocol.buildCapabilitiesRequestPacket(offset: offset)
            var chunk: Data?
            var lastErr: Error = DisplaySwitcherError.invalidDDCReply(reason: "Capabilities read failed at offset \(offset)")

            for attempt in 0..<timing.readRetries {
                let writeStatus = transport.writeI2C(
                    chipAddress: DDCProtocol.chipAddress,
                    offset: DDCProtocol.dataAddress,
                    data: request
                )
                if writeStatus != kIOReturnSuccess {
                    lastErr = DisplaySwitcherError.i2cWriteFailed(vcp: 0xF3, value: offset, ioReturn: writeStatus)
                    if attempt + 1 < timing.readRetries {
                        sleepMilliseconds(timing.retryDelayMs)
                    }
                    continue
                }

                sleepMilliseconds(max(timing.readDelayMs, 50))

                let (readStatus, reply) = transport.readI2C(
                    chipAddress: DDCProtocol.chipAddress,
                    offset: 0x00,
                    length: 38
                )
                if readStatus != kIOReturnSuccess {
                    lastErr = DisplaySwitcherError.i2cReadFailed(vcp: 0xF3, ioReturn: readStatus)
                    if attempt + 1 < timing.readRetries {
                        sleepMilliseconds(timing.retryDelayMs)
                    }
                    continue
                }

                do {
                    let parsed = try DDCProtocol.parseCapabilitiesReply(reply)
                    if parsed.offset == offset || parsed.fragment.isEmpty {
                        if parsed.checksumValid || attempt + 1 == timing.readRetries {
                            chunk = parsed.fragment
                            break
                        }
                        lastErr = DisplaySwitcherError.invalidDDCReply(reason: "Capabilities checksum mismatch at offset \(offset)")
                    } else {
                        lastErr = DisplaySwitcherError.invalidDDCReply(reason: "Capabilities offset mismatch (got \(parsed.offset), expected \(offset))")
                    }
                } catch {
                    lastErr = error
                }

                if attempt + 1 < timing.readRetries {
                    sleepMilliseconds(timing.retryDelayMs)
                }
            }

            guard let fragment = chunk else {
                if !accumulated.isEmpty {
                    break
                }
                throw lastErr
            }

            if fragment.isEmpty {
                break
            }

            accumulated.append(fragment)
            let nextOffset = Int(offset) + fragment.count
            if nextOffset > Int(UInt16.max) {
                break
            }
            offset = UInt16(nextOffset)
        }

        guard let text = String(data: accumulated, encoding: .ascii) ?? String(data: accumulated, encoding: .utf8),
              !text.isEmpty else {
            throw DisplaySwitcherError.invalidDDCReply(reason: "Capabilities string was empty")
        }
        return text
    }

    private func sleepMilliseconds(_ ms: Int) {
        guard ms > 0 else { return }
        usleep(useconds_t(ms) * 1000)
    }
}
