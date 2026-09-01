# RazerControl

Open source macOS app for configuring Razer keyboards and mice on **Intel and Apple Silicon** Macs.

Razer Synapse for Mac only supports Apple Silicon. This app fills the gap using the USB HID protocol documented by the [OpenRazer](https://github.com/openrazer/openrazer) project.

## Screenshots

### Keyboard Configuration
![Keyboard Tab](docs/screenshots/keyboard-tab.png)

### Mouse Configuration
![Mouse Tab](docs/screenshots/mouse-tab.png)

### RGB Lighting
![Lighting Tab](docs/screenshots/lighting-tab.png)

## Features

### Working
- **RGB Lighting** — Static, Breathing, Spectrum, Wave (with speed control), Off. No permissions required.
- **Key Remapping** — Remap any standard key to shortcuts (Cmd+W, Cmd+T, etc), keystrokes, or disable.
- **Mouse Button Remapping** — Remap side buttons to shortcuts or desktop switching.
- **Desktop Switching** — Mouse buttons can switch macOS Spaces via private SkyLight API (external monitor).
- **Multiple Layouts** — QWERTY (US), QWERTZ (DE/CH), AZERTY (FR) keyboard layouts.
- **Persistent Mappings** — All key and mouse mappings saved to disk, auto-restored on launch.
- **No Root Required** — Uses IOKit HID Manager, no kernel extensions or sudo needed.
- **39 Devices** — Device database with keyboards, mice, and accessories.
- **Auto-Detection** — Devices detected automatically via USB hotplug monitoring.

### Known Limitations

| Feature | Status | Reason |
|---------|--------|--------|
| Macro keys (M1-M8) | Not working | V4 Pro macro keys use proprietary HID protocol. Workaround: configure as F13-F17 via Synapse on Boot Camp, then remap here. |
| Switch desktop on MacBook display | Not working | SkyLight API only works on external monitors in multi-monitor setups. Same limitation as yabai. |
| Ctrl+Right/Left (Mission Control) | Not injectable | macOS blocks synthetic keyboard events for Mission Control. Needs DriverKit. |
| Mouse RGB | Not supported | Pro Click V2 Vertical rejects most LED commands. |
| .app bundle key remapping | Requires re-grant | Only with ad-hoc signing. Sign with a stable identity and the grants survive rebuilds. |
| Side buttons programmed as shortcuts | Learn required | A mouse whose onboard memory maps side buttons to keyboard shortcuts never emits mouse button events. Use **Learn button** in the Mouse tab: the app binds the chord read from the device's own HID interface. |

## Supported Devices

Primary test devices (hardware-verified):
- **Razer BlackWidow V4 Pro** — RGB ✅, key remap ✅, firmware query ✅
- **Razer Pro Click V2 Vertical Edition** — button remap ✅, desktop switching ✅
- **Razer DeathAdder V2** (PID `0x0084`) — DPI ✅, RGB ✅ (logo + scroll wheel), button remap via device chords ✅ — verified on a MacBook (Apple Silicon, macOS 26)

See [device database](Sources/RazerControl/Core/DeviceDB/) for all 39 supported devices.

## Requirements

- macOS 13 (Ventura) or later
- Intel or Apple Silicon Mac
- Razer USB device

## Install

### From source (recommended for development)

```bash
git clone https://github.com/YOUR_USERNAME/RazerControl.git
cd RazerControl
swift build
swift run RazerControl
```

### As .app bundle

```bash
./Scripts/build-app.sh debug
open dist/RazerControl.app
```

### Hardware diagnostic

```bash
swift Scripts/diagnose.swift
```

## Permissions

| Feature | Permission | How to grant |
|---------|-----------|-------------|
| Device Detection | None | Works immediately |
| RGB Lighting | Input Monitoring | System Settings > Privacy & Security > Input Monitoring |
| DPI Settings | Input Monitoring | Same as above |
| Key/Mouse Remapping | Accessibility | System Settings > Privacy & Security > Accessibility |

When running via `swift run`, Accessibility permission is inherited from Terminal.
When running as .app, grant permission to `RazerControl.app` in System Settings.

`IOHIDManagerOpen` fails with `0xE00002E2` (`kIOReturnNotPermitted`) until Input
Monitoring is granted: mice expose keyboard interfaces, so macOS gates the open
behind that permission. Without it every protocol command (DPI, RGB, firmware
query) silently goes nowhere — only the vendor-specific interface opens, and it
never answers.

`Scripts/build-app.sh` signs with the `RazerControl Dev` identity when one exists
in the keychain, falling back to ad-hoc. Ad-hoc signatures change on every build,
so macOS ties the TCC grants to a code directory hash that no longer matches and
the permission silently stops working while still appearing enabled. A self-signed
code-signing certificate keeps the designated requirement stable across rebuilds.

## Architecture

```
Sources/RazerControl/
├── App/           Entry point, AppDelegate
├── Core/
│   ├── HID/       IOKit device discovery + USB communication
│   ├── Protocol/  Razer 90-byte USB packet format, CRC, commands
│   ├── DeviceDB/  Static database of 39 Razer PIDs + capabilities
│   └── Permissions/ TCC permission checking
├── Features/
│   ├── KeyMapping/ CGEventTap key/mouse remapping + SpaceSwitcher
│   ├── RGB/        Lighting effect commands
│   └── Profiles/   JSON profiles in ~/Library/Application Support/
└── UI/
    ├── Theme/     Dark theme (Razer green #00FF00)
    ├── Keyboard/  Visual keyboard layout + key mapper
    ├── Mouse/     Vertical mouse layout + button mapper
    ├── Lighting/  Color picker + effect selector + preview
    └── Setup/     Permission request wizard
```

## Technical Details

### USB Protocol
- 90-byte packets: `[status][txid][remaining][proto][size][class][cmd][args...][crc][reserved]`
- CRC = XOR of bytes 2..87
- USB Control Transfer: requestType=0x21, request=0x09, value=0x300, index=0x02
- BlackWidow V4 Pro uses Extended protocol (class 0x0F), transaction ID 0x1F
- Working USB interface: UsagePage 0x0001, Usage 0x0000

### Space Switching
Uses private SkyLight framework (`SLSManagedDisplaySetCurrentSpace`) for desktop switching.
Works on external monitors. Does not work on MacBook builtin display in multi-monitor setups.

## Tests

```bash
swift test  # 43 unit tests
```

## License

GPLv2 — Compatible with [OpenRazer](https://github.com/openrazer/openrazer) from which the device database and protocol documentation are derived.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to add new devices and submit changes.

## Acknowledgments

- [OpenRazer](https://github.com/openrazer/openrazer) — USB protocol documentation and device database
- [razer-macos](https://github.com/1kc/razer-macos) — macOS RGB control reference
