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
- **RGB Lighting** — Static, Breathing, Spectrum, Wave (with speed control), Off. Does not require Accessibility.
- **Key Remapping** — Remap any standard key to shortcuts (Cmd+W, Cmd+T, etc), keystrokes, or disable.
- **Mouse Button Remapping** — Remap side buttons to shortcuts or desktop switching.
- **Desktop Switching** — Mouse buttons can switch macOS Spaces via private SkyLight API (external monitor).
- **Multiple Layouts** — QWERTY (US), QWERTZ (DE/CH), AZERTY (FR) keyboard layouts.
- **Persistent Mappings** — All key and mouse mappings saved to disk, auto-restored on launch.
- **No Root Required** — Uses IOKit HID Manager, no kernel extensions or sudo needed.
- **Device Identification** — Database of USB product IDs for keyboards, mice, and accessories. An entry does not imply support for all features or transports.
- **Auto-Detection** — Devices detected automatically via USB hotplug monitoring.

### Known Limitations

| Feature | Status | Reason |
|---------|--------|--------|
| Macro keys (M1-M8) | Not working | V4 Pro macro keys use proprietary HID protocol. Workaround: configure as F13-F17 via Synapse on Boot Camp, then remap here. |
| Switch desktop on MacBook display | Not working | SkyLight API only works on external monitors in multi-monitor setups. Same limitation as yabai. |
| Ctrl+Right/Left (Mission Control) | Not injectable | macOS blocks synthetic keyboard events for Mission Control. Needs DriverKit. |
| Mouse RGB | Not supported | Pro Click V2 Vertical rejects most LED commands. |
| Mouse DPI | Not implemented | Sliders and presets currently change UI state only; hardware DPI is not read or written. |
| .app bundle key remapping | Requires re-grant | Ad-hoc signed .app changes identity each build. Use `swift run` for development. |

## Supported Devices

Primary test devices (hardware-verified):
- **Razer BlackWidow V4 Pro** — RGB ✅, key remap ✅, firmware query ✅
- **Razer Pro Click V2 Vertical Edition** — button remap ✅, desktop switching ✅

See the [device database](Sources/RazerControl/Core/DeviceDB/) for recognized product IDs and hardware specifications. Entries for the DeathAdder V2 X HyperSpeed and Basilisk V3 X HyperSpeed are for device identification; hardware DPI controls and Bluetooth support are not validated for these models.

## Requirements

- macOS 13 (Ventura) or later
- Intel or Apple Silicon Mac
- Razer USB device

## Install

### From source (recommended for development)

```bash
git clone https://github.com/scka-de/razer-macos-control.git
cd razer-macos-control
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

By default, the script lists Razer HID interfaces (product name, VID/PID,
transport, usage page/usage, and advertised report sizes) and checks the
current process's Accessibility and Input Monitoring permissions. It does
not open HID devices, send feature reports, or change lighting or settings.
Serial numbers and raw keyboard input are omitted.

For an optional firmware query, use a specific USB product ID and the
transaction ID for its firmware command. For example, the standard OpenRazer
keyboard firmware query uses `0xFF`:

```bash
swift Scripts/diagnose.swift --firmware 0x028D 0xFF
```

This opens only eligible USB interfaces for the specified PID and sends a
firmware request; quit competing device-control apps and disconnect other
devices with that PID first. A failed reply is not proof of incompatibility.
The firmware query does not test RGB or other features. Test lighting
manually in the app if you choose.

See `swift Scripts/diagnose.swift --help` for details.

## Permissions

| Feature | Permission | How to grant |
|---------|-----------|-------------|
| RGB Lighting | No Accessibility required | Operating system and device HID access restrictions may still apply |
| Device Detection | Usually none | See HID access-denied troubleshooting below |
| Key/Mouse Remapping | Accessibility | System Settings > Privacy > Accessibility |
| DPI Settings | Not applicable | Hardware DPI reading and writing are not implemented. |

When running via `swift run`, Accessibility permission is inherited from Terminal.
When running as .app, grant permission to `RazerControl.app` in System Settings.

If the app reports HID access denied (`0xE00002E2`, `kIOReturnNotPermitted`), a device interface may be restricted by macOS. Check **System Settings > Privacy & Security > Input Monitoring** for the app, or for the launcher (such as Terminal or your IDE) if you use `swift run`. Input Monitoring is separate from Accessibility; enabling Accessibility alone may not resolve HID access. Quit and reopen the same app or launcher after changing permissions, and select **Rescan** from the device menu. No sudo is needed. A device being listed does not by itself prove that feature reports can be sent.

## Architecture

```
Sources/RazerControl/
├── App/           Entry point, AppDelegate
├── Core/
│   ├── HID/       IOKit device discovery + USB communication
│   ├── Protocol/  Razer 90-byte USB packet format, CRC, commands
│   ├── DeviceDB/  Static database of Razer PIDs + hardware capabilities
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
swift test
```

## License

GPLv2 — Compatible with [OpenRazer](https://github.com/openrazer/openrazer) from which the device database and protocol documentation are derived.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how to add new devices and submit changes.

## Acknowledgments

- [OpenRazer](https://github.com/openrazer/openrazer) — USB protocol documentation and device database
- [razer-macos](https://github.com/1kc/razer-macos) — macOS RGB control reference
