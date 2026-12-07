import Foundation
import IOKit
import XCTest
@testable import DisplaySwitcherCore

final class DisplaySwitcherCoreTests: XCTestCase {
    func testEDIDParserExtractsMetadataAndFingerprint() {
        var bytes = [UInt8](repeating: 0, count: 128)
        // Header
        let header: [UInt8] = [0x00, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x00]
        for (i, b) in header.enumerated() { bytes[i] = b }

        // Manufacturer "DEL": D=4, E=5, L=12 => (4<<10)|(5<<5)|12 = 0x10AC
        bytes[8] = 0x10
        bytes[9] = 0xAC
        // Product code 0x423A little-endian
        bytes[10] = 0x3A
        bytes[11] = 0x42
        // Numeric serial 0x12345678 little-endian
        bytes[12] = 0x78
        bytes[13] = 0x56
        bytes[14] = 0x34
        bytes[15] = 0x12
        // Week 12, Year 2024 (34 + 1990)
        bytes[16] = 12
        bytes[17] = 34

        // Descriptor 1 (offset 54): Monitor Name (0xFC) = "DELL U2723QE\n"
        bytes[54] = 0x00; bytes[55] = 0x00; bytes[56] = 0x00; bytes[57] = 0xFC; bytes[58] = 0x00
        let nameBytes = Array("DELL U2723QE\n".utf8)
        for (i, b) in nameBytes.enumerated() { bytes[59 + i] = b }

        // Descriptor 2 (offset 72): Alphanumeric Serial (0xFF) = "9X2ABC3\n"
        bytes[72] = 0x00; bytes[73] = 0x00; bytes[74] = 0x00; bytes[75] = 0xFF; bytes[76] = 0x00
        let serialBytes = Array("9X2ABC3\n".utf8)
        for (i, b) in serialBytes.enumerated() { bytes[77 + i] = b }

        let parsed = EDIDParser.parse(Data(bytes))
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.manufacturerID, "DEL")
        XCTAssertEqual(parsed?.productCode, 0x423A)
        XCTAssertEqual(parsed?.serialNumber, 0x12345678)
        XCTAssertEqual(parsed?.productName, "DELL U2723QE")
        XCTAssertEqual(parsed?.alphanumericSerial, "9X2ABC3")
        XCTAssertEqual(parsed?.manufactureWeek, 12)
        XCTAssertEqual(parsed?.manufactureYear, 2024)
        XCTAssertEqual(parsed?.fingerprint, "DEL-423A-9X2ABC3")
    }

    func testDDCSetAndGetVCPPacketsAndChecksums() throws {
        // Set VCP 0x60 = 0x000F (DP-1)
        let setPacket = DDCProtocol.buildSetVCPPacket(vcp: 0x60, value: 0x000F)
        let expectedSetChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x84 ^ 0x03 ^ 0x60 ^ 0x00 ^ 0x0F
        XCTAssertEqual(setPacket, [0x84, 0x03, 0x60, 0x00, 0x0F, expectedSetChecksum])

        // Get VCP 0x60
        let getPacket = DDCProtocol.buildGetVCPPacket(vcp: 0x60)
        let expectedGetChecksum: UInt8 = 0x6E ^ 0x51 ^ 0x82 ^ 0x01 ^ 0x60
        XCTAssertEqual(getPacket, [0x82, 0x01, 0x60, expectedGetChecksum])

        // Valid VCP reply for 0x60 -> current 0x1B, max 0xFF
        var reply: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0xFF, 0x00, 0x1B]
        let replyChk = DDCProtocol.computeReadChecksum(bytes: reply[0..<10])
        reply.append(replyChk)

        let parsed = try DDCProtocol.parseGetVCPReply(reply, expectedVCP: 0x60)
        XCTAssertEqual(parsed.code, 0x60)
        XCTAssertEqual(parsed.current, 0x1B)
        XCTAssertEqual(parsed.max, 0xFF)
        XCTAssertTrue(parsed.checksumValid)
    }

    func testMCCSCapabilitiesParserExtractsVCP60Inputs() {
        let raw = "(prot(monitor)type(LCD)model(U2723QE)cmds(01 02 03 07 0C E3 F3)vcp(02 04 10 12 60(0F 11 1B) 62 D6(01 04 05) F4(00 01))mccs_ver(2.2))"
        let parsed = MCCSCapabilitiesParser.parse(raw)
        XCTAssertEqual(parsed.model, "U2723QE")
        XCTAssertEqual(parsed.mccsVersion, "2.2")
        XCTAssertEqual(parsed.supportedInputValues, [0x0F, 0x11, 0x1B])
        XCTAssertEqual(parsed.supportedValues(forVCP: 0xF4), [0x00, 0x01])
    }

    func testDDCClientMultiChunkCapabilitiesRead() throws {
        final class MockTransport: DDCTransport, @unchecked Sendable {
            let fullString = "(prot(monitor)model(TEST)vcp(60(0F 11)))"
            var lastOffset: UInt16 = 0

            func writeI2C(chipAddress: UInt32, offset: UInt32, data: [UInt8]) -> IOReturn {
                if data.count >= 4 && data[1] == 0xF3 {
                    lastOffset = (UInt16(data[2]) << 8) | UInt16(data[3])
                }
                return kIOReturnSuccess
            }

            func readI2C(chipAddress: UInt32, offset: UInt32, length: Int) -> (status: IOReturn, data: [UInt8]) {
                let bytes = Array(fullString.utf8)
                let start = Int(lastOffset)
                let end = min(start + 16, bytes.count)
                let slice = start < bytes.count ? Array(bytes[start..<end]) : []
                let payloadLen = UInt8(3 + slice.count)
                var reply: [UInt8] = [0x6E, 0x80 | payloadLen, 0xE3, UInt8(lastOffset >> 8), UInt8(lastOffset & 0xFF)]
                reply.append(contentsOf: slice)
                let chk = DDCProtocol.computeReadChecksum(bytes: reply[0..<reply.count])
                reply.append(chk)
                while reply.count < length { reply.append(0) }
                return (kIOReturnSuccess, reply)
            }
        }

        let client = DDCClient(
            transport: MockTransport(),
            timing: DDCTimingOptions(writeRetries: 1, writeRepeats: 1, writeDelayMs: 0, readDelayMs: 10, readRetries: 1, retryDelayMs: 0)
        )
        let capStr = try client.readCapabilitiesString()
        let parsed = MCCSCapabilitiesParser.parse(capStr)
        XCTAssertEqual(parsed.model, "TEST")
        XCTAssertEqual(parsed.supportedInputValues, [0x0F, 0x11])
    }

    func testInputSourceResolutionAndConfigRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("display-switcher-tests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(directoryURL: tempDir)
        let config = AppConfig(
            display: DisplaySelector(fingerprint: "DEL-423A-9X2ABC3", productName: "DELL U2723QE"),
            defaultVCP: "0x60",
            inputs: [
                "mac": ConfiguredInput(value: "0x1B"),
                "pc": ConfiguredInput(vcp: "0xF4", value: "0x0011")
            ],
            togglePair: ["mac", "pc"],
            timing: .default
        )

        try store.saveConfig(config)
        let loaded = try store.loadConfig()
        XCTAssertEqual(loaded, config)

        let (first, second) = try loaded.resolvedTogglePair()
        XCTAssertEqual(first, InputTarget(alias: "mac", vcp: 0x60, value: 0x1B))
        XCTAssertEqual(second, InputTarget(alias: "pc", vcp: 0xF4, value: 0x0011))

        let standard = try InputSourceCatalog.resolve("dp1")
        XCTAssertEqual(standard.value, 0x0F)
        let hex = try InputSourceCatalog.resolve("0x12")
        XCTAssertEqual(hex.value, 0x12)
    }
}
