import Foundation
import SwiftUI
import Combine
import os

// MARK: - Connected Device (HID + Database info combined)

@MainActor
class ConnectedDevice: Identifiable, ObservableObject {
    let id = UUID()
    let hidDevice: RazerHIDDevice
    let info: RazerDeviceInfo

    @Published var macroKeysInitialized = false
    @Published var currentBrightness: Double = 1.0
    @Published var firmwareVersion: String?
    @Published var currentDPI: Int = 1600

    var name: String { info.name }
    var type: RazerDeviceType { info.type }
    var pid: UInt16 { info.pid }
    var productName: String { hidDevice.productName }

    var icon: String {
        switch type {
        case .keyboard: return "keyboard"
        case .mouse: return "computermouse"
        case .accessory: return "cable.connector"
        case .headset: return "headphones"
        }
    }

    init(hidDevice: RazerHIDDevice, info: RazerDeviceInfo) {
        self.hidDevice = hidDevice
        self.info = info
    }

    // MARK: - Macro Keys

    func initMacroKeys() -> Bool {
        guard info.macroKeyCount > 0 else { return false }
        let success = hidDevice.initMacroKeys(transactionId: info.transactionId)
        if success { macroKeysInitialized = true }
        return success
    }

    // MARK: - Lighting

    /// Default LED for this device — keyboards use backlight, mice use none (all)
    var defaultLED: RazerLED {
        info.zones.first?.led ?? (type == .keyboard ? .backlight : .none)
    }

    func setStaticColor(_ color: Color, led: RazerLED? = nil) -> Bool {
        let (r, g, b) = color.rgbBytes
        return hidDevice.setStaticColor(
            r: r, g: g, b: b, led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setStaticColor(r: UInt8, g: UInt8, b: UInt8, led: RazerLED? = nil) -> Bool {
        hidDevice.setStaticColor(
            r: r, g: g, b: b, led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setWaveEffect(direction: RazerWaveDirection = .leftToRight, speed: UInt8 = 0x60,
                       led: RazerLED? = nil) -> Bool {
        hidDevice.setWaveEffect(
            direction: direction, speed: speed, led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setSpectrumEffect(led: RazerLED? = nil) -> Bool {
        hidDevice.setSpectrumEffect(
            led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setBreathingEffect(_ color: Color, led: RazerLED? = nil) -> Bool {
        let (r, g, b) = color.rgbBytes
        return hidDevice.setBreathingEffect(
            r: r, g: g, b: b, led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setOff(led: RazerLED? = nil) -> Bool {
        hidDevice.setOff(
            led: led ?? defaultLED,
            protocol: info.protocolVersion,
            transactionId: info.transactionId
        )
    }

    func setBrightness(_ value: Double, led: RazerLED? = nil) -> Bool {
        let byte = UInt8(max(0, min(255, value * 255)))
        let success = hidDevice.setBrightness(byte, led: led ?? defaultLED, transactionId: info.transactionId)
        if success { currentBrightness = value }
        return success
    }

    // MARK: - DPI

    @discardableResult
    func setDPI(_ dpi: Int) -> Bool {
        guard info.features.contains(.dpiControl) else { return false }
        let clamped = UInt16(max(100, min(info.dpiMax ?? 1600, dpi)))
        let success = hidDevice.setDPI(clamped, transactionId: info.transactionId)
        if success { currentDPI = Int(clamped) }
        print("[Device] setDPI \(clamped) -> \(success)")
        return success
    }

    /// LEDs an effect should be sent to: every zone in the database, or the
    /// single default LED for devices with no zone list.
    var effectLEDs: [RazerLED] {
        info.zones.isEmpty ? [defaultLED] : info.zones.map(\.led)
    }

    /// Paint every zone one colour through the matrix. Returns false when the
    /// device has no zone list to address.
    func setMatrixColor(_ color: Color) -> Bool {
        guard info.zones.count > 1 else { return false }
        let (r, g, b) = color.rgbBytes
        return hidDevice.setMatrixColors(
            Array(repeating: (r, g, b), count: info.zones.count),
            transactionId: info.transactionId
        )
    }

    func queryFirmware() {
        firmwareVersion = hidDevice.getFirmwareVersion(transactionId: info.transactionId)
    }
}

// MARK: - Device Manager (central coordination)

@MainActor
class DeviceManager: ObservableObject {
    @Published var devices: [ConnectedDevice] = []
    @Published var selectedDevice: ConnectedDevice?
    @Published var isScanning = false
    @Published var lastError: String?

    /// Active key mappings: HID keycode → action
    @Published var keyMappings: [UInt8: KeyAction] = [:]
    @Published var isRemappingActive = false

    let keyMapper = KeyMapper()
    let mouseMapper = MouseMapper()
    let profileManager = ProfileManager()

    /// Lighting settings currently shown in the UI. Held here, not in the view, so
    /// profiles can capture and restore them.
    @Published var lighting = LightingConfig()

    /// Active mouse button mappings: button number → action
    @Published var mouseMappings: [Int: KeyAction] = [:]
    @Published var isMouseRemappingActive = false

    private let hidManager = RazerHIDManager()
    private var cancellables = Set<AnyCancellable>()

    private static let keyMappingsKey = "SavedKeyMappings"
    private static let mouseMappingsKey = "SavedMouseMappings"

    init() {
        // Observe HID manager for device changes
        hidManager.$connectedDevices
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hidDevices in
                self?.syncDevices(hidDevices)
            }
            .store(in: &cancellables)

        hidManager.$lastError
            .receive(on: DispatchQueue.main)
            .assign(to: &$lastError)

        // Load saved mappings
        loadMappings()
        mouseMapper.loadChordBindings()
    }

    // MARK: - Scanning

    func startScanning() {
        isScanning = true
        hidManager.start()
    }

    func stopScanning() {
        hidManager.stop()
        isScanning = false
    }

    // MARK: - Sync HID devices with ConnectedDevice wrappers

    private func syncDevices(_ hidDevices: [RazerHIDDevice]) {
        // Add new devices
        for hidDevice in hidDevices {
            if !devices.contains(where: { $0.pid == hidDevice.productId }) {
                if let info = DeviceDatabase.shared.lookup(pid: hidDevice.productId) {
                    let connected = ConnectedDevice(hidDevice: hidDevice, info: info)
                    devices.append(connected)
                    print("[DeviceManager] Added: \(connected.name)")

                    // Auto-select first device
                    if selectedDevice == nil {
                        selectedDevice = connected
                    }
                } else {
                    // Unknown Razer device — still show it
                    let unknownInfo = RazerDeviceInfo(
                        pid: hidDevice.productId,
                        name: hidDevice.productName,
                        type: hidDevice.guessedType,
                        features: [.staticEffect, .brightnessCtrl],
                        proto: .standard,
                        txId: RazerTransactionID.standard.rawValue
                    )
                    let connected = ConnectedDevice(hidDevice: hidDevice, info: unknownInfo)
                    devices.append(connected)
                    print("[DeviceManager] Added unknown Razer device: \(hidDevice.productName) (PID: \(String(format: "0x%04X", hidDevice.productId)))")

                    if selectedDevice == nil {
                        selectedDevice = connected
                    }
                }
            }
        }

        // Remove disconnected devices
        devices.removeAll { connected in
            !hidDevices.contains(where: { $0.productId == connected.pid })
        }

        // Fix selection if needed
        if let sel = selectedDevice, !devices.contains(where: { $0.id == sel.id }) {
            selectedDevice = devices.first
        }
    }

    // MARK: - Convenience

    var selectedKeyboard: ConnectedDevice? {
        selectedDevice?.type == .keyboard ? selectedDevice : devices.first { $0.type == .keyboard }
    }

    var selectedMouse: ConnectedDevice? {
        selectedDevice?.type == .mouse ? selectedDevice : devices.first { $0.type == .mouse }
    }

    var hasDevices: Bool { !devices.isEmpty }

    // MARK: - Key Mapping

    /// Save a key mapping: source HID keycode → target action
    func setKeyMapping(sourceHID: UInt8, action: KeyAction) {
        keyMappings[sourceHID] = action
        print("[DeviceManager] Mapped HID 0x\(String(format: "%02X", sourceHID)) → \(action)")
        saveMappings()

        if !isRemappingActive {
            startRemapping()
        } else {
            keyMapper.updateMappings(keyMappings)
        }
    }

    func clearKeyMapping(sourceHID: UInt8) {
        keyMappings.removeValue(forKey: sourceHID)
        saveMappings()
        if keyMappings.isEmpty {
            stopRemapping()
        } else {
            keyMapper.updateMappings(keyMappings)
        }
    }

    /// Start the CGEventTap to intercept and remap keys
    func startRemapping() {
        guard !keyMappings.isEmpty else { return }

        // Check and prompt for Accessibility before starting
        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            lastError = "Grant Accessibility to RazerControl in System Settings, then try again"
            return
        }

        keyMapper.start(with: keyMappings)
        isRemappingActive = keyMapper.isActive
        if let err = keyMapper.error {
            lastError = err
        } else {
            lastError = nil
        }
    }

    /// Stop remapping
    func stopRemapping() {
        keyMapper.stop()
        isRemappingActive = false
    }

    // MARK: - Mouse Mapping

    func setMouseMapping(button: Int, action: KeyAction) {
        mouseMappings[button] = action
        print("[DeviceManager] Mouse button \(button) → \(action)")
        saveMappings()

        if !isMouseRemappingActive {
            startMouseRemapping()
        } else {
            mouseMapper.updateMappings(mouseMappings)
        }
    }

    func startMouseRemapping() {
        mouseLog.notice("startMouseRemapping: \(self.mouseMappings.count) mappings, AX trusted \(AXIsProcessTrusted())")
        guard !mouseMappings.isEmpty else { return }

        if !AXIsProcessTrusted() {
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
            AXIsProcessTrustedWithOptions(options)
            lastError = "Grant Accessibility to RazerControl in System Settings, then try again"
            return
        }

        mouseMapper.start(with: mouseMappings)
        isMouseRemappingActive = mouseMapper.isActive
        if let err = mouseMapper.error {
            lastError = err
        } else {
            lastError = nil
        }
    }

    func stopMouseRemapping() {
        mouseMapper.stop()
        isMouseRemappingActive = false
    }

    // MARK: - Profiles

    /// Snapshot of everything the app currently drives on this device
    func captureProfile(named name: String, for device: ConnectedDevice) -> DeviceProfile {
        var profile = profileManager.createProfile(name: name, for: device)
        profile.lighting = lighting
        profile.keyMappings = keyMappings
        profile.mouseMappings = mouseMappings
        profile.chordBindings = mouseMapper.chordBindings
        profile.dpi = device.currentDPI
        profileManager.updateProfile(profile)
        return profile
    }

    func applyProfile(_ profile: DeviceProfile, to device: ConnectedDevice) {
        lighting = profile.lighting
        profileManager.applyLighting(from: profile, to: device)

        keyMappings = profile.keyMappings
        mouseMappings = profile.mouseMappings ?? [:]
        mouseMapper.replaceChordBindings(profile.chordBindings ?? [:])
        saveMappings()

        stopMouseRemapping()
        if !mouseMappings.isEmpty { startMouseRemapping() }

        if let dpi = profile.dpi { device.setDPI(dpi) }

        profileManager.activeProfileId = profile.id
    }

    // MARK: - Persistence

    private func saveMappings() {
        let encoder = JSONEncoder()

        // Save key mappings (convert UInt8 keys to String for JSON)
        let keyDict = Dictionary(uniqueKeysWithValues: keyMappings.map { (String($0.key), $0.value) })
        if let data = try? encoder.encode(keyDict) {
            UserDefaults.standard.set(data, forKey: Self.keyMappingsKey)
        }

        // Save mouse mappings (convert Int keys to String for JSON)
        let mouseDict = Dictionary(uniqueKeysWithValues: mouseMappings.map { (String($0.key), $0.value) })
        if let data = try? encoder.encode(mouseDict) {
            UserDefaults.standard.set(data, forKey: Self.mouseMappingsKey)
        }

        print("[DeviceManager] Saved \(keyMappings.count) key + \(mouseMappings.count) mouse mappings")
    }

    private func loadMappings() {
        let decoder = JSONDecoder()

        // Load key mappings
        if let data = UserDefaults.standard.data(forKey: Self.keyMappingsKey),
           let dict = try? decoder.decode([String: KeyAction].self, from: data) {
            keyMappings = Dictionary(uniqueKeysWithValues: dict.compactMap { k, v in
                UInt8(k).map { ($0, v) }
            })
            print("[DeviceManager] Loaded \(keyMappings.count) key mappings")
        }

        // Load mouse mappings
        if let data = UserDefaults.standard.data(forKey: Self.mouseMappingsKey),
           let dict = try? decoder.decode([String: KeyAction].self, from: data) {
            mouseMappings = Dictionary(uniqueKeysWithValues: dict.compactMap { k, v in
                Int(k).map { ($0, v) }
            })
            print("[DeviceManager] Loaded \(mouseMappings.count) mouse mappings")
        }

        // Auto-start remapping if mappings exist
        if !keyMappings.isEmpty { startRemapping() }
        if !mouseMappings.isEmpty { startMouseRemapping() }
    }

    /// Build a KeyAction from captured key info
    func makeAction(fromCGKeyCode cgKey: UInt16, modifiers: NSEvent.ModifierFlags) -> KeyAction {
        // Find the HID code for this CG keycode
        let hidCode = KeyCodeMap.hidToCG.first(where: { $0.value == cgKey })?.key ?? 0

        let hasModifiers = modifiers.contains(.command) || modifiers.contains(.shift) ||
                           modifiers.contains(.option) || modifiers.contains(.control)

        if hasModifiers {
            var modByte: UInt8 = 0
            if modifiers.contains(.command) { modByte |= 0x01 }
            if modifiers.contains(.shift) { modByte |= 0x02 }
            if modifiers.contains(.option) { modByte |= 0x04 }
            if modifiers.contains(.control) { modByte |= 0x08 }
            return .shortcut(modifiers: modByte, key: hidCode)
        } else {
            return .keystroke(hidCode)
        }
    }
}

// MARK: - Color → RGB bytes

extension Color {
    var rgbBytes: (UInt8, UInt8, UInt8) {
        let nsColor = NSColor(self)
        guard let rgb = nsColor.usingColorSpace(.deviceRGB) else {
            return (0, 255, 0) // fallback green
        }
        return (
            UInt8(max(0, min(255, rgb.redComponent * 255))),
            UInt8(max(0, min(255, rgb.greenComponent * 255))),
            UInt8(max(0, min(255, rgb.blueComponent * 255)))
        )
    }
}
