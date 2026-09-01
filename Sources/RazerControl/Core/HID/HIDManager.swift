import Foundation
import IOKit
import IOKit.hid
import Combine
import os

let hidLog = Logger(subsystem: "com.razercontrol.app", category: "hid")

// MARK: - HID Manager

/// Discovers and monitors Razer USB devices using IOKit HID Manager.
/// Collects ALL USB interfaces per physical device. The HIDDevice then
/// tries each interface when sending commands.
@MainActor
final class RazerHIDManager: ObservableObject {
    @Published var connectedDevices: [RazerHIDDevice] = []
    @Published var lastError: String?

    private var hidManager: IOHIDManager?
    private var reportBuffers: [UnsafeMutablePointer<UInt8>] = []
    private var isRunning = false

    // MARK: - Start / Stop

    func start() {
        guard !isRunning else { return }

        hidManager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        guard let manager = hidManager else {
            lastError = "Failed to create HID Manager"
            return
        }

        // Match only Razer devices (vendor ID 0x1532)
        let matchDict: [String: Any] = [kIOHIDVendorIDKey: RazerUSB.vendorId]
        IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            let mgr = Unmanaged<RazerHIDManager>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in mgr.deviceConnected(device) }
        }, selfPtr)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            let mgr = Unmanaged<RazerHIDManager>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in mgr.deviceDisconnected(device) }
        }, selfPtr)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)

        // Not fatal: kIOReturnNotPermitted (0xE00002E2) means Input Monitoring was not
        // granted. Mice expose keyboard interfaces, so macOS gates the open behind it.
        // Matching callbacks still fire, so devices are still discovered — keep running
        // and surface the error instead of leaving a half-started manager behind.
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult != kIOReturnSuccess {
            lastError = openResult == kIOReturnNotPermitted
                ? "Grant Input Monitoring in System Settings > Privacy & Security to control devices."
                : "Failed to open HID Manager: \(String(format: "0x%08X", openResult))"
            print("[RazerHID] Open failed: \(String(format: "0x%08X", openResult)) — \(lastError ?? "")")
        }

        isRunning = true
        print("[RazerHID] Manager started, scanning for devices...")
    }

    func stop() {
        guard isRunning, let manager = hidManager else { return }
        for device in connectedDevices { device.close() }
        connectedDevices.removeAll()
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        hidManager = nil
        isRunning = false
        print("[RazerHID] Manager stopped")
    }

    // MARK: - Device Events

    private func deviceConnected(_ ioDevice: IOHIDDevice) {
        guard let pid = IOHIDDeviceGetProperty(ioDevice, kIOHIDProductIDKey as CFString) as? Int else { return }
        let usagePage = IOHIDDeviceGetProperty(ioDevice, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
        let usage = IOHIDDeviceGetProperty(ioDevice, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0

        watchInputReports(ioDevice, usagePage: usagePage, usage: usage)

        // Skip vendor-specific interfaces (UsagePage 0x0059) — they don't accept feature reports
        // Keep all Generic Desktop (0x0001) interfaces — we'll try them all when sending
        guard usagePage == 0x0001 else { return }

        // If we already have this PID, add the interface to existing device
        if let existing = connectedDevices.first(where: { $0.productId == UInt16(pid) }) {
            existing.addInterface(ioDevice)
            let count = existing.interfaces.count
            print("[RazerHID] +interface for \(existing.productName) [UP:\(String(format: "0x%04X", usagePage)) U:\(String(format: "0x%04X", usage))] (total: \(count))")
            return
        }

        // New device
        guard let device = RazerHIDDevice(ioDevice: ioDevice) else { return }
        connectedDevices.append(device)
        print("[RazerHID] Connected: \(device.productName) [UP:\(String(format: "0x%04X", usagePage)) U:\(String(format: "0x%04X", usage))]")
    }

    /// Mice with onboard shortcut programming send their side buttons as keystrokes
    /// on their own keyboard interface. Reading those reports identifies the button
    /// by the device it came from — the real keyboard cannot be confused with it,
    /// whatever chord the mouse is currently programmed to send.
    private func watchInputReports(_ ioDevice: IOHIDDevice, usagePage: Int, usage: Int) {
        guard usagePage == 0x01, usage == 0x06 else { return }

        let size = 64
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        buffer.initialize(repeating: 0, count: size)
        reportBuffers.append(buffer)

        IOHIDDeviceOpen(ioDevice, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDDeviceScheduleWithRunLoop(ioDevice, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDDeviceRegisterInputReportCallback(ioDevice, buffer, size, { _, _, _, _, _, report, length in
            // Boot keyboard report: [modifiers, reserved, keycode, ...]
            guard length >= 3 else { return }
            let modifiers = report[0]
            let keycode = report[2]
            guard keycode != 0 else { return }   // key release
            let chord = UInt16(modifiers) << 8 | UInt16(keycode)
            hidLog.notice("device chord 0x\(String(chord, radix: 16), privacy: .public)")
            DispatchQueue.main.async { MouseMapper.deviceChord(chord) }
        }, nil)
    }

    private func deviceDisconnected(_ ioDevice: IOHIDDevice) {
        guard let pid = IOHIDDeviceGetProperty(ioDevice, kIOHIDProductIDKey as CFString) as? Int else { return }

        // Remove the interface from the device
        if let device = connectedDevices.first(where: { $0.productId == UInt16(pid) }) {
            device.interfaces.removeAll { $0 === ioDevice }

            // If no interfaces left, remove the device entirely
            if device.interfaces.isEmpty {
                connectedDevices.removeAll { $0.productId == UInt16(pid) }
                print("[RazerHID] Disconnected: \(device.productName)")
            }
        }
    }

    // MARK: - Lookup

    func device(withPID pid: UInt16) -> RazerHIDDevice? {
        connectedDevices.first { $0.productId == pid }
    }

    func devices(ofType type: RazerDeviceType) -> [RazerHIDDevice] {
        connectedDevices.filter { device in
            DeviceDatabase.shared.lookup(pid: device.productId)?.type == type
        }
    }

    deinit {
        if let manager = hidManager {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
    }
}
