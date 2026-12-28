# Contributing to RazerControl

## Adding Support for a New Device

1. Find the device's USB PID in the [OpenRazer source](https://github.com/openrazer/openrazer)
2. Add a `DeviceInfo` entry in the appropriate file under `Sources/RazerControl/Core/DeviceDB/`
3. Specify capabilities: RGB zones, macro keys, matrix dimensions, protocol version
4. Test with a real device if possible
5. Submit a PR with the device name in the title

## Development Setup

```bash
# Clone
git clone https://github.com/YOUR_USERNAME/RazerControl.git
cd RazerControl

# Build
swift build

# Run
swift run RazerControl
```

Requires: macOS 13+, Xcode 15+ (for Swift 5.9+), no external dependencies.

## Code Guidelines

- Use SwiftUI for all new views
- Follow existing theme system (Color.razer*, RazerFont.*, .razerCard())
- Keep USB protocol code in Core/Protocol/
- Device-specific logic goes in Core/DeviceDB/
- No external dependencies unless absolutely necessary

## Testing

For a new device or a compatibility report:

- Start with `swift Scripts/diagnose.swift` and share the output after
  checking it for personal details. It omits serial numbers, does not
  record keystrokes, and does not change settings.
- Include the exact connection mode (USB cable, USB dongle, or Bluetooth),
  the tested app revision, and the specific features that work or fail.
- Firmware probing is opt-in. If the correct firmware transaction ID is
  known, run `swift Scripts/diagnose.swift --firmware 0xPID 0xTX`, replacing
  both hexadecimal values. See `--help`. A firmware reply or database entry
  alone is not evidence that RGB, DPI, or remapping works.
- State which features you actually tested on physical hardware. If you
  did not test a feature, mark it as unverified. If desired, test RGB
  explicitly in the app and restore your preferred lighting afterward;
  the standalone script no longer sends any lighting commands.

Hardware-free diagnostic checks:

```bash
swift Scripts/diagnose.swift --self-test
```

- Test RGB commands with a real device before submitting
- Use the Test Input field in the Keyboard tab to verify key mappings
- Check that the app builds on both Intel and Apple Silicon

## License

By contributing, you agree that your contributions will be licensed under GPLv2.
