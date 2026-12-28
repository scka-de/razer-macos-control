import IOKit
import IOKit.hid
import Testing
@testable import RazerControl

@Suite("HID Interface Selection")
struct HIDManagerTests {
    @Test("BlackWidow V3 Consumer Control interface is admitted")
    func blackwidowV3ConsumerControl() {
        #expect(RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x000C, usage: 0x0001))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x000C, usage: 0x0002))
    }

    @Test("Successful HID open has no error")
    func successfulOpen() {
        #expect(RazerHIDManager.openErrorMessage(kIOReturnSuccess) == nil)
    }

    @Test("Restricted HID access suggests Input Monitoring, not Accessibility")
    func deniedOpen() {
        let message = RazerHIDManager.openErrorMessage(kIOReturnNotPermitted)
        #expect(message?.contains("0xE00002E2") == true)
        #expect(message?.contains("Input Monitoring") == true)
        #expect(message?.contains("Accessibility is separate") == true)
        #expect(message?.contains("Rescan") == true)
    }

    @Test("Other HID errors retain their own code without permissions advice")
    func otherOpenError() {
        let message = RazerHIDManager.openErrorMessage(kIOReturnExclusiveAccess)
        #expect(message == "Failed to open HID Manager: 0xE00002C5")
    }

    @Test("Retry releases a manager whose open failed")
    @MainActor
    func retryAfterDeniedOpen() throws {
        var opened: [IOHIDManager] = []
        var configured: [IOHIDManager] = []
        var detached: [IOHIDManager] = []
        var closed: [IOHIDManager] = []
        // These are inert manager objects: configure/open/close are mocked,
        // so the test never matches devices or registers input callbacks.
        let operations = HIDManagerOperations(
            create: { IOHIDManagerCreate(kCFAllocatorDefault, 0) },
            configure: { manager, _ in configured.append(manager) },
            open: { manager in
                opened.append(manager)
                return opened.count == 1 ? kIOReturnNotPermitted : kIOReturnSuccess
            },
            detach: { detached.append($0) },
            close: { closed.append($0) }
        )
        let manager = RazerHIDManager(operations: operations)

        #expect(!manager.start())
        #expect(manager.lastError?.contains("Input Monitoring") == true)
        #expect(opened.count == 1)
        #expect(detached.isEmpty)
        #expect(closed.isEmpty)

        #expect(manager.start())
        #expect(manager.lastError == nil)
        try #require(opened.count == 2 && configured.count == 2)
        try #require(detached.count == 1 && closed.count == 1)
        #expect(detached[0] === opened[0])
        #expect(closed[0] === opened[0])
        #expect(opened[0] !== opened[1])

        #expect(manager.start()) // Already running; no new system calls.
        #expect(opened.count == 2)

        manager.stop()
        try #require(detached.count == 2 && closed.count == 2)
        #expect(detached[1] === opened[1])
        #expect(closed[1] === opened[1])
        manager.stop()
        #expect(detached.count == 2 && closed.count == 2)
    }

    @Test("A failed manager can be stopped without opening another one")
    @MainActor
    func stopAfterDeniedOpen() {
        var detached = 0
        var closed = 0
        let manager = RazerHIDManager(operations: HIDManagerOperations(
            create: { IOHIDManagerCreate(kCFAllocatorDefault, 0) },
            configure: { _, _ in },
            open: { _ in kIOReturnNotPermitted },
            detach: { _ in detached += 1 },
            close: { _ in closed += 1 }
        ))
        #expect(!manager.start())
        manager.stop()
        #expect(detached == 1 && closed == 1)
        manager.stop()
        #expect(detached == 1 && closed == 1)
    }

    @Test("Other devices retain existing Generic Desktop policy")
    func existingInterfacePolicy() {
        #expect(RazerHIDManager.acceptsInterface(pid: 0x028D, usagePage: 0x0001, usage: 0x0000))
        #expect(RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x0001, usage: 0x0006))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x028D, usagePage: 0x000C, usage: 0x0001))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x0059, usage: 0x0000))
    }
}
