import Foundation
import IOKit
import IOKit.hid
import Combine

// MARK: - HID Manager

/// The manager's system calls are injectable so lifecycle bookkeeping can be
/// exercised without opening or listening to real HID devices in tests.
struct HIDManagerOperations {
    let create: () -> IOHIDManager?
    let configure: (IOHIDManager, UnsafeMutableRawPointer) -> Void
    let open: (IOHIDManager) -> IOReturn
    let detach: (IOHIDManager) -> Void
    let close: (IOHIDManager) -> Void
}

/// Discovers and monitors Razer USB devices using IOKit HID Manager.
/// Collects ALL USB interfaces per physical device. The HIDDevice then
/// tries each interface when sending commands.
@MainActor
final class RazerHIDManager: ObservableObject {
    @Published var connectedDevices: [RazerHIDDevice] = []
    @Published var lastError: String?

    private var hidManager: IOHIDManager?
    private var isRunning = false
    private let operations: HIDManagerOperations

    init(operations: HIDManagerOperations? = nil) {
        self.operations = operations ?? Self.liveOperations
    }

    // MARK: - Start / Stop

    /// Returns true only if all matched interfaces were opened successfully.
    /// A failed global open can still enumerate individual devices; keep
    /// that discovery active until the user retries or stops scanning.
    @discardableResult
    func start() -> Bool {
        guard !isRunning else { return true }

        // A previous open failure may have left discovery scheduled.
        // Release that manager before retrying instead of replacing it.
        stop()
        lastError = nil

        hidManager = operations.create()
        guard let manager = hidManager else {
            lastError = "Failed to create HID Manager"
            return false
        }

        operations.configure(manager, Unmanaged.passUnretained(self).toOpaque())

        let openResult = operations.open(manager)
        if let message = Self.openErrorMessage(openResult) {
            lastError = message
            print("[RazerHID] \(message)")
            // Do not assume every interface is inaccessible: RazerHIDDevice
            // still opens individual interfaces for feature reports. Keep
            // discovery as before, but make the open failure explicit.
            return false
        }

        isRunning = true
        print("[RazerHID] Manager started, scanning for devices...")
        return true
    }

    func stop() {
        // Even when IOHIDManagerOpen failed, the manager was scheduled.
        guard let manager = hidManager else { return }
        hidManager = nil
        isRunning = false

        operations.detach(manager)
        for device in connectedDevices { device.close() }
        connectedDevices.removeAll()
        operations.close(manager)
        print("[RazerHID] Manager stopped")
    }

    private static var liveOperations: HIDManagerOperations {
        HIDManagerOperations(
            create: { IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone)) },
            configure: { manager, selfPtr in
                // Match only Razer devices (vendor ID 0x1532)
                let matchDict: [String: Any] = [kIOHIDVendorIDKey: RazerUSB.vendorId]
                IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)

                IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, sender, device in
                    guard let context, let sender else { return }
                    let mgr = Unmanaged<RazerHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let source = Unmanaged<IOHIDManager>.fromOpaque(sender).takeUnretainedValue()
                    Task { @MainActor in
                        // Ignore discovery work queued by a manager before Rescan/Stop.
                        guard mgr.hidManager === source else { return }
                        mgr.deviceConnected(device)
                    }
                }, selfPtr)

                IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, sender, device in
                    guard let context, let sender else { return }
                    let mgr = Unmanaged<RazerHIDManager>.fromOpaque(context).takeUnretainedValue()
                    let source = Unmanaged<IOHIDManager>.fromOpaque(sender).takeUnretainedValue()
                    Task { @MainActor in
                        guard mgr.hidManager === source else { return }
                        mgr.deviceDisconnected(device)
                    }
                }, selfPtr)

                IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            },
            open: { IOHIDManagerOpen($0, IOOptionBits(kIOHIDOptionsTypeNone)) },
            detach: { manager in
                IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
                IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
                IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            },
            close: { _ = IOHIDManagerClose($0, IOOptionBits(kIOHIDOptionsTypeNone)) }
        )
    }

    nonisolated static func openErrorMessage(_ result: IOReturn) -> String? {
        guard result != kIOReturnSuccess else { return nil }

        let code = String(format: "0x%08X", UInt32(bitPattern: result))
        if result == kIOReturnNotPermitted {
            return "HID access denied (\(code)). Check Input Monitoring for the app or its launcher (e.g. Terminal), then restart and Rescan. Accessibility is separate."
        }
        return "Failed to open HID Manager: \(code)"
    }

    // MARK: - Device Events

    /// Admit Generic Desktop interfaces as before, plus the BlackWidow V3's
    /// Consumer Control interface, which accepts Razer lighting feature reports.
    /// Keep the additional usage scoped to the hardware verified in issue #13.
    nonisolated static func acceptsInterface(pid: Int, usagePage: Int, usage: Int) -> Bool {
        usagePage == 0x0001 || (pid == 0x024E && usagePage == 0x000C && usage == 0x0001)
    }

    private func deviceConnected(_ ioDevice: IOHIDDevice) {
        guard let pid = IOHIDDeviceGetProperty(ioDevice, kIOHIDProductIDKey as CFString) as? Int else { return }
        let usagePage = IOHIDDeviceGetProperty(ioDevice, kIOHIDPrimaryUsagePageKey as CFString) as? Int ?? 0
        let usage = IOHIDDeviceGetProperty(ioDevice, kIOHIDPrimaryUsageKey as CFString) as? Int ?? 0

        guard Self.acceptsInterface(pid: pid, usagePage: usagePage, usage: usage) else { return }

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
            operations.detach(manager)
            operations.close(manager)
        }
    }
}
