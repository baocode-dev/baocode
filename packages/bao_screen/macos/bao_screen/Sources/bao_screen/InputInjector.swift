import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Injects binary `InputEvent` payloads into macOS via Quartz `CGEvent`.
///
/// Binary layout (little-endian `[kind:u8][...]`):
/// - `1 PointerMoveAbs`: `[displayId:u16][x:f32][y:f32]`
/// - `2 PointerMoveRel`: `[displayId:u16][dx:f32][dy:f32]`
/// - `3 PointerButton`:  `[displayId:u16][button:u8 (0=L,1=R,2=M)][down:u8][x:f32][y:f32]`
/// - `4 PointerScroll`:  `[displayId:u16][dx:f32][dy:f32]`
/// - `5 KeyCode`:        `[hidUsage:u32][down:u8][modifiers:u8 (bit0=Ctrl,1=Shift,2=Alt,3=Meta)]`
/// - `6 UnicodeText`:    `[utf8Len:u16][utf8Bytes...]`
/// - `7 Shortcut`:       `[shortcutId:u8]` (1..15)
final class InputInjector {
    /// Custom user-data marker stamped on all remotely injected `CGEvent`s so
    /// local escape monitors (e.g. Privacy Screen `Esc × 3`) ignore remote keys.
    static let injectedEventUserData: Int64 = 0x4241_4F53 // 'BAOS'

    private let lock = NSLock()
    private let eventSource: CGEventSource?
    private var heldButtons: UInt8 = 0
    private var activeModifierFlags: CGEventFlags = []
    private var lastPoint: CGPoint = .zero
    private var lastDownTime: TimeInterval = 0
    private var lastDownPoint: CGPoint = .zero
    private var lastDownButton: UInt8 = 255
    private var clickCount: Int64 = 1

    init() {
        self.eventSource = CGEventSource(stateID: .hidSystemState)
    }

    func inject(_ data: Data) -> Bool {
        guard AXIsProcessTrusted(), !data.isEmpty else {
            return false
        }

        lock.lock()
        defer { lock.unlock() }

        let kind = data[data.startIndex]
        switch kind {
        case 1:
            return handlePointerMoveAbs(data)
        case 2:
            return handlePointerMoveRel(data)
        case 3:
            return handlePointerButton(data)
        case 4:
            return handlePointerScroll(data)
        case 5:
            return handleKeyCode(data)
        case 6:
            return handleUnicodeText(data)
        case 7:
            return handleShortcut(data)
        default:
            return false
        }
    }

    // MARK: - Pointer Events

    private func handlePointerMoveAbs(_ data: Data) -> Bool {
        guard data.count >= 11 else { return false }
        let displayId = Int(readUInt16LE(data, offset: 1))
        let nx = readFloat32LE(data, offset: 3)
        let ny = readFloat32LE(data, offset: 7)
        guard nx.isFinite, ny.isFinite else { return false }

        let pt = normalizedToDisplayPoint(displayId: displayId, nx: nx, ny: ny)
        lastPoint = pt
        return postPointerMove(to: pt)
    }

    private func handlePointerMoveRel(_ data: Data) -> Bool {
        guard data.count >= 11 else { return false }
        let displayId = Int(readUInt16LE(data, offset: 1))
        let dx = readFloat32LE(data, offset: 3)
        let dy = readFloat32LE(data, offset: 7)
        guard dx.isFinite, dy.isFinite else { return false }

        let cgDisplayID = DisplayCatalog.resolveCGDisplayID(displayId)
        let bounds = CGDisplayBounds(cgDisplayID)
        let current = currentCursorLocation(fallbackBounds: bounds)

        let rawX = current.x + CGFloat(dx) * bounds.size.width
        let rawY = current.y + CGFloat(dy) * bounds.size.height
        let maxX = max(bounds.minX, bounds.maxX - 1.0)
        let maxY = max(bounds.minY, bounds.maxY - 1.0)
        let clamped = CGPoint(
            x: min(max(rawX, bounds.minX), maxX),
            y: min(max(rawY, bounds.minY), maxY)
        )

        lastPoint = clamped
        return postPointerMove(to: clamped)
    }

    private func handlePointerButton(_ data: Data) -> Bool {
        guard data.count >= 13 else { return false }
        let displayId = Int(readUInt16LE(data, offset: 1))
        let button = data[data.startIndex + 3]
        let isDown = data[data.startIndex + 4] != 0
        let nx = readFloat32LE(data, offset: 5)
        let ny = readFloat32LE(data, offset: 9)

        let cgDisplayID = DisplayCatalog.resolveCGDisplayID(displayId)
        let bounds = CGDisplayBounds(cgDisplayID)
        let pt: CGPoint
        if nx < 0 || ny < 0 || !nx.isFinite || !ny.isFinite {
            pt = currentCursorLocation(fallbackBounds: bounds)
        } else {
            pt = normalizedToDisplayPoint(displayId: displayId, nx: nx, ny: ny)
        }
        lastPoint = pt

        let buttonBit: UInt8
        let cgButton: CGMouseButton
        let eventType: CGEventType
        switch button {
        case 0:
            buttonBit = 1 << 0
            cgButton = .left
            eventType = isDown ? .leftMouseDown : .leftMouseUp
        case 1:
            buttonBit = 1 << 1
            cgButton = .right
            eventType = isDown ? .rightMouseDown : .rightMouseUp
        case 2:
            buttonBit = 1 << 2
            cgButton = .center
            eventType = isDown ? .otherMouseDown : .otherMouseUp
        default:
            return false
        }

        if isDown {
            heldButtons |= buttonBit
            let now = ProcessInfo.processInfo.systemUptime
            let doubleClickInterval = max(0.25, NSEvent.doubleClickInterval)
            let dist = hypot(pt.x - lastDownPoint.x, pt.y - lastDownPoint.y)
            if button == lastDownButton && (now - lastDownTime) <= doubleClickInterval && dist <= 8.0 {
                clickCount = min(3, clickCount + 1)
            } else {
                clickCount = 1
            }
            lastDownTime = now
            lastDownPoint = pt
            lastDownButton = button
        } else {
            heldButtons &= ~buttonBit
        }

        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: eventType,
            mouseCursorPosition: pt,
            mouseButton: cgButton
        ) else {
            return false
        }
        event.setIntegerValueField(.mouseEventClickState, value: clickCount)
        if !activeModifierFlags.isEmpty {
            event.flags = activeModifierFlags
        }
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        event.post(tap: .cghidEventTap)
        return true
    }

    private func handlePointerScroll(_ data: Data) -> Bool {
        guard data.count >= 11 else { return false }
        _ = readUInt16LE(data, offset: 1)
        let dx = readFloat32LE(data, offset: 3)
        let dy = readFloat32LE(data, offset: 7)
        guard dx.isFinite, dy.isFinite else { return false }

        var wheelY = Int32(dy.rounded())
        if wheelY == 0 && abs(dy) > 0.01 {
            wheelY = dy > 0 ? 1 : -1
        }
        var wheelX = Int32(dx.rounded())
        if wheelX == 0 && abs(dx) > 0.01 {
            wheelX = dx > 0 ? 1 : -1
        }

        guard let event = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: wheelY,
            wheel2: wheelX,
            wheel3: 0
        ) else {
            return false
        }
        if !activeModifierFlags.isEmpty {
            event.flags = activeModifierFlags
        }
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        event.post(tap: .cghidEventTap)
        return true
    }

    private func postPointerMove(to point: CGPoint) -> Bool {
        let eventType: CGEventType
        let cgButton: CGMouseButton
        if (heldButtons & (1 << 0)) != 0 {
            eventType = .leftMouseDragged
            cgButton = .left
        } else if (heldButtons & (1 << 1)) != 0 {
            eventType = .rightMouseDragged
            cgButton = .right
        } else if (heldButtons & (1 << 2)) != 0 {
            eventType = .otherMouseDragged
            cgButton = .center
        } else {
            eventType = .mouseMoved
            cgButton = .left
        }

        guard let event = CGEvent(
            mouseEventSource: eventSource,
            mouseType: eventType,
            mouseCursorPosition: point,
            mouseButton: cgButton
        ) else {
            return false
        }
        if !activeModifierFlags.isEmpty {
            event.flags = activeModifierFlags
        }
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        event.post(tap: .cghidEventTap)
        return true
    }

    private func normalizedToDisplayPoint(displayId: Int, nx: Float, ny: Float) -> CGPoint {
        let cgDisplayID = DisplayCatalog.resolveCGDisplayID(displayId)
        let bounds = CGDisplayBounds(cgDisplayID)
        let cx = CGFloat(min(max(nx, 0.0), 1.0))
        let cy = CGFloat(min(max(ny, 0.0), 1.0))
        let maxX = max(bounds.minX, bounds.maxX - 1.0)
        let maxY = max(bounds.minY, bounds.maxY - 1.0)
        return CGPoint(
            x: min(bounds.origin.x + cx * bounds.size.width, maxX),
            y: min(bounds.origin.y + cy * bounds.size.height, maxY)
        )
    }

    private func currentCursorLocation(fallbackBounds: CGRect) -> CGPoint {
        if let loc = CGEvent(source: nil)?.location {
            return loc
        }
        if lastPoint != .zero {
            return lastPoint
        }
        return CGPoint(x: fallbackBounds.midX, y: fallbackBounds.midY)
    }

    // MARK: - Keyboard Events

    private func handleKeyCode(_ data: Data) -> Bool {
        guard data.count >= 7 else { return false }
        let hidUsage = readUInt32LE(data, offset: 1)
        let isDown = data[data.startIndex + 5] != 0
        let modMask = data[data.startIndex + 6]

        guard let keyCode = Self.hidUsageToMacKeyCode[hidUsage] else {
            return false
        }

        var flags = modifiersToCGFlags(modMask)

        if let modFlag = Self.modifierFlagForHidUsage(hidUsage) {
            if isDown {
                activeModifierFlags.insert(modFlag)
                flags.insert(modFlag)
            } else {
                activeModifierFlags.remove(modFlag)
                flags.remove(modFlag)
            }
            guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: isDown) else {
                return false
            }
            event.type = .flagsChanged
            event.flags = activeModifierFlags.union(flags)
            event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
            event.post(tap: .cghidEventTap)
            return true
        }

        guard let event = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: isDown) else {
            return false
        }
        event.flags = flags.union(activeModifierFlags)
        event.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        event.post(tap: .cghidEventTap)
        return true
    }

    private func handleUnicodeText(_ data: Data) -> Bool {
        guard data.count >= 3 else { return false }
        let utf8Len = Int(readUInt16LE(data, offset: 1))
        guard utf8Len > 0, data.count >= 3 + utf8Len else { return false }

        let textBytes = data.subdata(in: (data.startIndex + 3)..<(data.startIndex + 3 + utf8Len))
        guard let text = String(data: textBytes, encoding: .utf8), !text.isEmpty else {
            return false
        }

        let utf16Units = Array(text.utf16)
        // macOS CGEvent.keyboardSetUnicodeString truncates above 20 UniChars;
        // chunk at 16 code units without splitting UTF-16 surrogate pairs (emoji).
        let maxChunkSize = 16
        var index = 0
        while index < utf16Units.count {
            var end = min(index + maxChunkSize, utf16Units.count)
            if end < utf16Units.count {
                let lastUnit = utf16Units[end - 1]
                if lastUnit >= 0xD800 && lastUnit <= 0xDBFF && (end - index) > 1 {
                    end -= 1
                }
            }
            let chunk = Array(utf16Units[index..<end])
            index = end

            guard let downEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: true),
                  let upEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: 0, keyDown: false) else {
                return false
            }
            downEvent.flags = []
            upEvent.flags = []
            downEvent.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            upEvent.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            downEvent.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
            upEvent.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
            downEvent.post(tap: .cghidEventTap)
            upEvent.post(tap: .cghidEventTap)
        }
        return true
    }

    private func handleShortcut(_ data: Data) -> Bool {
        guard data.count >= 2 else { return false }
        let shortcutId = data[data.startIndex + 1]

        let keyCode: CGKeyCode
        let flags: CGEventFlags
        switch shortcutId {
        case 1: // Cmd+C
            keyCode = 0x08; flags = .maskCommand
        case 2: // Cmd+V
            keyCode = 0x09; flags = .maskCommand
        case 3: // Cmd+X
            keyCode = 0x07; flags = .maskCommand
        case 4: // Cmd+Z
            keyCode = 0x06; flags = .maskCommand
        case 5: // Cmd+Shift+Z
            keyCode = 0x06; flags = [.maskCommand, .maskShift]
        case 6: // Cmd+A
            keyCode = 0x00; flags = .maskCommand
        case 7: // Esc
            keyCode = 0x35; flags = []
        case 8: // Tab
            keyCode = 0x30; flags = []
        case 9: // Return
            keyCode = 0x24; flags = []
        case 10: // Delete / Backspace
            keyCode = 0x33; flags = []
        case 11: // Forward Delete
            keyCode = 0x75; flags = []
        case 12: // Up
            keyCode = 0x7E; flags = []
        case 13: // Down
            keyCode = 0x7D; flags = []
        case 14: // Left
            keyCode = 0x7B; flags = []
        case 15: // Right
            keyCode = 0x7C; flags = []
        default:
            return false
        }

        guard let downEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: true),
              let upEvent = CGEvent(keyboardEventSource: eventSource, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        downEvent.flags = flags
        upEvent.flags = flags
        downEvent.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        upEvent.setIntegerValueField(.eventSourceUserData, value: Self.injectedEventUserData)
        downEvent.post(tap: .cghidEventTap)
        upEvent.post(tap: .cghidEventTap)
        return true
    }

    private func modifiersToCGFlags(_ mask: UInt8) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (mask & 0x01) != 0 { flags.insert(.maskControl) }
        if (mask & 0x02) != 0 { flags.insert(.maskShift) }
        if (mask & 0x04) != 0 { flags.insert(.maskAlternate) }
        if (mask & 0x08) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private static func modifierFlagForHidUsage(_ hidUsage: UInt32) -> CGEventFlags? {
        switch hidUsage {
        case 0xE0, 0xE4: return .maskControl
        case 0xE1, 0xE5: return .maskShift
        case 0xE2, 0xE6: return .maskAlternate
        case 0xE3, 0xE7: return .maskCommand
        default: return nil
        }
    }

    // MARK: - Little-Endian Readers

    private func readUInt16LE(_ data: Data, offset: Int) -> UInt16 {
        let idx = data.startIndex + offset
        let b0 = UInt16(data[idx])
        let b1 = UInt16(data[idx + 1])
        return b0 | (b1 << 8)
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        let idx = data.startIndex + offset
        let b0 = UInt32(data[idx])
        let b1 = UInt32(data[idx + 1])
        let b2 = UInt32(data[idx + 2])
        let b3 = UInt32(data[idx + 3])
        return b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)
    }

    private func readFloat32LE(_ data: Data, offset: Int) -> Float {
        return Float(bitPattern: readUInt32LE(data, offset: offset))
    }

    // MARK: - USB HID Usage Page 0x07 -> macOS Virtual KeyCode Table

    private static let hidUsageToMacKeyCode: [UInt32: CGKeyCode] = [
        // Letters A-Z
        0x04: 0x00, // A
        0x05: 0x0B, // B
        0x06: 0x08, // C
        0x07: 0x02, // D
        0x08: 0x0E, // E
        0x09: 0x03, // F
        0x0A: 0x05, // G
        0x0B: 0x04, // H
        0x0C: 0x22, // I
        0x0D: 0x26, // J
        0x0E: 0x28, // K
        0x0F: 0x25, // L
        0x10: 0x2E, // M
        0x11: 0x2D, // N
        0x12: 0x1F, // O
        0x13: 0x23, // P
        0x14: 0x0C, // Q
        0x15: 0x0F, // R
        0x16: 0x01, // S
        0x17: 0x11, // T
        0x18: 0x20, // U
        0x19: 0x09, // V
        0x1A: 0x0D, // W
        0x1B: 0x07, // X
        0x1C: 0x10, // Y
        0x1D: 0x06, // Z

        // Top-row digits 1-9, 0
        0x1E: 0x12, // 1
        0x1F: 0x13, // 2
        0x20: 0x14, // 3
        0x21: 0x15, // 4
        0x22: 0x17, // 5
        0x23: 0x16, // 6
        0x24: 0x1A, // 7
        0x25: 0x1C, // 8
        0x26: 0x19, // 9
        0x27: 0x1D, // 0

        // Control & whitespace
        0x28: 0x24, // Return
        0x29: 0x35, // Escape
        0x2A: 0x33, // Backspace / Delete
        0x2B: 0x30, // Tab
        0x2C: 0x31, // Space

        // Punctuation
        0x2D: 0x1B, // Minus
        0x2E: 0x18, // Equal
        0x2F: 0x21, // LeftBracket
        0x30: 0x1E, // RightBracket
        0x31: 0x2A, // Backslash
        0x32: 0x2A, // Non-US # / ~
        0x33: 0x29, // Semicolon
        0x34: 0x27, // Quote
        0x35: 0x32, // Grave
        0x36: 0x2B, // Comma
        0x37: 0x2F, // Period
        0x38: 0x2C, // Slash
        0x39: 0x39, // CapsLock

        // Function keys F1-F12
        0x3A: 0x7A, // F1
        0x3B: 0x78, // F2
        0x3C: 0x63, // F3
        0x3D: 0x76, // F4
        0x3E: 0x60, // F5
        0x3F: 0x61, // F6
        0x40: 0x62, // F7
        0x41: 0x64, // F8
        0x42: 0x65, // F9
        0x43: 0x6D, // F10
        0x44: 0x67, // F11
        0x45: 0x6F, // F12

        // Navigation & editing
        0x46: 0x69, // PrintScreen -> F13
        0x47: 0x6B, // ScrollLock -> F14
        0x48: 0x71, // Pause -> F15
        0x49: 0x72, // Insert / Help
        0x4A: 0x73, // Home
        0x4B: 0x74, // PageUp
        0x4C: 0x75, // ForwardDelete
        0x4D: 0x77, // End
        0x4E: 0x79, // PageDown
        0x4F: 0x7C, // RightArrow
        0x50: 0x7B, // LeftArrow
        0x51: 0x7D, // DownArrow
        0x52: 0x7E, // UpArrow

        // Keypad
        0x53: 0x47, // NumLock / Clear
        0x54: 0x4B, // KeypadDivide
        0x55: 0x43, // KeypadMultiply
        0x56: 0x4E, // KeypadMinus
        0x57: 0x45, // KeypadPlus
        0x58: 0x4C, // KeypadEnter
        0x59: 0x53, // Keypad1
        0x5A: 0x54, // Keypad2
        0x5B: 0x55, // Keypad3
        0x5C: 0x56, // Keypad4
        0x5D: 0x57, // Keypad5
        0x5E: 0x58, // Keypad6
        0x5F: 0x59, // Keypad7
        0x60: 0x5B, // Keypad8
        0x61: 0x5C, // Keypad9
        0x62: 0x52, // Keypad0
        0x63: 0x41, // KeypadDecimal
        0x64: 0x0A, // Non-US Backslash / ISO Section
        0x65: 0x6E, // Application / ContextMenu
        0x67: 0x51, // KeypadEquals

        // Extended Function keys F13-F20
        0x68: 0x69, // F13
        0x69: 0x6B, // F14
        0x6A: 0x71, // F15
        0x6B: 0x6A, // F16
        0x6C: 0x40, // F17
        0x6D: 0x4F, // F18
        0x6E: 0x50, // F19
        0x6F: 0x5A, // F20

        // Modifiers
        0xE0: 0x3B, // LeftControl
        0xE1: 0x38, // LeftShift
        0xE2: 0x3A, // LeftAlt / Option
        0xE3: 0x37, // LeftGUI / Command
        0xE4: 0x3E, // RightControl
        0xE5: 0x3C, // RightShift
        0xE6: 0x3D, // RightAlt / Option
        0xE7: 0x36, // RightGUI / Command
    ]
}
