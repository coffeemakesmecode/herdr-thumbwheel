import Darwin
import Foundation

// `herdr-thumbwheel setup-shortcuts`: adds the herdr shortcuts that shortcut
// mode (saved SSH machines) works best with, to herdr's own config.toml.
//
// - a direct, single-press shortcut for each navigation action, so herdr's
//   prefix bar does not flash on every step
// - next_workspace / previous_workspace, which herdr leaves unbound
//
// Existing shortcuts are kept: new ones are added alongside them. Nothing is
// added that is already used elsewhere in the config. The edited file is
// checked with `herdr config check` before it replaces the original, and the
// original is backed up first.

enum ShortcutSetup {
    struct Want {
        let field: String
        let direct: String
        let prefix: String?
    }

    static let wants: [Want] = [
        // Ctrl + F-key, tested end to end in iTerm2: the helper pressed each
        // candidate and herdr's focus was checked. ⌥ never arrived (Option
        // keys on Normal, iTerm2's default) and neither did ⇧ + F-key.
        // herdr reads ctrl+F1-F4 in every terminal encoding; ctrl+F5/F6 need
        // the kitty keyboard protocol, which iTerm2, Ghostty, kitty and
        // Alacritty speak, so they go to the less frequent workspace steps.
        Want(field: "next_tab", direct: "ctrl+f2", prefix: nil),
        Want(field: "previous_tab", direct: "ctrl+f1", prefix: nil),
        Want(field: "cycle_pane_next", direct: "ctrl+f4", prefix: nil),
        Want(field: "cycle_pane_previous", direct: "ctrl+f3", prefix: nil),
        Want(field: "next_workspace", direct: "ctrl+f6", prefix: "prefix+]"),
        Want(field: "previous_workspace", direct: "ctrl+f5", prefix: "prefix+["),
    ]

    /// Shortcuts that earlier versions of this action added and that turned
    /// out not to reach herdr from iTerm2. Running the action again removes them.
    static let retired: Set<String> = Set([
        "ctrl+alt+shift+f1", "ctrl+alt+shift+f2", "ctrl+alt+shift+f3", "ctrl+alt+shift+f4",
        "ctrl+alt+f1", "ctrl+alt+f2",
        "ctrl+shift+f1", "ctrl+shift+f2", "ctrl+shift+f3", "ctrl+shift+f4", "shift+f1", "shift+f2",
    ].map(normalize))

    /// herdr's defaults for the fields above.
    static let defaults: [String: [String]] = [
        "next_tab": ["prefix+n"], "previous_tab": ["prefix+p"],
        "cycle_pane_next": ["prefix+tab"], "cycle_pane_previous": ["prefix+shift+tab"],
        "next_workspace": [], "previous_workspace": [],
    ]

    struct Plan {
        var added: [(field: String, keys: [String])] = []
        var removed: [(field: String, keys: [String])] = []
        var notes: [String] = []
        var text = ""
        var changed: Bool { !added.isEmpty || !removed.isEmpty }
    }

    /// Canonical form of a binding, for spotting duplicates: lower case,
    /// modifier aliases folded, modifiers sorted.
    static func normalize(_ binding: String) -> String {
        var t = binding.lowercased().trimmingCharacters(in: .whitespaces)
        var prefix = ""
        if t.hasPrefix("prefix+") { prefix = "prefix+"; t = String(t.dropFirst("prefix+".count)) }
        var parts = t.split(separator: "+").map(String.init)
        guard let key = parts.popLast() else { return binding }
        let aliases = ["control": "ctrl", "option": "alt", "meta": "alt", "command": "cmd", "super": "cmd"]
        let mods = Set(parts.map { aliases[$0] ?? $0 }).sorted()
        return prefix + (mods + [key]).joined(separator: "+")
    }

    static func usesOption(_ binding: String) -> Bool {
        binding.lowercased().split(separator: "+").contains { ["alt", "option", "meta"].contains($0) }
    }

    /// A value is on one line unless an array opens without closing.
    private static func isSingleLine(_ raw: String) -> Bool {
        guard raw.hasPrefix("[") else { return true }
        var inQuotes = false
        var outside = ""
        for ch in raw {
            if ch == "\"" { inQuotes.toggle(); continue }
            if !inQuotes { outside.append(ch) }
        }
        return outside.contains("]")
    }

    private static func literal(_ values: [String]) -> String {
        values.count == 1 ? "\"\(values[0])\"" : "[" + values.map { "\"\($0)\"" }.joined(separator: ", ") + "]"
    }

    static func plan(for text: String) -> Plan {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        var table = ""
        var keysHeader: Int?
        var fieldLines: [String: (index: Int, values: [String], comment: String)] = [:]
        var tricky: Set<String> = []
        var used: Set<String> = []

        for (i, rawLine) in lines.enumerated() {
            let body = Config.stripComment(rawLine)
            let line = body.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("[") && !line.contains("=") {
                table = line.hasPrefix("[[")
                    ? line.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) + "[]"
                    : line.trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                if table == "keys" { keysHeader = i }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let raw = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let values = raw.hasPrefix("[") ? Config.stringList(raw) : [Config.unquote(raw)].filter { !$0.isEmpty }

            if table == "" && key.hasPrefix("keys.") {
                tricky.insert(String(key.dropFirst("keys.".count)))
                values.forEach { used.insert(normalize($0)) }
            } else if table == "keys" {
                values.forEach { used.insert(normalize($0)) }
                if !isSingleLine(raw) {
                    tricky.insert(key)
                } else {
                    fieldLines[key] = (i, values, String(rawLine.dropFirst(body.count)).trimmingCharacters(in: .whitespaces))
                }
            } else if table.hasPrefix("keys.") && key == "key" {
                values.forEach { used.insert(normalize($0)) }
            }
        }

        var plan = Plan()
        var replacements: [Int: String] = [:]
        var inserts: [String] = []

        for want in wants {
            if tricky.contains(want.field) {
                plan.notes.append("\(want.field): written in a form this tool doesn't edit; add \(want.direct) by hand")
                continue
            }
            let existing = fieldLines[want.field]?.values ?? defaults[want.field] ?? []
            let dropping = existing.filter { retired.contains(normalize($0)) }
            let current = existing.filter { !retired.contains(normalize($0)) }
            dropping.forEach { used.remove(normalize($0)) }
            var adding: [String] = []
            if let prefix = want.prefix, !current.contains(where: { $0.hasPrefix("prefix+") }) {
                if used.contains(normalize(prefix)) {
                    plan.notes.append("\(want.field): \(prefix) is already used by another shortcut; skipped")
                } else {
                    adding.append(prefix)
                }
            }
            // A ⌥ shortcut doesn't count: many terminals never send it.
            if let direct = current.first(where: { !$0.hasPrefix("prefix+") && !usesOption($0) }) {
                plan.notes.append("\(want.field): already has a single-press shortcut (\(direct))")
            } else if used.contains(normalize(want.direct)) {
                plan.notes.append("\(want.field): \(want.direct) is already used by another shortcut; skipped")
            } else {
                adding.append(want.direct)
            }
            guard !adding.isEmpty || !dropping.isEmpty else { continue }
            adding.forEach { used.insert(normalize($0)) }
            if !adding.isEmpty { plan.added.append((want.field, adding)) }
            if !dropping.isEmpty { plan.removed.append((want.field, dropping)) }

            let line = "\(want.field) = \(literal(current + adding))"
            if let existing = fieldLines[want.field] {
                replacements[existing.index] = existing.comment.isEmpty ? line : line + " " + existing.comment
            } else {
                inserts.append(line)
            }
        }

        for (i, line) in replacements { lines[i] = line }
        if !inserts.isEmpty {
            let block = ["# Added by herdr-thumbwheel's setup-shortcuts action"] + inserts
            if let header = keysHeader {
                lines.insert(contentsOf: block, at: header + 1)
            } else {
                if let last = lines.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { lines.append("") }
                lines.append("[keys]")
                lines.append(contentsOf: block)
            }
        }
        plan.text = lines.joined(separator: "\n") + "\n"
        return plan
    }

    /// `herdr config check` on a given file: (passed, diagnostic lines).
    static func herdrCheck(_ path: String) -> (ok: Bool, issues: Set<String>)? {
        guard let bin = Herdr.executable() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["config", "check"]
        var env = ProcessInfo.processInfo.environment
        env["HERDR_CONFIG_PATH"] = path
        process.environment = env
        let out = Pipe()
        process.standardOutput = out
        process.standardError = out
        do { try process.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("config:") }
        return (process.terminationStatus == 0, Set(lines))
    }

    static func runHerdr(_ args: [String]) -> Bool {
        guard let bin = Herdr.executable() else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = args
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}

func runSetupShortcuts(arguments: [String]) -> Int32 {
    let dryRun = arguments.contains("--dry-run")
    let assumeYes = arguments.contains("--yes")
    let interactive = isatty(STDIN_FILENO) == 1
    // In the herdr popup, keep the result on screen until a key is pressed.
    func finish(_ code: Int32) -> Int32 {
        if interactive && !assumeYes && !dryRun {
            print("\nPress any key to close.")
            _ = readSingleKey()
        }
        return code
    }

    // Edit the real file behind a symlink (dotfiles), not the link itself.
    let configURL = HerdrKeys.configPath().resolvingSymlinksInPath()
    let original = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
    let plan = ShortcutSetup.plan(for: original)

    print("Herdr Thumbwheel · set up herdr shortcuts\n")
    print("Adds single-press shortcuts so herdr's prefix bar doesn't flash while you roll,")
    print("and workspace shortcuts so ⇧ + roll can reach your SSH machines.")
    print("Your existing shortcuts stay as they are.\n")
    print("herdr config: \(configURL.path)\n")

    for (field, keys) in plan.added {
        print("  + \(field.padding(toLength: 20, withPad: " ", startingAt: 0)) \(keys.joined(separator: ", "))")
    }
    for (field, keys) in plan.removed {
        print("  − \(field.padding(toLength: 20, withPad: " ", startingAt: 0)) \(keys.joined(separator: ", ")) "
              + "(added by an earlier version; doesn't reach herdr)")
    }
    for note in plan.notes { print("  · \(note)") }
    guard plan.changed else {
        print("\nNothing to change.")
        return finish(0)
    }
    if dryRun { return 0 }

    if !assumeYes {
        guard interactive else {
            print("\nRun with --yes to apply.")
            return 64
        }
        print("\nPress y to apply, any other key to cancel.")
        guard readSingleKey() == UInt8(ascii: "y") else {
            print("Cancelled; nothing changed.")
            return finish(1)
        }
    }

    // Check the edited copy before touching the real file.
    let dir = configURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let candidate = dir.appendingPathComponent(".config.toml.thumbwheel-\(getpid())")
    do {
        try plan.text.write(to: candidate, atomically: true, encoding: .utf8)
    } catch {
        print("Could not write \(candidate.path): \(error)")
        return finish(1)
    }
    if let after = ShortcutSetup.herdrCheck(candidate.path), !after.ok {
        let before = FileManager.default.fileExists(atPath: configURL.path)
            ? ShortcutSetup.herdrCheck(configURL.path)?.issues ?? [] : []
        let fresh = after.issues.subtracting(before)
        if !fresh.isEmpty {
            try? FileManager.default.removeItem(at: candidate)
            print("herdr rejected the change, so nothing was written:")
            fresh.sorted().forEach { print("  \($0)") }
            return finish(1)
        }
    }

    if FileManager.default.fileExists(atPath: configURL.path) {
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withYear, .withMonth, .withDay, .withTime])
            .replacingOccurrences(of: ":", with: "")
        let backup = dir.appendingPathComponent("\(configURL.lastPathComponent).bak-thumbwheel-\(stamp)")
        do {
            try FileManager.default.copyItem(at: configURL, to: backup)
            print("\nBacked up to \(backup.path)")
        } catch {
            try? FileManager.default.removeItem(at: candidate)
            print("Could not back up the config (\(error)); nothing changed.")
            return finish(1)
        }
    }
    do {
        _ = try FileManager.default.replaceItemAt(configURL, withItemAt: candidate)
    } catch {
        try? FileManager.default.removeItem(at: candidate)
        print("Could not save \(configURL.path): \(error)")
        return finish(1)
    }
    print("Saved.")
    print(ShortcutSetup.runHerdr(["server", "reload-config"])
          ? "herdr reloaded its config." : "Reload herdr's config to apply: herdr server reload-config")
    if let pid = helperPID() { kill(pid, SIGHUP) }
    return finish(0)
}

/// One byte from the terminal, without waiting for Enter.
private func readSingleKey() -> UInt8? {
    var saved = termios()
    tcgetattr(STDIN_FILENO, &saved)
    var raw = saved
    raw.c_lflag &= ~tcflag_t(ICANON | ECHO)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
    defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &saved) }
    var byte: UInt8 = 0
    return read(STDIN_FILENO, &byte, 1) == 1 ? byte : nil
}
