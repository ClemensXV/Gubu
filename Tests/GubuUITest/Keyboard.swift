import Carbon
import Foundation

/// What the keys of this Mac's keyboard layout type, so that the tests press
/// them as a person at this keyboard does.
enum Keyboard {
    static func character(_ code: Int, shift: Bool = false) -> String {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let property = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let data = Unmanaged<CFData>.fromOpaque(property).takeUnretainedValue() as Data
        return data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "" }
            var dead: UInt32 = 0
            var length = 0
            var characters = [UniChar](repeating: 0, count: 4)
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), shift ? 2 : 0, UInt32(LMGetKbdType()),
                           OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, 4, &length, &characters)
            return String(utf16CodeUnits: characters, count: length)
        }
    }

    /// The key for Back: macOS moves ⌘[ to ⌘Ö where [ needs ⌥.
    static var backKey: String { character(41) == "ö" ? "Ö" : "[" }

    /// Letters and signs that sit elsewhere, or not at all, on a US keyboard:
    /// Y and Z, the keys right of P, L and 0, and the digits with Shift.
    static var keysToRecord: [(key: String, code: Int, modifiers: Int, held: String)] {
        let codes = [16, 6, 33, 30, 41, 39, 42, 27, 44, 38]
        let held = [(5, "⌥⌘"), (8, "⌃"), (12, "⌃⌥")]
        var keys = codes.flatMap { code in held.map { (character(code), code, $0.0, $0.1) } }
        keys += [16, 6, 23, 44].map { (character($0), $0, 3, "⇧⌘") }
        keys += [16, 6, 23, 44].map { (character($0), $0, 10, "⌃⇧") }
        return keys
    }
}
