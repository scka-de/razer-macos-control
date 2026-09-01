import Foundation
import CoreGraphics
import AppKit
import os

/// Queryable from the terminal: log show --predicate 'subsystem == "com.razercontrol.app"'
let mouseLog = Logger(subsystem: "com.razercontrol.app", category: "mouse")

// MARK: - Mouse Button Mapper
//
// Intercepts mouse button events (specifically side buttons 4 and 5)
// and remaps them to custom actions. Uses CGEventTap like KeyMapper.
// Side buttons on Pro Click V2 Vertical send standard HID button 4/5
// without needing any initialization.

@MainActor
final class MouseMapper: ObservableObject {
    @Published var isActive = false
    @Published var error: String?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    // Button number (CGMouseButton raw value) → action
    private var mappings: [Int64: KeyAction] = [:]

    private static var sharedInstance: MouseMapper?

    // MARK: - Device Chords
    //
    // A mouse whose side buttons are programmed as keyboard shortcuts sends those
    // chords on its own HID keyboard interface. Binding a button slot to the chord
    // that device emits identifies the physical button without touching what it is
    // programmed to send — and a chord typed on the real keyboard never matches,
    // because it never arrives through the mouse.

    private static let chordBindingsKey = "RazerChordBindings"

    /// chord (modifier << 8 | HID keycode) → CGEvent button number
    @Published private(set) var chordBindings: [UInt16: Int] = [:]

    /// Button slot waiting to learn the next chord coming from the device
    @Published var learnTarget: Int?

    private var lastChord: (value: UInt16, time: CFAbsoluteTime)?

    /// How long a keystroke may follow its HID report and still be suppressed
    private static let suppressWindow: CFTimeInterval = 0.3

    static func deviceChord(_ chord: UInt16) {
        MainActor.assumeIsolated { sharedInstance?.handleDeviceChord(chord) }
    }

    private func handleDeviceChord(_ chord: UInt16) {
        lastChord = (chord, CFAbsoluteTimeGetCurrent())

        if let slot = learnTarget {
            chordBindings[chord] = slot
            learnTarget = nil
            saveChordBindings()
            mouseLog.notice("learned chord 0x\(String(chord, radix: 16), privacy: .public) for button \(slot, privacy: .public)")
            return
        }

        guard let slot = chordBindings[chord], let action = mappings[Int64(slot)] else { return }
        MouseMapper.perform(action, isDown: true, mapper: self)
    }

    /// True when this keystroke is the one the mouse just sent, so the tap drops it
    private func isDeviceEcho(_ event: CGEvent) -> Bool {
        guard let last = lastChord, chordBindings[last.value] != nil,
              CFAbsoluteTimeGetCurrent() - last.time < Self.suppressWindow else { return false }

        let cgKey = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        guard let hidKey = KeyCodeMap.hidToCG.first(where: { $0.value == cgKey })?.key else { return false }
        return UInt8(last.value & 0xFF) == hidKey
    }

    func replaceChordBindings(_ bindings: [UInt16: Int]) {
        chordBindings = bindings
        saveChordBindings()
    }

    func loadChordBindings() {
        guard let raw = UserDefaults.standard.dictionary(forKey: Self.chordBindingsKey) as? [String: Int] else { return }
        chordBindings = Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UInt16(k).map { ($0, v) } })
    }

    private func saveChordBindings() {
        let raw = Dictionary(uniqueKeysWithValues: chordBindings.map { (String($0.key), $0.value) })
        UserDefaults.standard.set(raw, forKey: Self.chordBindingsKey)
    }

    // MARK: - Start / Stop

    func start(with mappings: [Int: KeyAction]) {
        guard !isActive else { return }

        self.mappings = [:]
        for (button, action) in mappings {
            self.mappings[Int64(button)] = action
        }

        MouseMapper.sharedInstance = self

        // Listen for other mouse button events (side buttons are "otherMouse")
        let eventMask: CGEventMask =
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: MouseMapper.eventTapCallback,
            userInfo: nil
        ) else {
            error = "Failed to create mouse event tap. Grant Accessibility permission."
            mouseLog.error("tapCreate failed — Accessibility missing?")
            return
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)

        if let source = runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }

        CGEvent.tapEnable(tap: tap, enable: true)
        isActive = true
        error = nil
        mouseLog.notice("tap active, \(self.mappings.count) mappings: \(self.mappings.keys.map(String.init).joined(separator: ","))")
    }

    func stop() {
        guard isActive else { return }

        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }

        eventTap = nil
        runLoopSource = nil
        isActive = false
        MouseMapper.sharedInstance = nil
        print("[MouseMapper] Stopped")
    }

    func updateMappings(_ mappings: [Int: KeyAction]) {
        self.mappings = [:]
        for (button, action) in mappings {
            self.mappings[Int64(button)] = action
        }
    }

    // MARK: - Event Tap Callback

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, _ in
        guard let mapper = MouseMapper.sharedInstance else {
            return Unmanaged.passRetained(event)
        }

        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = mapper.eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passRetained(event)
        }

        // Keystrokes are tapped only to swallow the chord the mouse itself sent;
        // the same chord typed on a keyboard passes through untouched.
        if type == .keyDown || type == .keyUp {
            return mapper.isDeviceEcho(event) ? nil : Unmanaged.passRetained(event)
        }

        // Button number: 0=left, 1=right, 2=middle, 3=button4(back), 4=button5(forward)
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        let isDown = (type == .otherMouseDown)

        mouseLog.notice("button=\(buttonNumber, privacy: .public) down=\(isDown, privacy: .public) mapped=\(mapper.mappings[buttonNumber] != nil, privacy: .public)")

        guard let action = mapper.mappings[buttonNumber] else {
            return Unmanaged.passRetained(event) // no mapping, pass through
        }

        MouseMapper.perform(action, isDown: isDown, mapper: mapper)
        return nil
    }

    // MARK: - Action Execution

    static func perform(_ action: KeyAction, isDown: Bool, mapper: MouseMapper) {
        switch action {
        case .keystroke(let key):
            if let cgKey = KeyCodeMap.hidToCG[key] {
                NSLog("[MouseMapper] Injecting keystroke: cgKey=%d isDown=%d", cgKey, isDown ? 1 : 0)
                if let keyEvent = CGEvent(keyboardEventSource: nil, virtualKey: cgKey, keyDown: isDown) {
                    keyEvent.post(tap: .cgSessionEventTap)
                }
            }
            break

        case .shortcut(let modifiers, let key):
            if isDown, let cgKey = KeyCodeMap.hidToCG[key] {
                var flags = CGEventFlags()
                if modifiers & 0x01 != 0 { flags.insert(.maskCommand) }
                if modifiers & 0x02 != 0 { flags.insert(.maskShift) }
                if modifiers & 0x04 != 0 { flags.insert(.maskAlternate) }
                if modifiers & 0x08 != 0 { flags.insert(.maskControl) }

                NSLog("[MouseMapper] Injecting shortcut: cgKey=%d flags=%d", cgKey, flags.rawValue)

                // Post to cgSessionEventTap (not cghidEventTap) to avoid
                // re-entering our own event tap
                if let down = CGEvent(keyboardEventSource: nil, virtualKey: cgKey, keyDown: true) {
                    down.flags = flags
                    down.post(tap: .cgSessionEventTap)
                }
                // Small delay between down and up
                usleep(10_000)
                if let up = CGEvent(keyboardEventSource: nil, virtualKey: cgKey, keyDown: false) {
                    up.flags = flags
                    up.post(tap: .cgSessionEventTap)
                }
            }
            break

        case .launchApp(let bundleId):
            if isDown {
                Task { @MainActor in
                    NSWorkspace.shared.launchApplication(withBundleIdentifier: bundleId,
                                                        options: [], additionalEventParamDescriptor: nil,
                                                        launchIdentifier: nil)
                }
            }
            break

        case .mediaControl(let control):
            if isDown {
                mapper.sendMediaKey(control)
            }
            break

        case .macroSequence(let steps):
            if isDown {
                DispatchQueue.global(qos: .userInteractive).async {
                    for step in steps {
                        guard let cgKey = KeyCodeMap.hidToCG[step.keyCode] else { continue }
                        if let event = CGEvent(keyboardEventSource: nil, virtualKey: cgKey, keyDown: step.isPress) {
                            event.post(tap: .cghidEventTap)
                        }
                        if step.delayMs > 0 { usleep(UInt32(step.delayMs) * 1000) }
                    }
                }
            }
            break

        case .spaceSwitch(let direction):
            if isDown {
                NSLog("[MouseMapper] Space switch: %@", direction)
                switch direction {
                case "next": SpaceSwitcher.shared.switchToNextSpace()
                case "previous": SpaceSwitcher.shared.switchToPreviousSpace()
                default:
                    if let idx = Int(direction) {
                        SpaceSwitcher.shared.switchToSpace(index: idx - 1)
                    }
                }
            }
            break

        case .disabled:
            break
        }
    }

    private func sendMediaKey(_ control: String) {
        let keyCode: Int32
        switch control {
        case "play", "pause": keyCode = 16
        case "next":          keyCode = 17
        case "prev":          keyCode = 18
        case "mute":          keyCode = 7
        default: return
        }

        let down = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                       modifierFlags: NSEvent.ModifierFlags(rawValue: 0xa00),
                                       timestamp: 0, windowNumber: 0, context: nil,
                                       subtype: 8, data1: Int((keyCode << 16) | (0xa << 8)), data2: -1)
        let up = NSEvent.otherEvent(with: .systemDefined, location: .zero,
                                     modifierFlags: NSEvent.ModifierFlags(rawValue: 0xb00),
                                     timestamp: 0, windowNumber: 0, context: nil,
                                     subtype: 8, data1: Int((keyCode << 16) | (0xb << 8)), data2: -1)
        down?.cgEvent?.post(tap: .cghidEventTap)
        up?.cgEvent?.post(tap: .cghidEventTap)
    }
}
