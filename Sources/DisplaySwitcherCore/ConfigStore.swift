import Foundation

public struct DisplaySelector: Codable, Sendable, Equatable {
    public var fingerprint: String?
    public var manufacturerID: String?
    public var productCode: UInt16?
    public var serial: String?
    public var productName: String?
    public var registryPath: String?

    public init(
        fingerprint: String? = nil,
        manufacturerID: String? = nil,
        productCode: UInt16? = nil,
        serial: String? = nil,
        productName: String? = nil,
        registryPath: String? = nil
    ) {
        self.fingerprint = fingerprint
        self.manufacturerID = manufacturerID
        self.productCode = productCode
        self.serial = serial
        self.productName = productName
        self.registryPath = registryPath
    }

    public init(from display: DiscoveredDisplay) {
        self.fingerprint = display.edid?.fingerprint
        self.manufacturerID = display.edid?.manufacturerID
        self.productCode = display.edid?.productCode
        self.serial = display.edid?.preferredSerial
        self.productName = display.displayName
        self.registryPath = display.edid == nil ? display.registryPath : nil
    }

    public var summary: String {
        if let fp = fingerprint, !fp.isEmpty {
            if let name = productName, !name.isEmpty {
                return "\(name) (\(fp))"
            }
            return fp
        }
        return productName ?? registryPath ?? "configured display"
    }
}

public struct ConfiguredInput: Codable, Sendable, Equatable {
    public var vcp: String?
    public var value: String

    public init(vcp: String? = nil, value: String) {
        self.vcp = vcp
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(),
           let rawString = try? single.decode(String.self) {
            self.vcp = nil
            self.value = rawString
            return
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.vcp = try container.decodeIfPresent(String.self, forKey: .vcp)
        self.value = try container.decode(String.self, forKey: .value)
    }

    public func encode(to encoder: Encoder) throws {
        if vcp == nil {
            var container = encoder.singleValueContainer()
            try container.encode(value)
        } else {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(vcp, forKey: .vcp)
            try container.encode(value, forKey: .value)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case vcp
        case value
    }

    public func resolvedVCP(defaultVCP: UInt8) throws -> UInt8 {
        guard let vcp, !vcp.isEmpty else {
            return defaultVCP
        }
        return try InputSourceCatalog.parseUInt8(vcp)
    }

    public func resolvedValue() throws -> UInt16 {
        let lower = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let builtin = InputSourceCatalog.builtinAliases[lower] {
            return builtin
        }
        return try InputSourceCatalog.parseUInt16(value)
    }
}

public struct AppConfig: Codable, Sendable, Equatable {
    public var display: DisplaySelector?
    public var defaultVCP: String?
    public var inputs: [String: ConfiguredInput]
    public var togglePair: [String]?
    public var timing: DDCTimingOptions?

    public init(
        display: DisplaySelector? = nil,
        defaultVCP: String? = "0x60",
        inputs: [String: ConfiguredInput] = [:],
        togglePair: [String]? = nil,
        timing: DDCTimingOptions? = nil
    ) {
        self.display = display
        self.defaultVCP = defaultVCP
        self.inputs = inputs
        self.togglePair = togglePair
        self.timing = timing
    }

    public func resolvedDefaultVCP() throws -> UInt8 {
        guard let defaultVCP, !defaultVCP.isEmpty else {
            return InputSourceCatalog.defaultVCPCode
        }
        return try InputSourceCatalog.parseUInt8(defaultVCP)
    }

    public var resolvedTiming: DDCTimingOptions {
        timing ?? .default
    }

    public func resolvedTogglePair() throws -> (InputTarget, InputTarget) {
        let defaultVCPByte = try resolvedDefaultVCP()
        let pairNames: [String]
        if let explicit = togglePair, explicit.count == 2 {
            pairNames = explicit
        } else if inputs.count >= 2 {
            pairNames = inputs.keys.sorted().prefix(2).map { $0 }
        } else {
            throw DisplaySwitcherError.toggleRequiresTwoInputs
        }

        let first = try InputSourceCatalog.resolve(
            pairNames[0],
            configuredInputs: inputs,
            defaultVCP: defaultVCPByte
        )
        let second = try InputSourceCatalog.resolve(
            pairNames[1],
            configuredInputs: inputs,
            defaultVCP: defaultVCPByte
        )
        return (first, second)
    }
}

public struct SwitchStateEntry: Codable, Sendable, Equatable {
    public var lastAlias: String?
    public var lastVCP: UInt8
    public var lastValue: UInt16
    public var updatedAt: Date

    public init(lastAlias: String?, lastVCP: UInt8, lastValue: UInt16, updatedAt: Date = Date()) {
        self.lastAlias = lastAlias
        self.lastVCP = lastVCP
        self.lastValue = lastValue
        self.updatedAt = updatedAt
    }
}

public struct AppState: Codable, Sendable, Equatable {
    public var displays: [String: SwitchStateEntry]

    public init(displays: [String: SwitchStateEntry] = [:]) {
        self.displays = displays
    }
}

public struct ConfigStore: Sendable {
    public let configURL: URL
    public let stateURL: URL

    public init(directoryURL: URL? = nil, configPathOverride: String? = nil) {
        let home = FileManager.default.homeDirectoryForCurrentUser

        if let configPathOverride, !configPathOverride.isEmpty {
            let expanded = (configPathOverride as NSString).expandingTildeInPath
            self.configURL = URL(fileURLWithPath: expanded)
            self.stateURL = self.configURL.deletingLastPathComponent().appendingPathComponent("state.json")
        } else if let directoryURL {
            self.configURL = directoryURL.appendingPathComponent("config.json")
            self.stateURL = directoryURL.appendingPathComponent("state.json")
        } else {
            let configDir = home
                .appendingPathComponent(".config", isDirectory: true)
                .appendingPathComponent("display-switcher", isDirectory: true)
            let stateDir = home
                .appendingPathComponent(".local", isDirectory: true)
                .appendingPathComponent("state", isDirectory: true)
                .appendingPathComponent("display-switcher", isDirectory: true)
            self.configURL = configDir.appendingPathComponent("config.json")
            self.stateURL = stateDir.appendingPathComponent("state.json")
        }
    }

    public func loadConfigIfExists() throws -> AppConfig? {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            return nil
        }
        return try loadConfig()
    }

    public func loadConfig() throws -> AppConfig {
        guard FileManager.default.fileExists(atPath: configURL.path) else {
            throw DisplaySwitcherError.configNotFound(path: configURL.path)
        }
        let data = try Data(contentsOf: configURL)
        do {
            return try JSONDecoder().decode(AppConfig.self, from: data)
        } catch {
            throw DisplaySwitcherError.invalidConfig(reason: "Failed to parse \(configURL.path): \(error.localizedDescription)")
        }
    }

    public func saveConfig(_ config: AppConfig) throws {
        let targetURL = FileManager.default.fileExists(atPath: configURL.path)
            ? configURL.resolvingSymlinksInPath()
            : configURL
        try ensureParentDirectory(for: targetURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(config)
        try data.write(to: targetURL, options: .atomic)
    }

    public func loadState() -> AppState {
        guard FileManager.default.fileExists(atPath: stateURL.path),
              let data = try? Data(contentsOf: stateURL) else {
            return AppState()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(AppState.self, from: data)) ?? AppState()
    }

    public func saveState(_ state: AppState) throws {
        try ensureParentDirectory(for: stateURL)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: stateURL, options: .atomic)
    }

    public func recordSwitch(for display: DiscoveredDisplay, target: InputTarget) {
        var state = loadState()
        let key = stateKey(for: display)
        state.displays[key] = SwitchStateEntry(
            lastAlias: target.alias,
            lastVCP: target.vcp,
            lastValue: target.value,
            updatedAt: Date()
        )
        try? saveState(state)
    }

    public func lastSwitch(for display: DiscoveredDisplay) -> SwitchStateEntry? {
        let state = loadState()
        return state.displays[stateKey(for: display)]
    }

    public func stateKey(for display: DiscoveredDisplay) -> String {
        display.fingerprint ?? display.registryPath
    }

    private func ensureParentDirectory(for url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
}
