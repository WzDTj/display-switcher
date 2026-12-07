import CIOAVService
import CoreGraphics
import Foundation
import IOKit

public struct DiscoveredDisplay: Codable, Sendable, Equatable {
    public let index: Int
    public let registryEntryID: UInt64
    public let serviceClass: String
    public let registryPath: String
    public let location: String
    public let isExternal: Bool
    public let canOpenIOAVService: Bool
    public let edid: EDIDInfo?
    public let displayAttributesName: String?
    public let cgDisplayID: UInt32?
    public let transport: String?

    public var displayName: String {
        if let name = edid?.productName, !name.isEmpty {
            return name
        }
        if let attrName = displayAttributesName, !attrName.isEmpty {
            return attrName
        }
        if let edid {
            return "\(edid.manufacturerID) \(edid.productCodeHex)"
        }
        return "External Display #\(index)"
    }

    public var fingerprint: String? {
        edid?.fingerprint
    }

    public var registryEntryIDHex: String {
        String(format: "0x%llX", registryEntryID)
    }
}

public final class IOAVServiceHandle: @unchecked Sendable {
    public let rawHandle: ds_ioavservice_t
    public let display: DiscoveredDisplay

    init(rawHandle: ds_ioavservice_t, display: DiscoveredDisplay) {
        self.rawHandle = rawHandle
        self.display = display
    }
}

public enum DisplayDiscovery {
    private struct FramebufferMetadata {
        let controllerKey: String?
        let registryPath: String
        let edid: EDIDInfo?
        let productName: String?
        let transport: String?
        let isExternal: Bool
    }

    /// Discovers Apple Silicon IOAVService display endpoints.
    /// By default returns only external displays unless `includeEmbedded` is true.
    public static func discoverDisplays(includeEmbedded: Bool = false) throws -> [DiscoveredDisplay] {
        guard ds_ioavservice_symbols_available() else {
            throw DisplaySwitcherError.ioAVServiceSymbolsUnavailable
        }

        let framebuffers = collectFramebufferMetadata()
        let cgDisplays = collectCoreGraphicsExternalDisplays()

        let serviceNames = ["DCPAVServiceProxy", "IOAVService"]
        var seenEntryIDs = Set<UInt64>()
        var rawCandidates: [(service: io_service_t, entryID: UInt64, className: String, path: String)] = []

        for className in serviceNames {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            let kr = IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator)
            guard kr == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                var entryID: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &entryID)
                if seenEntryIDs.contains(entryID) {
                    IOObjectRelease(service)
                    continue
                }
                seenEntryIDs.insert(entryID)

                let actualClass = ioObjectClassName(service)
                let path = ioRegistryPath(service)
                rawCandidates.append((service, entryID, actualClass, path))
            }
        }

        // Deterministic ordering by registry path, then entryID.
        rawCandidates.sort { lhs, rhs in
            if lhs.path != rhs.path { return lhs.path < rhs.path }
            return lhs.entryID < rhs.entryID
        }

        var discovered: [DiscoveredDisplay] = []
        var nextIndex = 0

        for candidate in rawCandidates {
            defer { IOObjectRelease(candidate.service) }

            let locationProp = searchStringProperty(candidate.service, key: "Location")
            let isExternal = inferIsExternal(location: locationProp, path: candidate.path)
            if !includeEmbedded && !isExternal {
                continue
            }

            let locationLabel = locationProp ?? (isExternal ? "External" : "Embedded")
            let avHandle = ds_ioavservice_create_with_service(candidate.service)
            let canOpen = (avHandle != nil)

            // 1. Try direct/ancestor/child EDID & DisplayAttributes on the AVService branch.
            var edid = extractEDID(from: candidate.service)
            var attrInfo = extractDisplayAttributes(from: candidate.service)
            var transport = searchStringProperty(candidate.service, key: "Transport")
                ?? attrInfo.transport

            // 2. Correlate with AppleCLCD2 / IOMobileFramebufferAP by controller key (e.g. dcpext0 <-> dispext0).
            if edid == nil || attrInfo.productName == nil {
                if let controllerKey = extractControllerKey(from: candidate.path),
                   let matchedFB = framebuffers.first(where: { $0.controllerKey == controllerKey }) {
                    if edid == nil { edid = matchedFB.edid }
                    if attrInfo.productName == nil { attrInfo.productName = matchedFB.productName }
                    if transport == nil { transport = matchedFB.transport }
                }
            }

            // 3. Fallback: read EDID directly over I2C (0x50) if still missing and handle is open.
            if edid == nil, let avHandle {
                edid = readEDIDOverI2C(avHandle)
            }

            // 4. Fallback: if we have DisplayAttributes manufacturer/productID but no raw EDID, synthesize EDIDInfo.
            if edid == nil, let synthesized = attrInfo.synthesizedEDID {
                edid = synthesized
            }

            // 5. Fallback: if there is exactly 1 external framebuffer and 1 external AVService candidate.
            if edid == nil, isExternal {
                let externalFBs = framebuffers.filter { $0.isExternal && $0.edid != nil }
                let externalCandidatesCount = rawCandidates.filter {
                    inferIsExternal(location: searchStringProperty($0.service, key: "Location"), path: $0.path)
                }.count
                if externalFBs.count == 1 && externalCandidatesCount == 1 {
                    edid = externalFBs[0].edid
                    if attrInfo.productName == nil { attrInfo.productName = externalFBs[0].productName }
                    if transport == nil { transport = externalFBs[0].transport }
                }
            }

            let cgID = matchCGDisplayID(edid: edid, cgDisplays: cgDisplays)

            discovered.append(
                DiscoveredDisplay(
                    index: nextIndex,
                    registryEntryID: candidate.entryID,
                    serviceClass: candidate.className,
                    registryPath: candidate.path,
                    location: locationLabel,
                    isExternal: isExternal,
                    canOpenIOAVService: canOpen,
                    edid: edid,
                    displayAttributesName: attrInfo.productName,
                    cgDisplayID: cgID,
                    transport: transport
                )
            )
            nextIndex += 1
        }

        return discovered
    }

    /// Opens a live IOAVServiceHandle for the given discovered display.
    public static func openIOAVService(for display: DiscoveredDisplay) throws -> IOAVServiceHandle {
        guard ds_ioavservice_symbols_available() else {
            throw DisplaySwitcherError.ioAVServiceSymbolsUnavailable
        }

        guard let matching = IORegistryEntryIDMatching(display.registryEntryID) else {
            throw DisplaySwitcherError.cannotOpenIOAVService(
                displayName: display.displayName,
                registryEntryID: display.registryEntryID
            )
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else {
            throw DisplaySwitcherError.cannotOpenIOAVService(
                displayName: display.displayName,
                registryEntryID: display.registryEntryID
            )
        }
        defer { IOObjectRelease(service) }

        guard let rawHandle = ds_ioavservice_create_with_service(service) else {
            throw DisplaySwitcherError.cannotOpenIOAVService(
                displayName: display.displayName,
                registryEntryID: display.registryEntryID
            )
        }

        return IOAVServiceHandle(rawHandle: rawHandle, display: display)
    }

    /// Selects a display from the discovered list using an optional CLI query or configured display selector.
    public static func selectDisplay(
        from displays: [DiscoveredDisplay],
        cliQuery: String?,
        configuredSelector: DisplaySelector?
    ) throws -> DiscoveredDisplay {
        guard !displays.isEmpty else {
            throw DisplaySwitcherError.noExternalDisplaysFound
        }

        if let query = cliQuery, !query.isEmpty {
            return try matchDisplay(in: displays, query: query)
        }

        if let selector = configuredSelector {
            if let matched = matchDisplay(in: displays, selector: selector) {
                return matched
            }
            throw DisplaySwitcherError.displayNotFound(query: selector.summary)
        }

        if displays.count == 1 {
            return displays[0]
        }

        throw DisplaySwitcherError.ambiguousDisplays(
            count: displays.count,
            hint: "Pass `--display <index|name|fingerprint>` or run `display-switcher init` to bind your secondary display."
        )
    }

    public static func matchDisplay(in displays: [DiscoveredDisplay], query: String) throws -> DiscoveredDisplay {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Exact index match.
        if let idx = Int(trimmed), let match = displays.first(where: { $0.index == idx }) {
            return match
        }

        // 2. Exact registryEntryID match (hex or decimal).
        if let id = parseUInt64(trimmed), let match = displays.first(where: { $0.registryEntryID == id }) {
            return match
        }

        let lowered = trimmed.lowercased()

        // 3. Exact fingerprint match (case-insensitive).
        if let match = displays.first(where: { $0.fingerprint?.lowercased() == lowered }) {
            return match
        }

        // 4. Serial match.
        if let match = displays.first(where: { $0.edid?.preferredSerial?.lowercased() == lowered }) {
            return match
        }

        // 5. Substring match on display name, fingerprint, or registry path.
        let partialMatches = displays.filter { display in
            display.displayName.lowercased().contains(lowered)
                || (display.fingerprint?.lowercased().contains(lowered) ?? false)
                || display.registryPath.lowercased().contains(lowered)
        }

        if partialMatches.count == 1 {
            return partialMatches[0]
        } else if partialMatches.count > 1 {
            throw DisplaySwitcherError.ambiguousDisplays(
                count: partialMatches.count,
                hint: "Query '\(query)' matched multiple displays. Use index or exact EDID fingerprint from `display-switcher list`."
            )
        }

        throw DisplaySwitcherError.displayNotFound(query: query)
    }

    public static func matchDisplay(in displays: [DiscoveredDisplay], selector: DisplaySelector) -> DiscoveredDisplay? {
        // 1. Exact fingerprint match (vendor + product + serial).
        if let fp = selector.fingerprint?.lowercased(), !fp.isEmpty {
            if let exact = displays.first(where: { $0.fingerprint?.lowercased() == fp }) {
                return exact
            }
        }

        // 2. Match by manufacturerID + productCode (+ serial if provided).
        if let mfg = selector.manufacturerID?.lowercased(), let prod = selector.productCode {
            let candidates = displays.filter {
                $0.edid?.manufacturerID.lowercased() == mfg && $0.edid?.productCode == prod
            }
            if candidates.count == 1 {
                return candidates[0]
            }
            if let serial = selector.serial?.lowercased(), !serial.isEmpty {
                if let exact = candidates.first(where: { $0.edid?.preferredSerial?.lowercased() == serial }) {
                    return exact
                }
            }
            if let first = candidates.first {
                return first
            }
        }

        // 3. Match by product name.
        if let name = selector.productName?.lowercased(), !name.isEmpty {
            if let exact = displays.first(where: { $0.displayName.lowercased() == name }) {
                return exact
            }
            if let partial = displays.first(where: { $0.displayName.lowercased().contains(name) }) {
                return partial
            }
        }

        // 4. Fallback to registry path if specified.
        if let path = selector.registryPath, !path.isEmpty {
            if let exact = displays.first(where: { $0.registryPath == path }) {
                return exact
            }
        }

        return nil
    }

    // MARK: - Private IORegistry Helpers

    private struct DisplayAttributesExtracted {
        var productName: String?
        var transport: String?
        var synthesizedEDID: EDIDInfo?
    }

    private static func collectFramebufferMetadata() -> [FramebufferMetadata] {
        var results: [FramebufferMetadata] = []
        let classNames = ["AppleCLCD2", "IOMobileFramebufferAP", "IOMobileFramebufferShim"]
        var seen = Set<UInt64>()

        for className in classNames {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
                continue
            }
            defer { IOObjectRelease(iterator) }

            while case let service = IOIteratorNext(iterator), service != 0 {
                defer { IOObjectRelease(service) }
                var entryID: UInt64 = 0
                IORegistryEntryGetRegistryEntryID(service, &entryID)
                guard !seen.contains(entryID) else { continue }
                seen.insert(entryID)

                let path = ioRegistryPath(service)
                let edid = extractEDID(from: service)
                let attrs = extractDisplayAttributes(from: service)
                let finalEDID = edid ?? attrs.synthesizedEDID
                let isExt = path.lowercased().contains("ext") ||
                    (searchStringProperty(service, key: "Location")?.lowercased() == "external")

                if finalEDID != nil || attrs.productName != nil {
                    results.append(
                        FramebufferMetadata(
                            controllerKey: extractControllerKey(from: path),
                            registryPath: path,
                            edid: finalEDID,
                            productName: attrs.productName ?? finalEDID?.productName,
                            transport: attrs.transport,
                            isExternal: isExt
                        )
                    )
                }
            }
        }
        return results
    }

    private struct CGDisplayMeta {
        let id: CGDirectDisplayID
        let vendor: UInt32
        let model: UInt32
        let serial: UInt32
    }

    private static func collectCoreGraphicsExternalDisplays() -> [CGDisplayMeta] {
        var displayCount: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &displayCount) == .success, displayCount > 0 else {
            return []
        }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(displayCount))
        guard CGGetOnlineDisplayList(displayCount, &ids, &displayCount) == .success else {
            return []
        }
        return ids.compactMap { id in
            guard CGDisplayIsBuiltin(id) == 0 else { return nil }
            return CGDisplayMeta(
                id: id,
                vendor: CGDisplayVendorNumber(id),
                model: CGDisplayModelNumber(id),
                serial: CGDisplaySerialNumber(id)
            )
        }
    }

    private static func matchCGDisplayID(edid: EDIDInfo?, cgDisplays: [CGDisplayMeta]) -> UInt32? {
        guard let edid else {
            return cgDisplays.count == 1 ? cgDisplays[0].id : nil
        }
        let vendorNum = encodeManufacturerID(edid.manufacturerID)
        let modelNum = UInt32(edid.productCode)
        let matching = cgDisplays.filter { $0.vendor == vendorNum && $0.model == modelNum }
        if matching.count == 1 {
            return matching[0].id
        }
        if let serial = edid.serialNumber {
            if let exact = matching.first(where: { $0.serial == serial }) {
                return exact.id
            }
        }
        return matching.first?.id
    }

    private static func encodeManufacturerID(_ id: String) -> UInt32 {
        let chars = Array(id.uppercased().utf8)
        guard chars.count == 3 else { return 0 }
        let c1 = UInt32(chars[0] &- 64) & 0x1F
        let c2 = UInt32(chars[1] &- 64) & 0x1F
        let c3 = UInt32(chars[2] &- 64) & 0x1F
        return (c1 << 10) | (c2 << 5) | c3
    }

    private static func extractEDID(from service: io_service_t) -> EDIDInfo? {
        let options: IOOptionBits = IOOptionBits(kIORegistryIterateRecursively)
        let parentOptions: IOOptionBits = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)

        for key in ["EDID", "IODisplayEDID"] {
            if let data = IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, parentOptions) as? Data,
               let parsed = EDIDParser.parse(data) {
                return parsed
            }
            if let data = IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, options) as? Data,
               let parsed = EDIDParser.parse(data) {
                return parsed
            }
        }
        return nil
    }

    private static func extractDisplayAttributes(from service: io_service_t) -> DisplayAttributesExtracted {
        let parentOptions: IOOptionBits = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        let childOptions: IOOptionBits = IOOptionBits(kIORegistryIterateRecursively)

        let dict = (IORegistryEntrySearchCFProperty(service, kIOServicePlane, "DisplayAttributes" as CFString, kCFAllocatorDefault, parentOptions) as? [String: Any])
            ?? (IORegistryEntrySearchCFProperty(service, kIOServicePlane, "DisplayAttributes" as CFString, kCFAllocatorDefault, childOptions) as? [String: Any])

        guard let dict else {
            return DisplayAttributesExtracted()
        }

        var result = DisplayAttributesExtracted()
        if let transport = dict["Transport"] as? [String: Any],
           let downstream = transport["Downstream"] as? String {
            result.transport = downstream
        } else if let transportStr = dict["Transport"] as? String {
            result.transport = transportStr
        }

        if let prodAttrs = dict["ProductAttributes"] as? [String: Any] {
            let name = prodAttrs["ProductName"] as? String
            let mfg = prodAttrs["ManufacturerID"] as? String
            let productIDNum = prodAttrs["ProductID"] as? NSNumber
            let serialNum = prodAttrs["SerialNumber"] as? NSNumber
            let alphaSerial = prodAttrs["AlphanumericSerialNumber"] as? String
            let year = (prodAttrs["YearOfManufacture"] as? NSNumber)?.intValue
            let week = (prodAttrs["WeekOfManufacture"] as? NSNumber)?.intValue

            result.productName = name
            if let mfg, let prodID = productIDNum?.uint16Value {
                let numericSerial = serialNum?.uint32Value
                result.synthesizedEDID = EDIDInfo(
                    manufacturerID: mfg,
                    productCode: prodID,
                    serialNumber: numericSerial == 0 ? nil : numericSerial,
                    alphanumericSerial: alphaSerial,
                    productName: name,
                    manufactureYear: year,
                    manufactureWeek: week
                )
            }
        }

        return result
    }

    private static func readEDIDOverI2C(_ handle: ds_ioavservice_t) -> EDIDInfo? {
        var buffer = [UInt8](repeating: 0, count: 128)
        let kr = ds_ioavservice_read_i2c(handle, 0x50, 0x00, &buffer, UInt32(buffer.count))
        guard kr == kIOReturnSuccess else { return nil }
        return EDIDParser.parse(Data(buffer))
    }

    private static func searchStringProperty(_ service: io_service_t, key: String) -> String? {
        if let direct = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String {
            return direct
        }
        let parentOptions: IOOptionBits = IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
        if let parentVal = IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault, parentOptions) as? String {
            return parentVal
        }
        return nil
    }

    private static func inferIsExternal(location: String?, path: String) -> Bool {
        if let location {
            let lower = location.lowercased()
            if lower == "external" { return true }
            if lower == "embedded" || lower == "internal" { return false }
        }
        let lowerPath = path.lowercased()
        if lowerPath.contains("dispext") || lowerPath.contains("dcpext") || lowerPath.contains("external") {
            return true
        }
        if lowerPath.contains("embedded") || lowerPath.contains("/disp0") || lowerPath.contains("/dcp@") {
            return false
        }
        return false
    }

    /// Extracts display controller index like "ext0", "ext1", "0" from IORegistry path (e.g. dispext0 / dcpext0).
    private static func extractControllerKey(from path: String) -> String? {
        let lower = path.lowercased()
        let pattern = #"(?:disp|dcp)(ext\d+)"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let range = Range(match.range(at: 1), in: lower) {
            return String(lower[range])
        }
        return nil
    }

    private static func ioObjectClassName(_ object: io_object_t) -> String {
        var name = [CChar](repeating: 0, count: 128)
        let kr = IOObjectGetClass(object, &name)
        guard kr == KERN_SUCCESS else { return "Unknown" }
        return decodeCString(name)
    }

    private static func ioRegistryPath(_ entry: io_registry_entry_t) -> String {
        var path = [CChar](repeating: 0, count: 1024)
        let kr = IORegistryEntryGetPath(entry, kIOServicePlane, &path)
        guard kr == KERN_SUCCESS else { return "" }
        return decodeCString(path)
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func parseUInt64(_ raw: String) -> UInt64? {
        let s = raw.lowercased()
        if s.hasPrefix("0x") {
            return UInt64(s.dropFirst(2), radix: 16)
        }
        return UInt64(s, radix: 10)
    }
}
