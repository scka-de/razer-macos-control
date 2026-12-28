import Testing
@testable import RazerControl

@Suite("HID Interface Selection")
struct HIDManagerTests {
    @Test("BlackWidow V3 Consumer Control interface is admitted")
    func blackwidowV3ConsumerControl() {
        #expect(RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x000C, usage: 0x0001))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x000C, usage: 0x0002))
    }

    @Test("Other devices retain existing Generic Desktop policy")
    func existingInterfacePolicy() {
        #expect(RazerHIDManager.acceptsInterface(pid: 0x028D, usagePage: 0x0001, usage: 0x0000))
        #expect(RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x0001, usage: 0x0006))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x028D, usagePage: 0x000C, usage: 0x0001))
        #expect(!RazerHIDManager.acceptsInterface(pid: 0x024E, usagePage: 0x0059, usage: 0x0000))
    }
}
