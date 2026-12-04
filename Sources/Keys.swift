import Carbon
import CoreGraphics
import Foundation

// Navigation by pressing herdr's own keyboard shortcuts.
//
// herdr's socket API only reaches the local server. Workspaces on saved SSH
// machines ("machines" in the sidebar) live on other servers, and which machine
// the sidebar is showing is private to the herdr client in your terminal. The
// client's own shortcuts (prefix+n, prefix+tab, next_workspace…) already know
// all of that, so when machines are in use the helper presses those shortcuts
// for you instead of calling the API.

/// One key press: a virtual key code plus the modifiers held with it.
struct KeyChord: Equatable {
    var keyCode: CGKeyCode
    var flags: CGEventFlags
}

/// A herdr binding as the key presses that trigger it (the prefix first, when
/// the binding uses one).
struct KeyBinding: Equatable {
    var chords: [KeyChord]
    var label: String
}

/// herdr's navigation bindings, read from herdr's own config.toml.
struct HerdrKeys {
    var prefix = "ctrl+b"
    var nextTab = ["prefix+n"]
    var previousTab = ["prefix+p"]
    var nextPane = ["prefix+tab"]
    var previousPane = ["prefix+shift+tab"]
    /// Unbound by default in herdr.
    var nextWorkspace: [String] = []
    var previousWorkspace: [String] = []

    /// Where herdr reads its config: $HERDR_CONFIG_PATH, then
    /// $XDG_CONFIG_HOME/herdr/config.toml, then ~/.config/herdr/config.toml.
    static func configPath() -> URL {
        let env = ProcessInfo.processInfo.environment
        if let path = env["HERDR_CONFIG_PATH"], !path.isEmpty { return URL(fileURLWithPath: path) }
        if let dir = env["XDG_CONFIG_HOME"], !dir.isEmpty {
            return URL(fileURLWithPath: dir).appendingPathComponent("herdr/config.toml")
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/herdr/config.toml")
    }

    static func load() -> HerdrKeys {
        guard let text = try? String(contentsOf: configPath(), encoding: .utf8) else { return HerdrKeys() }
        return parse(text)
    }

    /// Reads the `[keys]` table. A binding can be a string or a list of strings.
    static func parse(_ text: String) -> HerdrKeys {
        var keys = HerdrKeys()
        var table = ""
        for rawLine in text.components(separatedBy: .newlines) {
            let line = Config.stripComment(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") {
                table = line.hasPrefix("[[") ? "" : line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                continue
            }
            guard table == "keys", let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let raw = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let values = raw.hasPrefix("[") ? Config.stringList(raw) : [Config.unquote(raw)].filter { !$0.isEmpty }
            switch key {
            case "prefix": keys.prefix = values.first ?? ""
            case "next_tab": keys.nextTab = values
            case "previous_tab": keys.previousTab = values
            case "cycle_pane_next": keys.nextPane = values
            case "cycle_pane_previous": keys.previousPane = values
            case "next_workspace": keys.nextWorkspace = values
            case "previous_workspace": keys.previousWorkspace = values
            default: break
            }
        }
        return keys
    }

    func labels(_ level: Level, _ step: Step) -> [String] {
        switch (level, step) {
        case (.tab, .next): return nextTab
        case (.tab, .previous): return previousTab
        case (.pane, .next): return nextPane
        case (.pane, .previous): return previousPane
        case (.workspace, .next): return nextWorkspace
        case (.workspace, .previous): return previousWorkspace
        }
    }

    /// The key presses for a step, or nil when herdr has no usable binding.
    /// A direct shortcut (no prefix) wins when there is one: pressing the
    /// prefix briefly shows herdr's prefix bar before the second key lands.
    /// `allowOption: false` skips shortcuts that need ⌥, for a terminal
    /// that doesn't pass ⌥ on as Alt (iTerm2 with Option keys set to Normal).
    func binding(_ level: Level, _ step: Step, layout: KeyboardLayout, allowOption: Bool = true) -> KeyBinding? {
        let candidates = labels(level, step).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let ordered = candidates.filter { !$0.hasPrefix("prefix+") } + candidates.filter { $0.hasPrefix("prefix+") }
        return ordered.lazy
            .compactMap { self.binding(text: $0, layout: layout) }
            .first { allowOption || !$0.chords.contains { $0.flags.contains(.maskAlternate) } }
    }

    private func binding(text: String, layout: KeyboardLayout) -> KeyBinding? {
        if text.hasPrefix("prefix+") {
            guard let p = HerdrKeys.chord(prefix, layout: layout),
                  let k = HerdrKeys.chord(String(text.dropFirst("prefix+".count)), layout: layout)
            else { return nil }
            return KeyBinding(chords: [p, k], label: "\(prefix), \(text.dropFirst("prefix+".count))")
        }
        guard let k = HerdrKeys.chord(text, layout: layout) else { return nil }
        return KeyBinding(chords: [k], label: text)
    }

    /// Parses one chord in herdr's syntax, e.g. "ctrl+b", "shift+tab", "N", "f12".
    static func chord(_ text: String, layout: KeyboardLayout) -> KeyChord? {
        let s = text.trimmingCharacters(in: .whitespaces)
        var flags: CGEventFlags = []
        var keyName: String?
        if s == "+" {
            keyName = "+"
        } else if s.hasSuffix("++") {
            keyName = "+"
            for token in s.dropLast(2).split(separator: "+", omittingEmptySubsequences: false) {
                guard let m = modifier(String(token)) else { return nil }
                flags.insert(m)
            }
        } else {
            for token in s.split(separator: "+", omittingEmptySubsequences: false) {
                let t = token.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { return nil }
                if let m = modifier(t) {
                    flags.insert(m)
                } else if keyName == nil {
                    keyName = t
                } else {
                    return nil
                }
            }
        }
        guard let name = keyName else { return nil }

        if let code = namedKeys[name.lowercased()] { return KeyChord(keyCode: code, flags: flags) }
        if let ch = punctuationNames[name.lowercased()] ?? (name.count == 1 ? name.first : nil) {
            var char = ch
            if char.isUppercase, char.isASCII {
                flags.insert(.maskShift)
                char = Character(char.lowercased())
            }
            guard let (code, needsShift) = layout.key(for: char) else { return nil }
            if needsShift { flags.insert(.maskShift) }
            return KeyChord(keyCode: code, flags: flags)
        }
        let lower = name.lowercased()
        if lower.hasPrefix("f"), let n = Int(lower.dropFirst()), let code = functionKeys[n] {
            return KeyChord(keyCode: code, flags: flags)
        }
        return nil
    }

    private static func modifier(_ token: String) -> CGEventFlags? {
        switch token.trimmingCharacters(in: .whitespaces).lowercased() {
        case "ctrl", "control": return .maskControl
        case "shift": return .maskShift
        case "alt", "option", "meta": return .maskAlternate
        case "cmd", "command", "super": return .maskCommand
        default: return nil
        }
    }

    private static let namedKeys: [String: CGKeyCode] = [
        "space": 49, "enter": 36, "return": 36, "esc": 53, "escape": 53, "tab": 48,
        "backspace": 51, "bs": 51, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    private static let punctuationNames: [String: Character] = [
        "minus": "-", "comma": ",", "period": ".", "slash": "/", "backslash": "\\", "quote": "'",
        "double_quote": "\"", "double-quote": "\"", "semicolon": ";", "colon": ":", "percent": "%",
        "ampersand": "&", "backtick": "`", "plus": "+",
    ]
    private static let functionKeys: [Int: CGKeyCode] = [
        1: 122, 2: 120, 3: 99, 4: 118, 5: 96, 6: 97, 7: 98, 8: 100, 9: 101, 10: 109,
        11: 103, 12: 111, 13: 105, 14: 107, 15: 113, 16: 106, 17: 64, 18: 79, 19: 80, 20: 90,
    ]

    /// Flags for a posted key that look like a real key press.
    ///
    /// The shortcut's modifiers replace whatever the event was created with,
    /// but the key's own marker bits stay: macOS tags function keys with the
    /// fn flag and arrows with the numeric-pad flag. A real modifier press
    /// also says which side it came from (left or right ⌥, and so on).
    /// iTerm2 needs that: it applies the left or right Option key setting
    /// and, without a side, drops ⌥ altogether, so ctrl+alt+] arrived as
    /// plain ctrl+].
    static func eventFlags(created: CGEventFlags, chord: CGEventFlags, rightOption: Bool = false) -> CGEventFlags {
        let modifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand, .maskAlphaShift]
        var flags = CGEventFlags(rawValue: created.subtracting(modifiers).rawValue & ~deviceSideBits).union(chord)
        if chord.contains(.maskControl) { flags.insert(CGEventFlags(rawValue: 0x01)) }   // left control
        if chord.contains(.maskShift) { flags.insert(CGEventFlags(rawValue: 0x02)) }     // left shift
        if chord.contains(.maskCommand) { flags.insert(CGEventFlags(rawValue: 0x08)) }   // left command
        if chord.contains(.maskAlternate) { flags.insert(CGEventFlags(rawValue: rightOption ? 0x40 : 0x20)) }
        return flags
    }

    /// NX_DEVICE*KEYMASK: which physical modifier key (left/right) is down.
    private static let deviceSideBits: UInt64 = 0x01 | 0x02 | 0x04 | 0x08 | 0x10 | 0x20 | 0x40 | 0x2000

    /// How iTerm2 treats ⌥ in its default profile. Each Option key is set
    /// separately to Normal (types special characters such as “), Meta or
    /// Esc+ (both act as Alt). Nil when iTerm2's settings can't be read.
    struct OptionKeys: Equatable {
        /// Some Option key acts as Alt, so ⌥ shortcuts can reach herdr.
        var sendsAlt: Bool
        /// Only the right one does: press right ⌥.
        var right: Bool
    }

    static func itermOptionKeys() -> OptionKeys? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.googlecode.iterm2.plist")
        guard let data = try? Data(contentsOf: url),
              let prefs = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let profiles = prefs["New Bookmarks"] as? [[String: Any]]
        else { return nil }
        let guid = prefs["Default Bookmark Guid"] as? String
        guard let profile = profiles.first(where: { $0["Guid"] as? String == guid }) ?? profiles.first else { return nil }
        let left = profile["Option Key Sends"] as? Int ?? 0
        let right = profile["Right Option Key Sends"] as? Int ?? 0
        return OptionKeys(sendsAlt: left != 0 || right != 0, right: left == 0 && right != 0)
    }

    /// ⌥ handling for the terminal app that will receive the keys.
    static func optionKeys(forTerminal bundleID: String?, iterm: OptionKeys?) -> OptionKeys {
        if bundleID == "com.googlecode.iterm2", let iterm { return iterm }
        return OptionKeys(sendsAlt: true, right: false)
    }

    /// Marks events the helper posts, so its own event tap lets them through.
    static let eventMarker: Int64 = 0x7468_756D_6277 // "thumbw"

    /// Presses and releases each chord in order, delivered straight to the
    /// terminal app `pid`. Events posted into the system's input stream pick
    /// up whatever modifiers are down at that moment, such as the Shift that
    /// Logi Options+ holds for Ctrl+Shift+Tab or the ⇧ you hold to choose
    /// workspaces, which turned prefix+p into "P". Sending to the app directly,
    /// with explicit flags, keeps the shortcut exactly as written.
    static func press(_ binding: KeyBinding, to pid: pid_t, rightOption: Bool = false) {
        let source = CGEventSource(stateID: .privateState)
        for chord in binding.chords {
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: chord.keyCode, keyDown: down)
                else { continue }
                event.flags = eventFlags(created: event.flags, chord: chord.flags, rightOption: rightOption)
                event.setIntegerValueField(.eventSourceUserData, value: eventMarker)
                event.postToPid(pid)
            }
        }
    }
}

/// Maps characters to key codes on the current keyboard layout, so "prefix+n"
/// presses the key that types "n" on a Dvorak or AZERTY keyboard too.
struct KeyboardLayout {
    private var table: [Character: (CGKeyCode, Bool)] = [:]

    /// Must run on the main thread (Text Input Sources).
    static func current() -> KeyboardLayout {
        var layout = KeyboardLayout()
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return .ansi }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        data.withUnsafeBytes { bytes in
            guard let ptr = bytes.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            // Unshifted first, so "n" maps to the plain key rather than a shifted one.
            for shifted in [false, true] {
                let state = shifted ? UInt32((shiftKey >> 8) & 0xFF) : 0
                for code in 0..<UInt16(128) where !keypadCodes.contains(code) {
                    var dead: UInt32 = 0
                    var length = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    let status = UCKeyTranslate(ptr, code, UInt16(kUCKeyActionDown), state, UInt32(LMGetKbdType()),
                                                OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
                    guard status == noErr, length == 1,
                          let scalar = Unicode.Scalar(chars[0]), scalar.value >= 0x20 else { continue }
                    let ch = Character(scalar)
                    if layout.table[ch] == nil { layout.table[ch] = (CGKeyCode(code), shifted) }
                }
            }
        }
        return layout.table.isEmpty ? .ansi : layout
    }

    func key(for ch: Character) -> (CGKeyCode, Bool)? { table[ch] }

    private static let keypadCodes: Set<UInt16> = [65, 67, 69, 71, 75, 76, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]

    /// US ANSI, used when the layout cannot be read.
    static let ansi: KeyboardLayout = {
        var layout = KeyboardLayout()
        let plain: [(String, CGKeyCode)] = [
            ("a", 0), ("s", 1), ("d", 2), ("f", 3), ("h", 4), ("g", 5), ("z", 6), ("x", 7), ("c", 8), ("v", 9),
            ("b", 11), ("q", 12), ("w", 13), ("e", 14), ("r", 15), ("y", 16), ("t", 17), ("1", 18), ("2", 19),
            ("3", 20), ("4", 21), ("6", 22), ("5", 23), ("=", 24), ("9", 25), ("7", 26), ("-", 27), ("8", 28),
            ("0", 29), ("]", 30), ("o", 31), ("u", 32), ("[", 33), ("i", 34), ("p", 35), ("l", 37), ("j", 38),
            ("'", 39), ("k", 40), (";", 41), ("\\", 42), (",", 43), ("/", 44), ("n", 45), ("m", 46), (".", 47),
            ("`", 50), (" ", 49),
        ]
        let shifted: [(String, CGKeyCode)] = [
            ("!", 18), ("@", 19), ("#", 20), ("$", 21), ("^", 22), ("%", 23), ("+", 24), ("(", 25), ("&", 26),
            ("_", 27), ("*", 28), (")", 29), ("}", 30), ("{", 33), ("\"", 39), (":", 41), ("|", 42), ("<", 43),
            ("?", 44), (">", 47), ("~", 50),
        ]
        for (s, c) in plain { layout.table[Character(s)] = (c, false) }
        for (s, c) in shifted { layout.table[Character(s)] = (c, true) }
        return layout
    }()
}

extension HerdrKeys {
    /// herdr's config field for a step, e.g. "next_workspace".
    static func fieldName(_ level: Level, _ step: Step) -> String {
        let dir = step == .next ? "next" : "previous"
        switch level {
        case .tab: return "\(dir)_tab"
        case .pane: return "cycle_pane_\(dir)"
        case .workspace: return "\(dir)_workspace"
        }
    }

    /// A binding to suggest when one is missing.
    static func suggestion(_ level: Level, _ step: Step) -> String {
        switch (level, step) {
        case (.workspace, .next): return "prefix+]"
        case (.workspace, .previous): return "prefix+["
        default: return HerdrKeys().labels(level, step).first ?? ""
        }
    }
}
