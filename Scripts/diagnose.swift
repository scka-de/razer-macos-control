#!/usr/bin/env swift

// RazerControl hardware diagnostic. Inventory mode does not open HID devices
// or send feature reports. Firmware probing is explicit and PID/transaction
// scoped; this script never sends commands to change lighting or settings.

import Foundation
import IOKit
import IOKit.hid
import CoreGraphics
import ApplicationServices

let razerVendorID = 0x1532
let reportSize = 90

enum Mode: Equatable {
    case inventory
    case firmware(pid: Int, transactionID: UInt8)
    case help
    case selfTest
}

func parseHex(_ value: String, maximum: Int) -> Int? {
    guard value.lowercased().hasPrefix("0x"),
          let number = Int(value.dropFirst(2), radix: 16),
          number > 0, number <= maximum else { return nil }
    return number
}

func parseArguments(_ arguments: [String]) -> Mode? {
    if arguments.isEmpty { return .inventory }
    if arguments == ["--help"] || arguments == ["-h"] { return .help }
    if arguments == ["--self-test"] { return .selfTest }

    guard arguments.count == 3, arguments[0] == "--firmware",
          let pid = parseHex(arguments[1], maximum: 0xFFFF),
          let tx = parseHex(arguments[2], maximum: 0xFF) else { return nil }
    return .firmware(pid: pid, transactionID: UInt8(tx))
}

func printHelp() {
    print("""
    Usage:
      swift Scripts/diagnose.swift
          Inventory only: model, VID/PID, transport, HID usage and report sizes,
          and permission preflight. Does not open devices or send reports.
      swift Scripts/diagnose.swift --firmware 0xPID 0xTX
          Explicitly query firmware on the selected USB PID's interfaces that
          advertise a 90-byte or larger feature report. Use the transaction ID
          for that model's firmware command, not the ID for lighting. Disconnect
          other devices with the same PID and quit the app before probing.
      swift Scripts/diagnose.swift --self-test
          Run hardware-free parser and firmware packet tests.
      swift Scripts/diagnose.swift --help

    No serial numbers or raw input reports are collected. RGB is never changed.
    """)
}

func hex(_ number: Int?) -> String {
    guard let number else { return "unknown" }
    return String(format: "0x%04X", number)
}

func statusHex(_ result: IOReturn) -> String {
    String(format: "0x%08X", UInt32(bitPattern: result))
}

func crc(_ report: [UInt8]) -> UInt8 {
    report[2...87].reduce(0, ^)
}

// The standard firmware query is class 0x00, command 0x81, two argument
// bytes. See OpenRazer driver/razerchromacommon.c and the device drivers.
func firmwareRequest(transactionID: UInt8) -> [UInt8] {
    var report = [UInt8](repeating: 0, count: reportSize)
    report[1] = transactionID
    report[5] = 2
    report[7] = 0x81
    report[88] = crc(report)
    return report
}

enum FirmwareReply: Equatable, CustomStringConvertible {
    case version(UInt8, UInt8)
    case invalidLength(Int)
    case mismatchedHeader
    case invalidCRC
    case status(UInt8)
    case invalidPayloadSize(UInt8)

    var description: String {
        switch self {
        case let .version(major, minor):
            return "Firmware: v\(major).\(minor)"
        case let .invalidLength(length):
            return "Rejected response: expected 90 bytes, received \(length)"
        case .mismatchedHeader:
            return "Rejected response: transaction or command does not match request"
        case .invalidCRC:
            return "Rejected response: invalid CRC"
        case let .status(status):
            return "Firmware unavailable: device status \(String(format: "0x%02X", status))"
        case let .invalidPayloadSize(size):
            return "Rejected response: unexpected firmware payload size \(size)"
        }
    }
}

func decodeFirmwareReply(_ response: [UInt8], length: Int, transactionID: UInt8) -> FirmwareReply {
    guard length == reportSize, response.count >= reportSize else {
        return .invalidLength(length)
    }
    guard response[1] == transactionID, response[6] == 0x00, response[7] == 0x81 else {
        return .mismatchedHeader
    }
    guard response[88] == crc(response) else { return .invalidCRC }
    guard response[0] == 0x02 else { return .status(response[0]) }
    guard response[5] == 2 else { return .invalidPayloadSize(response[5]) }
    return .version(response[8], response[9])
}

func selfTest() -> Int32 {
    var failures = 0
    func expect(_ condition: Bool, _ label: String) {
        if !condition {
            print("FAIL: \(label)")
            failures += 1
        }
    }

    expect(parseArguments([]) == .inventory, "default inventory")
    expect(parseArguments(["--help"]) == .help, "help")
    expect(parseArguments(["--self-test"]) == .selfTest, "self-test")
    expect(parseArguments(["--firmware", "0x024E", "0xFF"]) == .firmware(pid: 0x024E, transactionID: 0xFF), "explicit firmware target")
    expect(parseArguments(["--firmware"]) == nil, "missing target")
    expect(parseArguments(["--firmware", "0x10000", "0xFF"]) == nil, "PID overflow")
    expect(parseArguments(["--firmware", "0x024E", "0x100"]) == nil, "transaction overflow")
    expect(parseArguments(["--firmware", "024E", "FF"]) == nil, "reject ambiguous number")
    expect(parseArguments(["--rgb"]) == nil, "no RGB mode")
    expect(parseArguments(["--firmware", "0x024E", "0xFF", "extra"]) == nil, "extra flag")

    let request = firmwareRequest(transactionID: 0xFF)
    expect(request.count == 90 && request[1] == 0xFF && request[5] == 2 &&
           request[6] == 0 && request[7] == 0x81 && request[88] == 0x83, "firmware packet")
    var reply = request
    reply[0] = 2
    reply[8] = 3
    reply[9] = 17
    reply[88] = crc(reply)
    expect(decodeFirmwareReply(reply, length: 90, transactionID: 0xFF) == .version(3, 17), "decode major/minor")
    expect(decodeFirmwareReply(reply, length: 9, transactionID: 0xFF) == .invalidLength(9), "reject short read")
    expect(decodeFirmwareReply(Array(reply.prefix(9)), length: 90, transactionID: 0xFF) == .invalidLength(90), "reject truncated buffer")
    expect(decodeFirmwareReply(reply, length: 90, transactionID: 0x1F) == .mismatchedHeader, "reject wrong transaction")
    var invalid = reply
    invalid[7] = 0x82
    invalid[88] = crc(invalid)
    expect(decodeFirmwareReply(invalid, length: 90, transactionID: 0xFF) == .mismatchedHeader, "reject unrelated command")
    invalid = reply
    invalid[88] ^= 0x01
    expect(decodeFirmwareReply(invalid, length: 90, transactionID: 0xFF) == .invalidCRC, "reject corrupt CRC")
    invalid = reply
    invalid[0] = 0x05
    expect(decodeFirmwareReply(invalid, length: 90, transactionID: 0xFF) == .status(0x05), "reject unsupported device status")
    invalid = reply
    invalid[5] = 1
    invalid[88] = crc(invalid)
    expect(decodeFirmwareReply(invalid, length: 90, transactionID: 0xFF) == .invalidPayloadSize(1), "reject incomplete firmware payload")

    if failures == 0 { print("Diagnostic self-test: PASS (19 checks, no hardware access)") }
    return failures == 0 ? 0 : 1
}

func intProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
    IOHIDDeviceGetProperty(device, key as CFString) as? Int
}

func textProperty(_ device: IOHIDDevice, _ key: String) -> String {
    guard let value = IOHIDDeviceGetProperty(device, key as CFString) as? String,
          !value.isEmpty else { return "unknown" }
    // Prevent device-supplied control characters from altering the report.
    return value.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
}

struct Interface {
    let device: IOHIDDevice
    let name: String
    let vendorID: Int?
    let productID: Int?
    let transport: String
    let usagePage: Int?
    let usage: Int?
    let maxInput: Int?
    let maxOutput: Int?
    let maxFeature: Int?

    init(device: IOHIDDevice) {
        self.device = device
        name = textProperty(device, kIOHIDProductKey)
        vendorID = intProperty(device, kIOHIDVendorIDKey)
        productID = intProperty(device, kIOHIDProductIDKey)
        transport = textProperty(device, kIOHIDTransportKey)
        usagePage = intProperty(device, kIOHIDPrimaryUsagePageKey)
        usage = intProperty(device, kIOHIDPrimaryUsageKey)
        maxInput = intProperty(device, kIOHIDMaxInputReportSizeKey)
        maxOutput = intProperty(device, kIOHIDMaxOutputReportSizeKey)
        maxFeature = intProperty(device, kIOHIDMaxFeatureReportSizeKey)
    }

    func reportSizeText(_ value: Int?) -> String {
        value.map(String.init) ?? "unknown"
    }

    func printDetails(index: Int) {
        print("Interface \(index): \(name)")
        print("  VID: \(hex(vendorID))  PID: \(hex(productID))  Transport: \(transport)")
        print("  Usage page: \(hex(usagePage))  Usage: \(hex(usage))")
        print("  Max report bytes: input=\(reportSizeText(maxInput)) output=\(reportSizeText(maxOutput)) feature=\(reportSizeText(maxFeature))")
    }

    var sortKey: (Int, String, Int, Int) {
        (productID ?? Int.max, name, usagePage ?? Int.max, usage ?? Int.max)
    }

    func canProbe(pid: Int) -> Bool {
        vendorID == razerVendorID && productID == pid &&
            transport.caseInsensitiveCompare("USB") == .orderedSame && (maxFeature ?? 0) >= reportSize
    }
}

func probeFirmware(_ interface: Interface, transactionID: UInt8) -> Bool {
    let options = IOOptionBits(kIOHIDOptionsTypeNone) // Never seize the device.
    let openResult = IOHIDDeviceOpen(interface.device, options)
    guard openResult == kIOReturnSuccess else {
        print("  Open failed: \(statusHex(openResult)); no request sent.")
        return false
    }
    defer {
        let closeResult = IOHIDDeviceClose(interface.device, options)
        if closeResult != kIOReturnSuccess {
            print("  Close failed: \(statusHex(closeResult))")
        }
    }

    let packet = firmwareRequest(transactionID: transactionID)
    let sendResult = IOHIDDeviceSetReport(interface.device, kIOHIDReportTypeFeature, 0, packet, packet.count)
    guard sendResult == kIOReturnSuccess else {
        print("  SetReport (firmware query) failed: \(statusHex(sendResult))")
        return false
    }
    print("  SetReport (firmware query): OK")
    usleep(100_000)

    var response = [UInt8](repeating: 0, count: reportSize)
    var length = reportSize
    let readResult = IOHIDDeviceGetReport(interface.device, kIOHIDReportTypeFeature, 0, &response, &length)
    guard readResult == kIOReturnSuccess else {
        print("  GetReport failed: \(statusHex(readResult))")
        return false
    }
    print("  GetReport: OK (\(length) bytes)")
    let reply = decodeFirmwareReply(response, length: length, transactionID: transactionID)
    print("  \(reply)")
    if case .version = reply { return true }
    return false
}

func runDiagnostic(mode: Mode) -> Int32 {
    print("RazerControl hardware diagnostic")
    print("macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)")
    print("Serial numbers omitted. No keyboard input or raw reports recorded.")

    // Check permissions without requesting them or conflating them.
    print("Accessibility for this process: \(AXIsProcessTrusted() ? "granted" : "not granted")")
    if #available(macOS 10.15, *) {
        print("Input Monitoring for this process: \(CGPreflightListenEventAccess() ? "granted" : "not granted")")
    }
    print("The .app and Terminal may have different permissions.")

    // Enumerate matched HID interfaces without opening the manager or devices.
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
    let matching: [String: Any] = [kIOHIDVendorIDKey: razerVendorID]
    IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
    let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
    let interfaces = devices.map(Interface.init).sorted { $0.sortKey < $1.sortKey }
    print("\nFound \(interfaces.count) Razer HID interface(s) (not a physical-device count).")
    for (index, interface) in interfaces.enumerated() {
        interface.printDetails(index: index + 1)
    }
    if interfaces.isEmpty {
        print("No matching interfaces enumerated. Connect via USB or USB dongle and retry; Bluetooth support is not established by this script.")
    }

    guard case let .firmware(pid, transactionID) = mode else {
        print("\nInventory only: no HID devices opened, no feature reports sent.")
        print("Enumeration alone does not establish app/protocol support.")
        print("Use --help for an explicit firmware query; test RGB manually in the app if desired.")
        return 0
    }

    print("\nFirmware query for PID \(hex(pid)), transaction \(String(format: "0x%02X", transactionID)) (no lighting/settings changes).")
    let candidates = interfaces.enumerated().filter { $0.element.canProbe(pid: pid) }
    guard !candidates.isEmpty else {
        print("No matching USB interface with an advertised feature report of at least 90 bytes; no request sent.")
        return 1
    }

    var successes = 0
    for (index, interface) in candidates {
        print("Interface \(index + 1): \(interface.name)")
        if probeFirmware(interface, transactionID: transactionID) {
            successes += 1
        }
    }
    print("Valid firmware responses: \(successes)/\(candidates.count) eligible interfaces.")
    print("A failed response does not prove a device is unsupported. No RGB test was performed.")
    return successes > 0 ? 0 : 1
}

guard let mode = parseArguments(Array(CommandLine.arguments.dropFirst())) else {
    print("Invalid arguments. No HID operations performed.")
    printHelp()
    exit(2)
}
switch mode {
case .help:
    printHelp()
case .selfTest:
    exit(selfTest())
case .inventory, .firmware:
    exit(runDiagnostic(mode: mode))
}
