#!/usr/bin/env swift

// Hardware check for the DPI command (class 0x04, cmd 0x05 set / 0x85 get).
// Sets 800 DPI, reads it back, restores the original value.
// Usage: swift Scripts/test-dpi.swift [pid-hex]   (default 0084 = DeathAdder V2)
import Foundation
import IOKit
import IOKit.hid

let RAZER_VID: Int = 0x1532
let PID: Int = CommandLine.arguments.count > 1
    ? Int(CommandLine.arguments[1], radix: 16) ?? 0x0084 : 0x0084

func makePacket(txId: UInt8, cmdClass: UInt8, cmdId: UInt8, args: [UInt8]) -> [UInt8] {
    var pkt = [UInt8](repeating: 0, count: 90)
    pkt[1] = txId; pkt[5] = UInt8(args.count); pkt[6] = cmdClass; pkt[7] = cmdId
    for (i, a) in args.enumerated() where i < 80 { pkt[8 + i] = a }
    var crc: UInt8 = 0; for i in 2...87 { crc ^= pkt[i] }; pkt[88] = crc
    return pkt
}

func send(_ iface: IOHIDDevice, _ pkt: [UInt8]) -> [UInt8]? {
    guard IOHIDDeviceSetReport(iface, kIOHIDReportTypeFeature, 0, pkt, 90) == kIOReturnSuccess else { return nil }
    usleep(100_000)
    var resp = [UInt8](repeating: 0, count: 90); var len = 90
    guard IOHIDDeviceGetReport(iface, kIOHIDReportTypeFeature, 0, &resp, &len) == kIOReturnSuccess else { return nil }
    return resp
}

let mgr = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(mgr, [kIOHIDVendorIDKey: RAZER_VID, kIOHIDProductIDKey: PID] as CFDictionary)
IOHIDManagerScheduleWithRunLoop(mgr, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
IOHIDManagerOpen(mgr, 0)

guard let devices = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice>, !devices.isEmpty else {
    print("FAIL: no device with PID \(String(format: "0x%04X", PID))"); exit(1)
}

// Transaction IDs vary per device — probe with a firmware query until one answers.
var iface: IOHIDDevice?
var txId: UInt8 = 0x1F
outer: for tx: UInt8 in [0x1F, 0x3F, 0xFF, 0x00] {
    for d in devices {
        IOHIDDeviceOpen(d, 0)
        if let r = send(d, makePacket(txId: tx, cmdClass: 0x00, cmdId: 0x81, args: [0x00, 0x00])), r[0] == 0x02 {
            iface = d; txId = tx; break outer
        }
    }
}
guard let dev = iface else {
    print("FAIL: no interface answered. The responsive interfaces are TCC-gated —")
    print("grant Input Monitoring to the terminal running this script (or to RazerControl.app).")
    exit(1)
}
print("interface OK, txId=\(String(format: "0x%02X", txId))")

func readDPI() -> Int? {
    guard let r = send(dev, makePacket(txId: txId, cmdClass: 0x04, cmdId: 0x85,
                                       args: [UInt8](repeating: 0, count: 7))), r[0] == 0x02 else { return nil }
    return Int(r[9]) << 8 | Int(r[10])
}

func writeDPI(_ dpi: Int) -> Bool {
    let args: [UInt8] = [0x01, UInt8(dpi >> 8), UInt8(dpi & 0xFF), UInt8(dpi >> 8), UInt8(dpi & 0xFF), 0, 0]
    guard let r = send(dev, makePacket(txId: txId, cmdClass: 0x04, cmdId: 0x05, args: args)) else { return false }
    return r[0] == 0x02
}

guard let original = readDPI() else { print("FAIL: cannot read DPI"); exit(1) }
print("current DPI: \(original)")

assert(writeDPI(800), "set DPI 800 rejected")
usleep(200_000)
let readBack = readDPI()
print("after set: \(readBack.map(String.init) ?? "nil")")
assert(readBack == 800, "readback \(readBack.map(String.init) ?? "nil") != 800")

assert(writeDPI(original), "restore rejected")
print("PASS — DPI set/get works, restored to \(original)")
