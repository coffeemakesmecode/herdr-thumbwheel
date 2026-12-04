import Darwin
import Foundation

// `herdr-thumbwheel settings`: a small full-screen terminal UI, opened by herdr
// as a plugin popup. Every change is written to config.toml straight away and
// the running helper is told to reload, so there is no save step to forget.

private enum Kind {
    case choice([String])
    case number(step: Int, min: Int, max: Int, unit: String)
    case toggle
}

private struct Item {
    let section: String
    let label: String
    let key: String
    let kind: Kind
    let hint: String
    let get: (Config) -> String
    let literal: (String) -> String
}

private func quoted(_ v: String) -> String { "\"\(v)\"" }
private func bare(_ v: String) -> String { v }
private func onOff(_ b: Bool) -> String { b ? "on" : "off" }
private func boolLiteral(_ v: String) -> String { v == "on" ? "true" : "false" }

private let modifierChoices = ["shift", "option", "control", "command", "none"]
private let modifierSymbols = ["shift": "⇧ shift", "option": "⌥ option", "control": "⌃ control",
                               "command": "⌘ command", "none": "off"]

private let items: [Item] = [
    Item(section: "CONTROLS", label: "Workspaces", key: "workspace_modifier", kind: .choice(modifierChoices),
         hint: "Hold this key while rolling to move between workspaces (the left sidebar).",
         get: { $0.workspaceModifier.rawValue }, literal: quoted),
    Item(section: "CONTROLS", label: "Panes", key: "pane_modifier", kind: .choice(modifierChoices),
         hint: "Hold this key while rolling to move between the panes of the current tab.",
         get: { $0.paneModifier.rawValue }, literal: quoted),
    Item(section: "SPEED", label: "Pause between steps", key: "cooldown_ms",
         kind: .number(step: 20, min: 0, max: 1000, unit: " ms"),
         hint: "After each switch, ignore the wheel this long. Higher is slower and steadier.",
         get: { String(Int(($0.stepper.cooldown * 1000).rounded())) }, literal: bare),
    Item(section: "SPEED", label: "Roll distance", key: "threshold",
         kind: .number(step: 5, min: 5, max: 200, unit: " pt"),
         hint: "Horizontal-scroll mode: how far to roll for one step. Not used by Options+ Tab navigation.",
         get: { String(Int($0.stepper.threshold.rounded())) }, literal: bare),
    Item(section: "SPEED", label: "One step per flick", key: "one_per_gesture", kind: .toggle,
         hint: "Horizontal-scroll mode: move exactly once per flick, however far you roll.",
         get: { onOff($0.stepper.onePerGesture) }, literal: boolLiteral),
    Item(section: "BEHAVIOUR", label: "Wrap around", key: "wrap", kind: .toggle,
         hint: "From the last tab, roll on to the first (and back).",
         get: { onOff($0.wrap) }, literal: boolLiteral),
    Item(section: "BEHAVIOUR", label: "Reverse direction", key: "invert", kind: .toggle,
         hint: "Horizontal-scroll mode: swap left and right.",
         get: { onOff($0.invert) }, literal: boolLiteral),
    Item(section: "BEHAVIOUR", label: "Options+ Tab navigation", key: "keystrokes",
         kind: .choice(["logitech", "any", "off"]),
         hint: "Ctrl+Tab from Logi Options+ 'Tab navigation'. 'logitech' ignores Ctrl+Tab typed on a keyboard.",
         get: { $0.keystrokes.rawValue }, literal: quoted),
    Item(section: "BEHAVIOUR", label: "Switch using", key: "navigation", kind: .choice(["auto", "api", "keys"]),
         hint: "auto: herdr's API, or herdr's own shortcuts once you add SSH machines (needed to reach them).",
         get: { $0.navigation.rawValue }, literal: quoted),
    Item(section: "BEHAVIOUR", label: "Trackpad swipes", key: "include_trackpad", kind: .toggle,
         hint: "Also react to two-finger sideways swipes on a trackpad or Magic Mouse.",
         get: { onOff($0.includeTrackpad) }, literal: boolLiteral),
    Item(section: "BEHAVIOUR", label: "Debug log", key: "debug", kind: .toggle,
         hint: "Log every gesture decision to the helper's log (see the check action).",
         get: { onOff($0.debug) }, literal: boolLiteral),
]

// MARK: - Terminal

private var originalTermios = termios()

private func enterRawMode() {
    tcgetattr(STDIN_FILENO, &originalTermios)
    var raw = originalTermios
    raw.c_lflag &= ~tcflag_t(ICANON | ECHO | ISIG | IEXTEN)
    raw.c_iflag &= ~tcflag_t(IXON | ICRNL)
    withUnsafeMutableBytes(of: &raw.c_cc) { cc in
        cc[Int(VMIN)] = 1
        cc[Int(VTIME)] = 0
    }
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
    // Alternate screen, hide cursor.
    FileHandle.standardOutput.write("\u{1B}[?1049h\u{1B}[?25l".data(using: .utf8)!)
}

private func leaveRawMode() {
    FileHandle.standardOutput.write("\u{1B}[?25h\u{1B}[?1049l".data(using: .utf8)!)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &originalTermios)
}

private enum Key {
    case up, down, left, right, enter, reset, quit, other
}

private func readKey() -> Key {
    var buffer = [UInt8](repeating: 0, count: 16)
    let n = read(STDIN_FILENO, &buffer, buffer.count)
    guard n > 0 else { return .quit }
    let bytes = Array(buffer.prefix(n))
    switch bytes {
    case [0x1B, 0x5B, 0x41], [0x1B, 0x4F, 0x41]: return .up
    case [0x1B, 0x5B, 0x42], [0x1B, 0x4F, 0x42]: return .down
    case [0x1B, 0x5B, 0x43], [0x1B, 0x4F, 0x43]: return .right
    case [0x1B, 0x5B, 0x44], [0x1B, 0x4F, 0x44]: return .left
    case [0x1B], [UInt8(ascii: "q")], [0x03]: return .quit
    case [UInt8(ascii: "k")]: return .up
    case [UInt8(ascii: "j")]: return .down
    case [UInt8(ascii: "l")]: return .right
    case [UInt8(ascii: "h")]: return .left
    case [0x0D], [0x0A], [UInt8(ascii: " ")]: return .enter
    case [UInt8(ascii: "r")]: return .reset
    default: return .other
    }
}

private func terminalWidth() -> Int {
    var size = winsize()
    if ioctl(STDOUT_FILENO, TIOCGWINSZ, &size) == 0, size.ws_col > 0 { return Int(size.ws_col) }
    return 80
}

// MARK: - Helper process

/// The running helper's pid, if the pidfile still points at one.
private func helperPID() -> pid_t? {
    let url = stateDirectory().appendingPathComponent("daemon.pid")
    guard let text = try? String(contentsOf: url, encoding: .utf8),
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0
    else { return nil }
    let args = Gate.arguments(of: pid)
    guard args.contains("run"), args.first?.hasSuffix("herdr-thumbwheel") == true else { return nil }
    return pid
}

private func helperState() -> String {
    guard helperPID() != nil else { return "not running" }
    let status = (try? String(contentsOf: stateDirectory().appendingPathComponent("status"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "starting"
    return status == "waiting-for-accessibility" ? "needs permission" : status
}

// MARK: - UI

func runSettings() -> Int32 {
    guard isatty(STDIN_FILENO) == 1 else {
        print("settings needs an interactive terminal; open it from herdr with the plugin's settings action")
        return 64
    }
    var selected = 0
    var message = ""
    let restore: @convention(c) (Int32) -> Void = { _ in
        leaveRawMode()
        exit(0)
    }
    signal(SIGTERM, restore)
    signal(SIGHUP, restore)
    enterRawMode()
    defer { leaveRawMode() }

    while true {
        let (config, warnings) = Config.load()
        if !warnings.isEmpty && message.isEmpty { message = "config: " + warnings[0] }
        draw(config: config, selected: selected, message: message)
        message = ""

        switch readKey() {
        case .quit: return 0
        case .up: selected = (selected + items.count - 1) % items.count
        case .down: selected = (selected + 1) % items.count
        case .left: message = change(items[selected], in: config, by: -1)
        case .right, .enter: message = change(items[selected], in: config, by: 1)
        case .reset: message = resetAll()
        case .other: break
        }
    }
}

/// Moves one item's value one notch and saves. Returns a status message.
private func change(_ item: Item, in config: Config, by direction: Int) -> String {
    let current = item.get(config)
    var updates: [(key: String, literal: String)] = []
    var note = ""

    switch item.kind {
    case .choice(let options):
        let i = options.firstIndex(of: current) ?? 0
        let next = options[(i + direction + options.count) % options.count]
        updates.append((item.key, item.literal(next)))
        // Two levels cannot share a modifier: swap rather than refuse.
        if item.key == "pane_modifier" || item.key == "workspace_modifier", next != "none" {
            let otherKey = item.key == "pane_modifier" ? "workspace_modifier" : "pane_modifier"
            let other = otherKey == "pane_modifier" ? config.paneModifier.rawValue : config.workspaceModifier.rawValue
            if other == next {
                updates.append((otherKey, quoted(current)))
                let otherName = otherKey == "pane_modifier" ? "Panes" : "Workspaces"
                note = " · \(otherName) now uses \(modifierSymbols[current] ?? current)"
            }
        }
    case .number(let step, let lo, let hi, _):
        let value = min(hi, max(lo, (Int(current) ?? lo) + direction * step))
        updates.append((item.key, item.literal(String(value))))
    case .toggle:
        updates.append((item.key, item.literal(current == "on" ? "off" : "on")))
    }

    do {
        try Config.write(updates)
    } catch {
        return "could not save: \(error.localizedDescription)"
    }
    return applied() + note
}

private func resetAll() -> String {
    let defaults = Config()
    do {
        try Config.write(items.map { ($0.key, $0.literal($0.get(defaults))) })
    } catch {
        return "could not save: \(error.localizedDescription)"
    }
    return "Defaults restored · " + applied()
}

/// Tells the running helper to reload, and says whether it did.
private func applied() -> String {
    guard let pid = helperPID() else { return "Saved ✓ (helper not running: it will apply on next start)" }
    return kill(pid, SIGHUP) == 0 ? "Saved ✓ applied" : "Saved ✓ (could not reach helper)"
}

private func draw(config: Config, selected: Int, message: String) {
    let width = max(50, min(terminalWidth(), 76))
    let bold = "\u{1B}[1m", dim = "\u{1B}[2m", inverse = "\u{1B}[7m", reset = "\u{1B}[0m"
    let accent = "\u{1B}[36m", warn = "\u{1B}[33m", good = "\u{1B}[32m"
    var out = "\u{1B}[H\u{1B}[2J"
    func line(_ s: String = "") { out += s + "\u{1B}[K\r\n" }

    let state = helperState()
    let stateColour = state == "active" ? good : warn
    let title = " Herdr Thumbwheel · settings"
    let stateText = "helper: \(state) "
    line("\(bold)\(title)\(reset)" + String(repeating: " ", count: max(1, width - title.count - stateText.count))
         + "\(stateColour)\(stateText)\(reset)")
    line(dim + " " + String(repeating: "─", count: width - 2) + reset)

    var section = ""
    let labelWidth = items.map(\.label.count).max() ?? 20
    for (i, item) in items.enumerated() {
        if item.section != section {
            section = item.section
            line()
            line(" \(dim)\(section)\(reset)")
        }
        let raw = item.get(config)
        var shown: String
        switch item.kind {
        case .choice where item.key.hasSuffix("modifier"): shown = modifierSymbols[raw] ?? raw
        case .choice where item.key == "keystrokes": shown = raw == "logitech" ? "logitech only" : raw
        case .number(_, _, _, let unit): shown = raw + unit
        default: shown = raw
        }
        let label = item.label.padding(toLength: labelWidth, withPad: " ", startingAt: 0)
        if i == selected {
            line(" \(accent)›\(reset) \(bold)\(label)\(reset)   \(inverse) ‹ \(shown) › \(reset)")
        } else {
            line("   \(label)     \(shown)")
        }
    }

    line()
    line(dim + " " + String(repeating: "─", count: width - 2) + reset)
    for chunk in wrap(items[selected].hint, width: width - 2) { line(" " + chunk) }
    line()
    line(" \(dim)↑↓ select   ←→ change   r defaults   q close\(reset)")
    if !message.isEmpty { line(" \(message.hasPrefix("could not") || message.hasPrefix("config") ? warn : good)\(message)\(reset)") }

    FileHandle.standardOutput.write(out.data(using: .utf8)!)
}

private func wrap(_ text: String, width: Int) -> [String] {
    var lines: [String] = []
    var current = ""
    for word in text.split(separator: " ") {
        if current.count + word.count + 1 > width, !current.isEmpty {
            lines.append(current)
            current = ""
        }
        current += (current.isEmpty ? "" : " ") + word
    }
    if !current.isEmpty { lines.append(current) }
    return lines
}
