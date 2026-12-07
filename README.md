# display-switcher

Apple Silicon macOS CLI tool for switching external display input sources via private IOKit `IOAVService` DDC/CI APIs.

## Build & Install

```bash
swift build -c release
cp .build/release/display-switcher /usr/local/bin/display-switcher
```

## Quick Start

1. **Discover external displays & EDID identity:**
   ```bash
   display-switcher list
   display-switcher list --verbose
   ```

2. **Probe DDC/CI connectivity, current input (VCP `0x60`), and monitor-declared input codes (`0xF3`):**
   ```bash
   display-switcher probe
   ```

3. **Safely test two-way switching ("switch away & pull back"):**
   ```bash
   display-switcher probe pullback --to hdmi1 --delay 5
   # or with explicit hex values:
   display-switcher probe pullback --to 0x11 --back 0x1b --delay 5
   ```

4. **Run the interactive setup wizard (writes `~/.config/display-switcher/config.json`):**
   ```bash
   display-switcher init
   ```

5. **Switch or toggle inputs:**
   ```bash
   display-switcher toggle
   display-switcher switch mac
   display-switcher switch other
   display-switcher switch 0x11
   ```

6. **Raw VCP debugging (for non-standard monitors like LG / Dell / Samsung):**
   ```bash
   display-switcher vcp get 0x60
   display-switcher vcp set 0x60 0x0f
   ```

## Automation (Raycast / Alfred / Shortcuts)

All subcommands support `--json` for structured output and `-d / --display` to override the target display:

```bash
display-switcher toggle --json
display-switcher list --json
```

Shell completion scripts can be generated via `swift-argument-parser`:

```bash
display-switcher --generate-completion-script zsh > _display-switcher
```
