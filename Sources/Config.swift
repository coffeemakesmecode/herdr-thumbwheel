import CoreGraphics
import Foundation

/// A path handed over at launch, as `--flag value` or an environment variable.
/// The helper runs as an app bundle started with `open`, which does not pass
/// herdr's plugin environment through, so run.sh forwards it as flags.
func launchSetting(flag: String, env: String) -> String? {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: flag), i + 1 < args.count, !args[i + 1].isEmpty {
        return args[i + 1]
    }
    if let value = ProcessInfo.processInfo.environment[env], !value.isEmpty {
        return value
    }
    return nil
}

/// A modifier key that, held while rolling, changes what the wheel moves between.
enum Modifier: String {
    case shift, option, control, command, none

    var flag: CGEventFlags? {
        switch self {
        case .shift: return .maskShift
        case .option: return .maskAlternate
        case .control: return .maskControl
        case .command: return .maskCommand
        case .none: return nil
        }
    }
}

/// Which Ctrl+Tab / Ctrl+Shift+Tab keystrokes to turn into herdr tab steps.
/// Logi Options+'s "Tab navigation" thumb-wheel preset types these.
enum KeystrokeMode: String {
    /// Only keystrokes posted by Logitech software (never a physical keyboard).
    case logitech
    /// Any Ctrl+Tab over herdr, including typed ones.
    case any
    case off
}

/// How a step reaches herdr.
enum Navigation: String {
    /// The socket API, or herdr's own shortcuts when saved SSH machines exist.
    case auto
    /// herdr's socket API. Precise, works on any herdr window, local server only.
    case api
    /// Press herdr's own shortcuts in the focused herdr window. Follows the
    /// sidebar across saved SSH machines.
    case keys
}

struct Config {
    /// Bundle identifiers of terminals that may host herdr.
    var hosts: Set<String> = [
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "com.apple.Terminal",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "dev.warp.Warp-Stable",
        "com.raphaelamorim.rio",
    ]
    var stepper = StepperSettings()
    /// Flip the direction if the wheel feels backwards (e.g. with Scroll Reverser).
    var invert = false
    /// Wrap from the last tab back to the first.
    var wrap = true
    /// Held while rolling: move between panes in the current tab.
    var paneModifier: Modifier = .option
    /// Held while rolling: move between workspaces.
    var workspaceModifier: Modifier = .shift
    var keystrokes: KeystrokeMode = .logitech
    var navigation: Navigation = .auto
    /// Also react to two-finger horizontal swipes on a trackpad / Magic Mouse.
    var includeTrackpad = false
    /// Require at least one attached herdr client before taking any scroll.
    var requireHerdrClient = true
    /// When non-empty, the window under the pointer must have a title containing
    /// this text. Pair it with herdr's `ui.window_title` setting.
    var titleContains = ""
    var debug = false

    static let fileName = "config.toml"

    static func directory() -> URL {
        if let dir = launchSetting(flag: "--config-dir", env: "HERDR_PLUGIN_CONFIG_DIR") {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/herdr-thumbwheel", isDirectory: true)
    }

    static func load() -> (Config, [String]) {
        let url = directory().appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            return (Config(), [])
        }
        return parse(text)
    }

    /// Writes `key = literal` into config.toml, replacing an existing
    /// uncommented line for that key or appending one. Comments, ordering and
    /// keys this function is not asked about are left exactly as they were.
    static func write(_ updates: [(key: String, literal: String)]) throws {
        let dir = directory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName)
        var lines = (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        if lines.last == "" { lines.removeLast() }
        if lines.isEmpty {
            lines = ["# herdr-thumbwheel settings. Edited by the settings popup; hand edits are kept.",
                     "# All options: https://github.com/coffeemakesmecode/herdr-thumbwheel/blob/main/config.example.toml"]
        }
        for (key, literal) in updates {
            let replacement = "\(key) = \(literal)"
            if let i = lines.firstIndex(where: { line in
                let body = stripComment(line).trimmingCharacters(in: .whitespaces)
                guard let eq = body.firstIndex(of: "=") else { return false }
                return body[..<eq].trimmingCharacters(in: .whitespaces) == key
            }) {
                lines[i] = replacement
            } else {
                lines.append(replacement)
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Parses a tiny TOML subset: `key = value` lines, `#` comments,
    /// quoted strings, booleans, numbers and one-line string arrays.
    static func parse(_ text: String) -> (Config, [String]) {
        var config = Config()
        var warnings: [String] = []

        for (lineNumber, rawLine) in text.components(separatedBy: .newlines).enumerated() {
            let line = stripComment(rawLine).trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("[") { continue }
            guard let eq = line.firstIndex(of: "=") else {
                warnings.append("line \(lineNumber + 1): expected key = value")
                continue
            }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)

            func number() -> Double? {
                guard let n = Double(value), n >= 0 else {
                    warnings.append("\(key): expected a non-negative number, got \(value)")
                    return nil
                }
                return n
            }
            func bool() -> Bool? {
                switch value.lowercased() {
                case "true": return true
                case "false": return false
                default:
                    warnings.append("\(key): expected true or false, got \(value)")
                    return nil
                }
            }

            switch key {
            case "hosts":
                let list = stringList(value)
                if list.isEmpty { warnings.append("hosts: empty list ignored") } else { config.hosts = Set(list) }
            case "extra_hosts":
                config.hosts.formUnion(stringList(value))
            case "threshold":
                if let n = number(), n > 0 { config.stepper.threshold = n }
            case "cooldown_ms":
                if let n = number() { config.stepper.cooldown = n / 1000 }
            case "idle_reset_ms":
                if let n = number() { config.stepper.idleReset = n / 1000 }
            case "one_per_gesture":
                if let b = bool() { config.stepper.onePerGesture = b }
            case "invert":
                if let b = bool() { config.invert = b }
            case "wrap":
                if let b = bool() { config.wrap = b }
            case "pane_modifier", "workspace_modifier":
                guard let m = Modifier(rawValue: unquote(value).lowercased()) else {
                    warnings.append("\(key): expected shift, option, control, command or none")
                    continue
                }
                if key == "pane_modifier" { config.paneModifier = m } else { config.workspaceModifier = m }
            case "keystrokes":
                if let m = KeystrokeMode(rawValue: unquote(value).lowercased()) {
                    config.keystrokes = m
                } else {
                    warnings.append("keystrokes: expected logitech, any or off")
                }
            case "navigation":
                if let m = Navigation(rawValue: unquote(value).lowercased()) {
                    config.navigation = m
                } else {
                    warnings.append("navigation: expected auto, api or keys")
                }
            case "include_trackpad":
                if let b = bool() { config.includeTrackpad = b }
            case "require_herdr_client":
                if let b = bool() { config.requireHerdrClient = b }
            case "title_contains":
                config.titleContains = unquote(value)
            case "debug":
                if let b = bool() { config.debug = b }
            default:
                warnings.append("unknown key \(key)")
            }
        }
        if config.paneModifier == config.workspaceModifier && config.paneModifier != .none {
            warnings.append("pane_modifier and workspace_modifier are both \(config.paneModifier.rawValue); workspace switching is off")
            config.workspaceModifier = .none
        }
        return (config, warnings)
    }

    static func stripComment(_ line: String) -> String {
        var inQuotes = false
        for (i, ch) in line.enumerated() {
            if ch == "\"" { inQuotes.toggle() }
            if ch == "#" && !inQuotes { return String(line.prefix(i)) }
        }
        return line
    }

    static func unquote(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, (t.hasPrefix("\"") && t.hasSuffix("\"")) || (t.hasPrefix("'") && t.hasSuffix("'")) {
            t = String(t.dropFirst().dropLast())
        }
        return t
    }

    static func stringList(_ s: String) -> [String] {
        var t = s.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("[") && t.hasSuffix("]") { t = String(t.dropFirst().dropLast()) }
        return t.split(separator: ",")
            .map { unquote(String($0)) }
            .filter { !$0.isEmpty }
    }
}
