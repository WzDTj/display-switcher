# display-switcher

An Apple Silicon macOS CLI tool for switching external display input sources via private IOKit `IOAVService` DDC/CI APIs.

Built for dual-host monitor setups where a single external display is connected to two computers and you want to switch back and forth directly from macOS (terminal, Raycast, Alfred, or Shortcuts).

## Features

- **Native Apple Silicon DDC/CI**: Dynamically resolves private `IOAVService` IOKit symbols (`IOAVServiceCreateWithService`, `IOAVServiceReadI2C`, `IOAVServiceWriteI2C`) at runtime.
- **Stable Multi-Monitor Binding**: Discovers external `DCPAVServiceProxy` endpoints and binds your target monitor by EDID identity (manufacturer, product code, serial, and product name).
- **MCCS Capabilities & Pullback Diagnostics**: Reads VCP `0x60` and MCCS Capabilities (`0xF3`) to discover exact supported input codes, and provides a safe `probe pullback` self-test to verify whether your monitor accepts DDC/CI pullback while showing another input.
- **Smart `toggle`**: Reads live VCP `0x60` first and falls back to XDG local state (`~/.local/state/display-switcher/state.json`) if the monitor does not respond to reads.
- **Non-Standard Monitor Support**: Supports custom VCP codes, hex values, timing/retry tuning, and raw `vcp get` / `vcp set` commands.
- **Automation-Ready**: Every command supports `--json`, `-d / --display`, and shell completion scripts.

## Requirements

- **Apple Silicon Mac** (`arm64`, macOS 13+)
- Swift 6+ toolchain (for building from source)
- **DDC/CI enabled** in your external monitor's OSD settings

## Build & Install

```bash
swift build -c release
install -m 755 .build/release/display-switcher ~/.local/bin/display-switcher
```

Or install system-wide:

```bash
sudo install -m 755 .build/release/display-switcher /usr/local/bin/display-switcher
```

## Quick Start

1. **List detected external displays & EDID identity:**
   ```bash
   display-switcher list
   display-switcher list --verbose
   ```

2. **Probe DDC/CI connectivity, current input (VCP `0x60`), and monitor-declared input codes (`0xF3`):**
   ```bash
   display-switcher probe
   # If multiple external displays are connected:
   display-switcher probe --display 0
   ```

3. **Test two-way switching safely (`switch away -> wait -> auto pull back`):**
   ```bash
   display-switcher probe pullback --to hdmi1 --delay 5
   # Or specify explicit hex codes:
   display-switcher probe pullback --to 0x11 --back 0x10 --delay 5
   ```

4. **Run the interactive setup wizard (writes `~/.config/display-switcher/config.json`):**
   ```bash
   display-switcher init
   ```

5. **Switch or toggle inputs:**
   ```bash
   display-switcher toggle
   display-switcher switch mac
   display-switcher switch pc
   display-switcher switch 0x11
   ```

6. **Raw VCP debugging (for non-standard monitors):**
   ```bash
   display-switcher vcp get 0x60
   display-switcher vcp set 0x60 0x0f
   ```

## Configuration

Configuration is stored at `~/.config/display-switcher/config.json` (symlinks are preserved when updated by `init`), while runtime toggle fallback state is kept separate at `~/.local/state/display-switcher/state.json`.

Example `config.json`:

```json
{
  "defaultVCP": "0x60",
  "display": {
    "fingerprint": "DEL-423A-9X2ABC3",
    "manufacturerID": "DEL",
    "productCode": 16954,
    "productName": "DELL U2723QE",
    "serial": "9X2ABC3"
  },
  "inputs": {
    "mac": "0x1B",
    "pc": "0x11"
  },
  "togglePair": ["mac", "pc"],
  "timing": {
    "writeRetries": 3,
    "writeRepeats": 2,
    "writeDelayMs": 15,
    "readDelayMs": 45,
    "readRetries": 4,
    "retryDelayMs": 30
  }
}
```

For monitors that use vendor-specific VCP codes, any entry under `inputs` can also be an object:

```json
"inputs": {
  "mac": { "vcp": "0xF4", "value": "0x001B" },
  "pc":  { "vcp": "0xF4", "value": "0x0011" }
}
```

## Raycast Integration

Create a Raycast Script Command (e.g., `~/.config/raycast/scripts/toggle-display.sh`):

```bash
#!/usr/bin/env bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Toggle Secondary Display
# @raycast.mode silent

# Optional parameters:
# @raycast.icon 🖥️
# @raycast.packageName Display Switcher

set -euo pipefail

"$HOME/.local/bin/display-switcher" toggle
```

Make it executable (`chmod +x toggle-display.sh`), add its folder via **Raycast Settings → Extensions → `+` → Add Script Directory**, and optionally assign a global **Hotkey** or **Alias** for one-key switching.

## Automation & Shell Completions

All subcommands support `--json` for structured output:

```bash
display-switcher toggle --json
display-switcher list --json
```

Generate shell completions:

```bash
display-switcher --generate-completion-script zsh > _display-switcher
```

## Hardware Notes & Limitations

- Uses private Apple Silicon IOKit APIs (`IOAVService`), which may change in future macOS releases and cannot be used inside a macOS App Sandbox.
- Whether single-Mac **two-way switching** ("pull back" while the monitor displays another computer) works depends on your monitor's firmware and port behavior:
  - If your monitor keeps HPD/I2C active on the inactive port, `toggle` works seamlessly in both directions from this Mac alone.
  - If your monitor drops HPD or ignores DDC/CI on inactive ports, `probe pullback` will report it clearly.

## License

[MIT](LICENSE)
