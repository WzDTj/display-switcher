import Foundation

public struct ProbeInputOption: Codable, Sendable, Equatable {
    public let value: UInt16
    public let hex: String
    public let name: String

    public init(value: UInt16) {
        self.value = value
        self.hex = value <= 0xFF ? String(format: "0x%02X", value) : String(format: "0x%04X", value)
        self.name = InputSourceCatalog.describe(value: value)
    }
}

public struct ProbeReport: Codable, Sendable {
    public let display: DiscoveredDisplay
    public let vcpCodeHex: String
    public let currentInput: VCPValue?
    public let currentInputName: String?
    public let currentInputError: String?
    public let capabilitiesModel: String?
    public let mccsVersion: String?
    public let supportedInputs: [ProbeInputOption]
    public let capabilitiesRaw: String?
    public let capabilitiesError: String?
}

public struct PullbackStepLog: Codable, Sendable {
    public let step: String
    public let success: Bool
    public let detail: String
}

public enum PullbackVerdict: String, Codable, Sendable {
    case pullbackVerified = "pullback_verified"
    case pullbackWriteSucceededUnverified = "pullback_write_succeeded_unverified"
    case handleLostAfterSwitch = "handle_lost_after_switch"
    case pullbackWriteFailed = "pullback_write_failed"
    case switchOutFailed = "switch_out_failed"
}

public struct PullbackProbeReport: Codable, Sendable {
    public let display: DiscoveredDisplay
    public let targetOut: InputTarget
    public let targetBack: InputTarget
    public let delaySeconds: Int
    public let serviceSurvivedWhileAway: Bool
    public let usedFreshHandleForPullback: Bool
    public let verdict: PullbackVerdict
    public let recommendation: String
    public let steps: [PullbackStepLog]
}

public struct SwitchResult: Codable, Sendable {
    public let display: DiscoveredDisplay
    public let target: InputTarget
    public let previousValue: VCPValue?
}

public struct ToggleResult: Codable, Sendable {
    public let display: DiscoveredDisplay
    public let target: InputTarget
    public let decisionSource: String
    public let liveVCPBefore: VCPValue?
    public let stateBefore: SwitchStateEntry?
}

public struct DisplaySwitcherService: Sendable {
    public let store: ConfigStore

    public init(store: ConfigStore = ConfigStore()) {
        self.store = store
    }

    public func listDisplays(includeEmbedded: Bool = false) throws -> [DiscoveredDisplay] {
        try DisplayDiscovery.discoverDisplays(includeEmbedded: includeEmbedded)
    }

    public func resolveDisplay(cliQuery: String?, includeEmbedded: Bool = false) throws -> (display: DiscoveredDisplay, config: AppConfig?) {
        let config = try store.loadConfigIfExists()
        let displays = try DisplayDiscovery.discoverDisplays(includeEmbedded: includeEmbedded)
        let display = try DisplayDiscovery.selectDisplay(
            from: displays,
            cliQuery: cliQuery,
            configuredSelector: config?.display
        )
        return (display, config)
    }

    public func probe(
        displayQuery: String?,
        vcpOverride: UInt8? = nil,
        includeCapabilities: Bool = true
    ) throws -> ProbeReport {
        let (display, config) = try resolveDisplay(cliQuery: displayQuery)
        let timing = config?.resolvedTiming ?? .default
        let vcpCode = try vcpOverride ?? config?.resolvedDefaultVCP() ?? InputSourceCatalog.defaultVCPCode
        let handle = try DisplayDiscovery.openIOAVService(for: display)
        let client = DDCClient(handle: handle, timing: timing)

        var currentInput: VCPValue?
        var currentInputError: String?
        do {
            currentInput = try client.getVCP(vcpCode)
        } catch {
            currentInputError = error.localizedDescription
        }

        var capModel: String?
        var capMCCS: String?
        var supportedInputs: [ProbeInputOption] = []
        var capRaw: String?
        var capError: String?

        if includeCapabilities {
            do {
                let raw = try client.readCapabilitiesString()
                let parsed = MCCSCapabilitiesParser.parse(raw)
                capRaw = parsed.raw
                capModel = parsed.model
                capMCCS = parsed.mccsVersion
                supportedInputs = parsed.supportedInputValues.map { ProbeInputOption(value: $0) }
            } catch {
                capError = error.localizedDescription
            }
        }

        let currentName = currentInput.map { InputSourceCatalog.describe(vcp: vcpCode, value: $0.current) }

        return ProbeReport(
            display: display,
            vcpCodeHex: String(format: "0x%02X", vcpCode),
            currentInput: currentInput,
            currentInputName: currentName,
            currentInputError: currentInputError,
            capabilitiesModel: capModel,
            mccsVersion: capMCCS,
            supportedInputs: supportedInputs,
            capabilitiesRaw: capRaw,
            capabilitiesError: capError
        )
    }

    public func probePullback(
        displayQuery: String?,
        toRaw: String,
        backRaw: String?,
        delaySeconds: Int
    ) throws -> PullbackProbeReport {
        let (display, config) = try resolveDisplay(cliQuery: displayQuery)
        let timing = config?.resolvedTiming ?? .default
        let defaultVCP = try config?.resolvedDefaultVCP() ?? InputSourceCatalog.defaultVCPCode
        let configuredInputs = config?.inputs ?? [:]

        let targetOut = try InputSourceCatalog.resolve(
            toRaw,
            configuredInputs: configuredInputs,
            defaultVCP: defaultVCP
        )

        var steps: [PullbackStepLog] = []
        let initialHandle = try DisplayDiscovery.openIOAVService(for: display)
        let initialClient = DDCClient(handle: initialHandle, timing: timing)

        // Step 1: Read initial VCP (also determines default `back` if not supplied).
        var initialVCP: VCPValue?
        do {
            let val = try initialClient.getVCP(targetOut.vcp)
            initialVCP = val
            steps.append(PullbackStepLog(
                step: "read_before",
                success: true,
                detail: "Current \(val.codeHex) = \(val.currentHex) (\(InputSourceCatalog.describe(vcp: val.code, value: val.current)))"
            ))
        } catch {
            steps.append(PullbackStepLog(
                step: "read_before",
                success: false,
                detail: "Could not read initial VCP before switching: \(error.localizedDescription)"
            ))
        }

        let targetBack: InputTarget
        if let backRaw, !backRaw.isEmpty {
            targetBack = try InputSourceCatalog.resolve(
                backRaw,
                configuredInputs: configuredInputs,
                defaultVCP: defaultVCP
            )
        } else if let initialVCP {
            targetBack = InputTarget(alias: "detected-initial", vcp: initialVCP.code, value: initialVCP.current)
        } else {
            throw DisplaySwitcherError.invalidInputSource(
                raw: "Missing --back value and monitor did not report current VCP \(targetOut.vcpHex)."
            )
        }

        // Step 2: Switch away to targetOut.
        do {
            try initialClient.setVCP(targetOut.vcp, value: targetOut.value)
            steps.append(PullbackStepLog(
                step: "switch_out",
                success: true,
                detail: "Sent \(targetOut.label) via IOAVServiceWriteI2C"
            ))
        } catch {
            steps.append(PullbackStepLog(
                step: "switch_out",
                success: false,
                detail: error.localizedDescription
            ))
            return PullbackProbeReport(
                display: display,
                targetOut: targetOut,
                targetBack: targetBack,
                delaySeconds: delaySeconds,
                serviceSurvivedWhileAway: true,
                usedFreshHandleForPullback: false,
                verdict: .switchOutFailed,
                recommendation: "Switching out failed. Verify DDC/CI is enabled in your monitor OSD and check input hex values with `display-switcher probe`.",
                steps: steps
            )
        }

        // Step 3: Wait while switched away and inspect IORegistry presence.
        let safeDelay = max(1, delaySeconds)
        sleep(UInt32(safeDelay))

        let awayDisplays = (try? DisplayDiscovery.discoverDisplays(includeEmbedded: false)) ?? []
        let selector = DisplaySelector(from: display)
        let matchingAwayDisplay = awayDisplays.first(where: { $0.registryEntryID == display.registryEntryID })
            ?? DisplayDiscovery.matchDisplay(in: awayDisplays, selector: selector)
        let survived = (matchingAwayDisplay != nil && matchingAwayDisplay?.canOpenIOAVService == true)

        steps.append(PullbackStepLog(
            step: "check_while_away",
            success: survived,
            detail: survived
                ? "External IOAVService remained present in IORegistry after \(safeDelay)s (entry=\(matchingAwayDisplay!.registryEntryIDHex))."
                : "External IOAVService disappeared or could not be opened after \(safeDelay)s (visible external displays: \(awayDisplays.count))."
        ))

        // Step 4: Attempt pullback via original handle, then via fresh handle if needed.
        var pullbackWriteSucceeded = false
        var usedFreshHandle = false

        do {
            try initialClient.setVCP(targetBack.vcp, value: targetBack.value)
            pullbackWriteSucceeded = true
            steps.append(PullbackStepLog(
                step: "pullback_existing_handle",
                success: true,
                detail: "Sent \(targetBack.label) using existing IOAVService handle."
            ))
        } catch {
            steps.append(PullbackStepLog(
                step: "pullback_existing_handle",
                success: false,
                detail: "Existing handle failed: \(error.localizedDescription)"
            ))

            if let freshDisplay = matchingAwayDisplay,
               let freshHandle = try? DisplayDiscovery.openIOAVService(for: freshDisplay) {
                let freshClient = DDCClient(handle: freshHandle, timing: timing)
                do {
                    try freshClient.setVCP(targetBack.vcp, value: targetBack.value)
                    pullbackWriteSucceeded = true
                    usedFreshHandle = true
                    steps.append(PullbackStepLog(
                        step: "pullback_fresh_handle",
                        success: true,
                        detail: "Sent \(targetBack.label) using re-acquired IOAVService handle."
                    ))
                } catch {
                    steps.append(PullbackStepLog(
                        step: "pullback_fresh_handle",
                        success: false,
                        detail: "Fresh handle also failed: \(error.localizedDescription)"
                    ))
                }
            }
        }

        guard pullbackWriteSucceeded else {
            let verdict: PullbackVerdict = survived ? .pullbackWriteFailed : .handleLostAfterSwitch
            let rec = survived
                ? "IOAVService stayed alive, but IOAVServiceWriteI2C failed while switched away. The monitor likely blocks I2C on inactive ports; a remote trigger on the other computer (or switching to HDMI if currently on DP/USB-C) may be needed."
                : "macOS tore down IOAVService when the monitor switched away (HPD dropped). Pure single-Mac IOKit pullback is not possible on this port; next step is either trying an HDMI port or adding a lightweight trigger on the other computer."
            return PullbackProbeReport(
                display: display,
                targetOut: targetOut,
                targetBack: targetBack,
                delaySeconds: safeDelay,
                serviceSurvivedWhileAway: survived,
                usedFreshHandleForPullback: usedFreshHandle,
                verdict: verdict,
                recommendation: rec,
                steps: steps
            )
        }

        // Step 5: Wait for display link handshake and verify active input via Get VCP (with retries).
        usleep(2_500_000)
        var verified = false
        var lastVerifyDetail = ""

        for verifyAttempt in 0..<3 {
            let verifyHandle = (try? DisplayDiscovery.discoverDisplays(includeEmbedded: false))
                .flatMap { DisplayDiscovery.matchDisplay(in: $0, selector: selector) }
                .flatMap { try? DisplayDiscovery.openIOAVService(for: $0) }
                ?? initialHandle
            let verifyClient = DDCClient(handle: verifyHandle, timing: timing)

            do {
                let afterVal = try verifyClient.getVCP(targetBack.vcp)
                verified = (afterVal.current == targetBack.value)
                lastVerifyDetail = "Read \(afterVal.codeHex) = \(afterVal.currentHex) (expected \(targetBack.valueHex))."
                if verified {
                    break
                }
            } catch {
                lastVerifyDetail = "Could not read back VCP after pullback: \(error.localizedDescription)"
            }

            if verifyAttempt < 2 {
                usleep(1_000_000)
            }
        }

        steps.append(PullbackStepLog(
            step: "verify_after_pullback",
            success: verified,
            detail: lastVerifyDetail
        ))

        if verified {
            return PullbackProbeReport(
                display: display,
                targetOut: targetOut,
                targetBack: targetBack,
                delaySeconds: safeDelay,
                serviceSurvivedWhileAway: survived,
                usedFreshHandleForPullback: usedFreshHandle,
                verdict: .pullbackVerified,
                recommendation: "Pure single-Mac IOKit switching works in BOTH directions on this display! Run `display-switcher init` and use `display-switcher toggle`.",
                steps: steps
            )
        } else {
            return PullbackProbeReport(
                display: display,
                targetOut: targetOut,
                targetBack: targetBack,
                delaySeconds: safeDelay,
                serviceSurvivedWhileAway: survived,
                usedFreshHandleForPullback: usedFreshHandle,
                verdict: .pullbackWriteSucceededUnverified,
                recommendation: "IOAVServiceWriteI2C returned success on pullback, but VCP readback did not confirm \(targetBack.valueHex). Visually check if your screen returned to this Mac; if it stayed on the other computer, the monitor firmware is silently ignoring inactive-port DDC writes.",
                steps: steps
            )
        }
    }

    public func switchInput(
        targetRaw: String,
        displayQuery: String?,
        vcpOverride: UInt8? = nil
    ) throws -> SwitchResult {
        let (display, config) = try resolveDisplay(cliQuery: displayQuery)
        let timing = config?.resolvedTiming ?? .default
        let defaultVCP = try vcpOverride ?? config?.resolvedDefaultVCP() ?? InputSourceCatalog.defaultVCPCode
        var target = try InputSourceCatalog.resolve(
            targetRaw,
            configuredInputs: config?.inputs ?? [:],
            defaultVCP: defaultVCP
        )
        if let vcpOverride {
            target = InputTarget(alias: target.alias, vcp: vcpOverride, value: target.value)
        }

        let handle = try DisplayDiscovery.openIOAVService(for: display)
        let client = DDCClient(handle: handle, timing: timing)

        let previous = try? client.getVCP(target.vcp)
        try client.setVCP(target.vcp, value: target.value)
        store.recordSwitch(for: display, target: target)

        return SwitchResult(display: display, target: target, previousValue: previous)
    }

    public func toggle(displayQuery: String?) throws -> ToggleResult {
        let config = try store.loadConfig()
        let (first, second) = try config.resolvedTogglePair()

        let displays = try DisplayDiscovery.discoverDisplays(includeEmbedded: false)
        let display = try DisplayDiscovery.selectDisplay(
            from: displays,
            cliQuery: displayQuery,
            configuredSelector: config.display
        )

        let handle = try DisplayDiscovery.openIOAVService(for: display)
        let client = DDCClient(handle: handle, timing: config.resolvedTiming)

        let liveBefore = try? client.getVCP(first.vcp)
        let stateBefore = store.lastSwitch(for: display)

        let chosenTarget: InputTarget
        let decisionSource: String

        if let live = liveBefore, first.vcp == second.vcp {
            if live.current == first.value {
                chosenTarget = second
                decisionSource = "live_vcp"
            } else if live.current == second.value {
                chosenTarget = first
                decisionSource = "live_vcp"
            } else if let state = stateBefore {
                if state.lastVCP == first.vcp && state.lastValue == first.value {
                    chosenTarget = second
                    decisionSource = "state_fallback"
                } else {
                    chosenTarget = first
                    decisionSource = "state_fallback"
                }
            } else {
                chosenTarget = second
                decisionSource = "default_second"
            }
        } else if let state = stateBefore {
            if state.lastVCP == first.vcp && state.lastValue == first.value {
                chosenTarget = second
                decisionSource = "state_fallback"
            } else {
                chosenTarget = first
                decisionSource = "state_fallback"
            }
        } else {
            chosenTarget = second
            decisionSource = "default_second"
        }

        try client.setVCP(chosenTarget.vcp, value: chosenTarget.value)
        store.recordSwitch(for: display, target: chosenTarget)

        return ToggleResult(
            display: display,
            target: chosenTarget,
            decisionSource: decisionSource,
            liveVCPBefore: liveBefore,
            stateBefore: stateBefore
        )
    }

    public func getRawVCP(code: UInt8, displayQuery: String?) throws -> (display: DiscoveredDisplay, value: VCPValue) {
        let (display, config) = try resolveDisplay(cliQuery: displayQuery)
        let handle = try DisplayDiscovery.openIOAVService(for: display)
        let client = DDCClient(handle: handle, timing: config?.resolvedTiming ?? .default)
        let value = try client.getVCP(code)
        return (display, value)
    }

    public func setRawVCP(code: UInt8, value: UInt16, displayQuery: String?) throws -> DiscoveredDisplay {
        let (display, config) = try resolveDisplay(cliQuery: displayQuery)
        let handle = try DisplayDiscovery.openIOAVService(for: display)
        let client = DDCClient(handle: handle, timing: config?.resolvedTiming ?? .default)
        try client.setVCP(code, value: value)
        return display
    }
}
