import AppKit
import ApplicationServices
import Foundation

// herdr-thumbwheel: roll a mouse's horizontal (thumb) wheel to switch herdr tabs,
// and hold a modifier while rolling to switch panes.

let version = "0.3.1"

// Started through `open`, the helper has no terminal; run.sh passes a log path.
if let logPath = launchSetting(flag: "--log", env: "HERDR_THUMBWHEEL_LOG") {
    freopen(logPath, "a", stdout)
    freopen(logPath, "a", stderr)
}
setvbuf(stdout, nil, _IOLBF, 0)
setvbuf(stderr, nil, _IOLBF, 0)

func log(_ message: String) {
    let stamp = ISO8601DateFormatter.string(
        from: Date(), timeZone: .current, formatOptions: [.withTime, .withColonSeparatorInTime, .withFractionalSeconds]
    )
    print("[\(stamp)] \(message)")
}

// MARK: - Reading scroll events

struct ScrollSample {
    /// Horizontal travel in points. Sign as reported by macOS.
    let horizontal: Double
    let vertical: Double
    let continuous: Bool
    let phase: Int64
    let momentum: Int64

    /// Trackpads and the Magic Mouse report gesture phases; wheels do not.
    var isGesture: Bool { phase != 0 || momentum != 0 }

    init(_ event: CGEvent) {
        continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
        horizontal = ScrollSample.travel(event, point: .scrollWheelEventPointDeltaAxis2, fixed: .scrollWheelEventFixedPtDeltaAxis2)
        vertical = ScrollSample.travel(event, point: .scrollWheelEventPointDeltaAxis1, fixed: .scrollWheelEventFixedPtDeltaAxis1)
    }

    /// Point deltas when present; otherwise fractional line deltas scaled to
    /// roughly the same units (macOS uses about 10 points per line).
    private static func travel(_ event: CGEvent, point: CGEventField, fixed: CGEventField) -> Double {
        let points = event.getDoubleValueField(point)
        if points != 0 { return points }
        return event.getDoubleValueField(fixed) * 10
    }
}

// MARK: - Daemon

final class Daemon {
    static var shared: Daemon!

    private(set) var config: Config
    private let gate: Gate
    private var stepper: Stepper
    private let herdr: Herdr
    private let work = DispatchQueue(label: "herdr-thumbwheel.navigate")
    fileprivate var tap: CFMachPort?
    fileprivate var tapSource: CFRunLoopSource?

    private var lastHorizontalAt = -Double.infinity
    private var gestureAccepted = false

    /// herdr's shortcuts and the keyboard layout, for keystroke navigation.
    /// Both are read on the main thread and refreshed periodically.
    private var herdrKeys = HerdrKeys()
    private var layout = KeyboardLayout.ansi
    private var itermOptions: HerdrKeys.OptionKeys?
    /// Enabled saved SSH machines; nil until herdr has been asked.
    private var machines: [String]?
    private var warnedUnbound: Set<String> = []

    init(config: Config) {
        self.config = config
        gate = Gate(config: config)
        stepper = Stepper(settings: config.stepper)
        herdr = Herdr(wrap: config.wrap)
    }

    func reload() {
        let (fresh, warnings) = Config.load()
        warnings.forEach { log("config: \($0)") }
        config = fresh
        gate.config = fresh
        stepper = Stepper(settings: fresh.stepper)
        herdr.wrap = fresh.wrap
        log("config reloaded from \(Config.directory().appendingPathComponent(Config.fileName).path)")
        refresh()
    }

    /// True when steps are delivered as herdr shortcuts instead of API calls.
    var usingKeys: Bool {
        switch config.navigation {
        case .api: return false
        case .keys: return true
        case .auto: return !(machines ?? []).isEmpty
        }
    }

    /// Re-reads herdr's key bindings and the keyboard layout (main thread),
    /// and asks herdr which SSH machines are saved (in the background).
    func refresh() {
        herdrKeys = HerdrKeys.load()
        layout = KeyboardLayout.current()
        itermOptions = HerdrKeys.itermOptionKeys()
        warnedUnbound = []
        DispatchQueue.global(qos: .utility).async {
            let found = Herdr.enabledMachines()
            DispatchQueue.main.async {
                let before = self.usingKeys
                let changed = found != nil && found != self.machines
                if found != nil { self.machines = found }
                if changed || self.usingKeys != before {
                    log("saved machines: \((self.machines ?? []).isEmpty ? "none" : self.machines!.joined(separator: ", ")); "
                        + "switching via \(self.usingKeys ? "herdr shortcuts" : "herdr API")")
                }
            }
        }
    }

    func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            log("event tap was disabled by macOS (\(type.rawValue)); re-enabled")
            return Unmanaged.passUnretained(event)
        }
        // Shortcuts the helper itself pressed.
        if event.getIntegerValueField(.eventSourceUserData) == HerdrKeys.eventMarker {
            return Unmanaged.passUnretained(event)
        }
        if type == .flagsChanged {
            trackModifiers(event)
            return Unmanaged.passUnretained(event)
        }
        if type == .keyDown || type == .keyUp {
            return handleKey(type: type, event: event)
        }
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }

        let sample = ScrollSample(event)
        // Fast path: vertical scrolling is never ours.
        guard sample.horizontal != 0, abs(sample.horizontal) > abs(sample.vertical) else {
            return Unmanaged.passUnretained(event)
        }
        if config.debug {
            log(String(format: "scroll h=%.2f v=%.2f continuous=%d phase=%lld momentum=%lld flags=0x%llx",
                       sample.horizontal, sample.vertical, sample.continuous ? 1 : 0,
                       sample.phase, sample.momentum, event.flags.rawValue))
        }
        if sample.isGesture && !config.includeTrackpad {
            return Unmanaged.passUnretained(event)
        }

        let now = Double(event.timestamp) / 1_000_000_000
        // Decide once per gesture so a single flick is either all ours or all
        // the terminal's, never split between the two.
        if now - lastHorizontalAt > config.stepper.idleReset {
            let verdict = gate.check(.pointer(event.location), now: now, needsFocus: usingKeys)
            gestureAccepted = verdict.accept
            if config.debug { log("gesture \(verdict.accept ? "taken" : "passed"): \(verdict.reason)") }
        }
        lastHorizontalAt = now
        guard gestureAccepted else { return Unmanaged.passUnretained(event) }

        // macOS reports a rightward thumb-wheel roll as negative horizontal travel.
        var delta = -sample.horizontal
        if config.invert { delta = -delta }

        if let step = stepper.feed(delta: delta, at: now) {
            navigate(step, level: level(eventFlags: event.flags, chord: []))
        }
        // Swallow the event: the pane under the pointer should not also scroll.
        return nil
    }

    // MARK: Tab-navigation keystrokes

    /// Logi Options+ ships a "Tab navigation" preset for the thumb wheel that
    /// types Ctrl+Tab / Ctrl+Shift+Tab instead of scrolling. Over herdr, those
    /// keystrokes become herdr tab steps. By default only keystrokes posted by
    /// Logitech's software are taken, never ones typed on a real keyboard.
    private var swallowNextTabKeyUp = false
    private var lastKeyStepAt = -Double.infinity

    /// A keystroke whose direction can't be trusted (see handleKey), waiting
    /// for the next keystroke of the same roll to say which way it went.
    private var pendingAmbiguous: (level: Level, at: Double, token: Int)?
    private var pendingToken = 0
    private var hintedAmbiguous = false
    /// How long to wait for that next keystroke. Options+ types a roll's
    /// keystrokes about 100 ms apart.
    private static let ambiguityWindow = 0.25

    private func handleKey(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        guard config.keystrokes != .off,
              event.getIntegerValueField(.keyboardEventKeycode) == 48 // kVK_Tab
        else { return pass }
        let flags = event.flags
        guard flags.contains(.maskControl), !flags.contains(.maskCommand) else { return pass }

        if type == .keyUp {
            if swallowNextTabKeyUp {
                swallowNextTabKeyUp = false
                return nil
            }
            return pass
        }

        let sourcePID = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        let source = Gate.processName(sourcePID)
        if config.keystrokes == .logitech && !source.lowercased().contains("logi") {
            if config.debug { log("ctrl+tab passed: typed on a keyboard (source \"\(source)\")") }
            return pass
        }

        let now = Double(event.timestamp) / 1_000_000_000
        let verdict = gate.check(.focusedWindow, now: now)
        // Ctrl and Shift are part of the chord Options+ types, so for those two
        // only the physical keyboard says whether the user is holding them.
        let target = level(eventFlags: flags, chord: [.maskControl, .maskShift])
        if config.debug {
            log("ctrl+tab [event: \(describe(flags)) raw 0x\(String(flags.rawValue, radix: 16)); keyboard: \(describe(physicalFlags))] from \"\(source)\" "
                + "\(verdict.accept ? "taken → \(target.rawValue)" : "passed"): \(verdict.reason)")
        }
        guard verdict.accept else { return pass }

        swallowNextTabKeyUp = true

        // Options+ adds the modifiers you hold to the first keystroke it types
        // after you press one. With ⇧ held, a right roll (Ctrl+Tab) then
        // arrives as Ctrl+Shift+Tab: exactly a left roll. The tell is the
        // physical key's side bit, which Options+'s own ⇧ never carries. Such
        // a keystroke says nothing about direction, so wait for the roll's
        // next keystroke (which is clean) and go by that; if none comes,
        // don't move rather than guess.
        let shiftSideBits: UInt64 = 0x02 | 0x04 // NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK
        let ambiguous = flags.contains(.maskShift) && physicalFlags.contains(.maskShift)
            && flags.rawValue & shiftSideBits != 0
        if let pending = pendingAmbiguous {
            pendingAmbiguous = nil
            if !ambiguous && now - pending.at < Daemon.ambiguityWindow {
                lastKeyStepAt = now
                let step: Step = flags.contains(.maskShift) ? .previous : .next
                if config.debug { log("ctrl+tab: direction taken from the roll's next keystroke") }
                navigate(step, level: pending.level, afterSyntheticModifiers: true)
                return nil
            }
        }
        if ambiguous {
            if now - lastKeyStepAt < config.stepper.cooldown { return nil }
            pendingToken += 1
            let token = pendingToken
            pendingAmbiguous = (target, now, token)
            DispatchQueue.main.asyncAfter(deadline: .now() + Daemon.ambiguityWindow) { [weak self] in
                guard let self, let pending = self.pendingAmbiguous, pending.token == token else { return }
                self.pendingAmbiguous = nil
                if !self.hintedAmbiguous || self.config.debug {
                    self.hintedAmbiguous = true
                    log("a roll made just after pressing ⇧ was ignored: Logi Options+ 'Tab navigation' types the same "
                        + "keystroke for both directions then. Hold ⇧ a moment before rolling, roll a little further, "
                        + "set iTerm2's thumb wheel to 'Horizontal scroll' in Options+, or pick ⌃ for workspaces.")
                }
            }
            return nil
        }

        // Options+ often types 2-3 keystrokes per roll in a burst ~100 ms apart.
        // Swallow the rest of a burst so one roll moves one step.
        if now - lastKeyStepAt < config.stepper.cooldown {
            if config.debug { log("ctrl+tab swallowed: within cooldown") }
            return nil
        }
        lastKeyStepAt = now

        let step: Step = flags.contains(.maskShift) ? .previous : .next
        navigate(step, level: target, afterSyntheticModifiers: true)
        return nil
    }

    /// `afterSyntheticModifiers`: the step came from a keystroke Logi Options+
    /// typed. Its Ctrl/Shift are still down for a few milliseconds, so wait for
    /// Options+ to let go before pressing herdr's shortcut.
    private func navigate(_ step: Step, level: Level, afterSyntheticModifiers: Bool = false) {
        let name = "\(step == .next ? "next" : "previous") \(level.rawValue)"
        if usingKeys {
            let app = NSWorkspace.shared.frontmostApplication
            let option = HerdrKeys.optionKeys(forTerminal: app?.bundleIdentifier, iterm: itermOptions)
            if let pid = app?.processIdentifier,
               let binding = herdrKeys.binding(level, step, layout: layout, allowOption: option.sendsAlt) {
                let press = { [config] in
                    HerdrKeys.press(binding, to: pid, rightOption: option.right)
                    if config.debug { log("\(name): pressed \(binding.label)") }
                }
                if afterSyntheticModifiers { whenSyntheticModifiersReleased(press) } else { press() }
                return
            }
            // Typically next_workspace / previous_workspace, unbound by default.
            if !warnedUnbound.contains(name) {
                warnedUnbound.insert(name)
                let field = HerdrKeys.fieldName(level, step)
                log("\(name): herdr has no usable `\(field)` shortcut, so this step uses the API and stays on this "
                    + "machine. Run: herdr plugin action invoke herdr-thumbwheel.setup-shortcuts")
            }
        }
        work.async { [herdr, config] in
            do {
                let outcome: String
                switch level {
                case .tab: outcome = try herdr.stepTab(step)
                case .pane: outcome = try herdr.stepPane(step)
                case .workspace: outcome = try herdr.stepWorkspace(step)
                }
                if config.debug { log("\(step == .next ? "next" : "previous") \(level.rawValue): \(outcome)") }
            } catch {
                log("herdr call failed: \(error)")
            }
        }
    }

    /// Runs `action` on the main thread once no modifier is down other than
    /// the ones held on a physical keyboard (at most ~300 ms).
    private func whenSyntheticModifiersReleased(_ action: @escaping () -> Void) {
        let start = Date()
        func attempt() {
            let down = CGEventSource.flagsState(.hidSystemState).intersection(Daemon.modifierMask)
            if down.subtracting(physicalFlags).isEmpty || Date().timeIntervalSince(start) > 0.3 {
                action()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01, execute: attempt)
            }
        }
        attempt()
    }

    // MARK: Modifiers

    /// Modifier keys currently held on a physical keyboard, tracked from
    /// hardware flagsChanged events. Logi Options+ attaches a held modifier
    /// only to the first keystroke it synthesizes and adds its own Ctrl and
    /// Shift to the ones it types, so neither the event's flags nor the
    /// combined session state reliably say what the user's fingers are doing.
    private var physicalFlags: CGEventFlags = []
    private static let modifierMask: CGEventFlags = [.maskShift, .maskAlternate, .maskControl, .maskCommand]

    fileprivate func trackModifiers(_ event: CGEvent) {
        // Events from real hardware carry no posting process.
        let source = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventSourceUnixProcessID))
        if config.debug {
            log(String(format: "modifiers [%@] keycode %lld raw 0x%llx from \"%@\"",
                       describe(event.flags), event.getIntegerValueField(.keyboardEventKeycode),
                       event.flags.rawValue, source == 0 ? "keyboard" : Gate.processName(source)))
        }
        guard source == 0 else { return }
        physicalFlags = event.flags.intersection(Daemon.modifierMask)
    }

    /// Which level a step should move: workspace beats pane beats tab.
    /// `chord` lists modifiers that are part of the triggering keystroke itself,
    /// which only count when held on the physical keyboard.
    private func level(eventFlags: CGEventFlags, chord: CGEventFlags) -> Level {
        func held(_ modifier: Modifier) -> Bool {
            guard let flag = modifier.flag else { return false }
            if physicalFlags.contains(flag) { return true }
            return !chord.contains(flag) && eventFlags.contains(flag)
        }
        if held(config.workspaceModifier) { return .workspace }
        if held(config.paneModifier) { return .pane }
        return .tab
    }

    private func describe(_ flags: CGEventFlags) -> String {
        let names = [(CGEventFlags.maskShift, "shift"), (.maskAlternate, "option"),
                     (.maskControl, "control"), (.maskCommand, "command")]
            .filter { flags.contains($0.0) }.map(\.1)
        return names.isEmpty ? "none" : names.joined(separator: "+")
    }
}

enum Level: String {
    case tab, pane, workspace
}

let tapCallback: CGEventTapCallBack = { _, type, event, _ in
    Daemon.shared.handle(type: type, event: event)
}

// MARK: - Single instance

func stateDirectory() -> URL {
    if let dir = launchSetting(flag: "--state-dir", env: "HERDR_PLUGIN_STATE_DIR") {
        return URL(fileURLWithPath: dir, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".local/state/herdr-thumbwheel", isDirectory: true)
}

/// Holds an exclusive lock for the life of the process so a second copy exits.
func acquireSingleInstanceLock() -> Bool {
    let dir = stateDirectory()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent("daemon.pid").path
    let fd = open(path, O_RDWR | O_CREAT, 0o644)
    guard fd >= 0 else { return true }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
        close(fd)
        return false
    }
    ftruncate(fd, 0)
    let pid = "\(getpid())\n"
    _ = pid.withCString { write(fd, $0, strlen($0)) }
    // Intentionally leak fd: the lock lives until the process exits.
    return true
}

// MARK: - Modes

func runDaemon() -> Int32 {
    guard acquireSingleInstanceLock() else {
        log("another herdr-thumbwheel is already running; exiting")
        return 0
    }
    let (config, warnings) = Config.load()
    warnings.forEach { log("config: \($0)") }
    Daemon.shared = Daemon(config: config)
    Daemon.shared.refresh()
    // Picks up machines added or removed, and edits to herdr's key bindings.
    Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in Daemon.shared.refresh() }

    signal(SIGTERM, SIG_IGN)
    let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    term.setEventHandler {
        removeTap()
        log("stopping")
        exit(0)
    }
    term.resume()

    signal(SIGHUP, SIG_IGN)
    let hup = DispatchSource.makeSignalSource(signal: SIGHUP, queue: .main)
    hup.setEventHandler { Daemon.shared.reload() }
    hup.resume()

    if AXIsProcessTrusted() {
        installTap()
    } else {
        // Ask once, then wait: the tap is installed as soon as the user flips
        // the switch, with no restart needed.
        let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
        waitForPermission()
    }
    CFRunLoopRun()
    return 0
}

func waitForPermission() {
    writeStatus("waiting-for-accessibility")
    log("""
        waiting for permission. Open System Settings → Privacy & Security → Device Control and \
        Data Access (called Accessibility before macOS 27) and turn on "HerdrThumbwheel". \
        Shortcut: open "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        """)
    Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { timer in
        guard AXIsProcessTrusted() else { return }
        timer.invalidate()
        installTap()
    }
}

/// If the permission is revoked while an active event tap is installed
/// (switched off in System Settings, or `tccutil reset`), macOS stops
/// delivering keyboard and mouse input to every app until the tap goes away.
/// So check every second and remove the tap the moment permission is gone.
func watchPermission() {
    Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { timer in
        guard !AXIsProcessTrusted() else { return }
        timer.invalidate()
        removeTap()
        log("permission was removed; event tap released")
        waitForPermission()
    }
}

func removeTap() {
    let daemon = Daemon.shared!
    if let tap = daemon.tap {
        CGEvent.tapEnable(tap: tap, enable: false)
        CFMachPortInvalidate(tap)
    }
    if let source = daemon.tapSource {
        CFRunLoopRemoveSource(CFRunLoopGetCurrent(), source, .commonModes)
    }
    daemon.tap = nil
    daemon.tapSource = nil
}

func installTap() {
    let config = Daemon.shared.config
    let mask = (CGEventMask(1) << CGEventType.scrollWheel.rawValue)
        | (CGEventMask(1) << CGEventType.keyDown.rawValue)
        | (CGEventMask(1) << CGEventType.keyUp.rawValue)
        | (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap,
        place: .headInsertEventTap,
        options: .defaultTap,
        eventsOfInterest: mask,
        callback: tapCallback,
        userInfo: nil
    ) else {
        writeStatus("tap-failed")
        log("could not create the event tap even though Accessibility is granted; try the restart action")
        exit(2)
    }
    Daemon.shared.tap = tap
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    Daemon.shared.tapSource = source
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    watchPermission()
    writeStatus("active")
    log("herdr-thumbwheel \(version) active (pid \(getpid())); "
        + "panes: \(config.paneModifier.rawValue), workspaces: \(config.workspaceModifier.rawValue), "
        + "threshold: \(config.stepper.threshold), navigation: \(config.navigation.rawValue)")
}

/// One word describing the helper's state, for `check` to report.
func writeStatus(_ state: String) {
    let url = stateDirectory().appendingPathComponent("status")
    try? "\(state)\n".write(to: url, atomically: true, encoding: .utf8)
}

/// Prints every scroll event for a few seconds without changing anything.
/// Used to see what a particular mouse actually sends.
func runProbe(seconds: Double) -> Int32 {
    print("Probing scroll events for \(Int(seconds))s. Roll the thumb wheel, scroll normally, swipe the trackpad…")
    print("trusted=\(AXIsProcessTrusted())")
    print("time      h(pt)    v(pt)   cont phase mom  flags      under-pointer")
    let start = Date()
    let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
    let callback: CGEventTapCallBack = { _, type, event, _ in
        guard type == .scrollWheel else { return Unmanaged.passUnretained(event) }
        let s = ScrollSample(event)
        let pid = Gate.windowOwnerPID(at: event.location)
        let bundle = pid.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier } ?? "?"
        let line = String(
            format: "%8.3f %8.2f %8.2f %4d %5lld %4lld  0x%08llx %@",
            Double(event.timestamp) / 1e9, s.horizontal, s.vertical, s.continuous ? 1 : 0,
            s.phase, s.momentum, event.flags.rawValue, bundle
        )
        print(line)
        return Unmanaged.passUnretained(event)
    }
    guard let tap = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
        eventsOfInterest: mask, callback: callback, userInfo: nil
    ) else {
        print("could not create a listen-only event tap")
        return 2
    }
    let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
    CGEvent.tapEnable(tap: tap, enable: true)
    while Date().timeIntervalSince(start) < seconds {
        CFRunLoopRunInMode(.defaultMode, 0.25, false)
    }
    return 0
}

/// Read-only health check: config, permission, herdr reachability.
func runCheck() -> Int32 {
    let (config, warnings) = Config.load()
    print("herdr-thumbwheel \(version)")
    print("config file:      \(Config.directory().appendingPathComponent(Config.fileName).path)")
    warnings.forEach { print("config warning:   \($0)") }
    let status = (try? String(contentsOf: stateDirectory().appendingPathComponent("status"), encoding: .utf8))?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? "never started"
    print("helper state:     \(status)")
    print("pane modifier:    \(config.paneModifier.rawValue)")
    print("space modifier:   \(config.workspaceModifier.rawValue)")
    print("threshold:        \(config.stepper.threshold) pt, cooldown \(Int(config.stepper.cooldown * 1000)) ms")
    print("herdr client:     \(Gate.findHerdrClient() ? "running" : "not found")")
    let machines = Herdr.enabledMachines()
    let machineText = machines.map { $0.isEmpty ? "none" : $0.joined(separator: ", ") } ?? "unknown (herdr not found)"
    print("ssh machines:     \(machineText)")
    let keysMode = config.navigation == .keys || (config.navigation == .auto && !(machines ?? []).isEmpty)
    print("switching via:    \(keysMode ? "herdr shortcuts" : "herdr API") (navigation = \(config.navigation.rawValue))")
    if keysMode {
        let keys = HerdrKeys.load()
        let layout = KeyboardLayout.current()
        let iterm = HerdrKeys.itermOptionKeys()
        // The terminal in front; if none is, iTerm2 when it is running.
        var terminal = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if !config.hosts.contains(terminal ?? ""),
           !NSRunningApplication.runningApplications(withBundleIdentifier: "com.googlecode.iterm2").isEmpty {
            terminal = "com.googlecode.iterm2"
        }
        let option = HerdrKeys.optionKeys(forTerminal: terminal, iterm: iterm)
        if !option.sendsAlt {
            print("  (iTerm2's Option keys are set to Normal, so shortcuts with ⌥ are skipped)")
        }
        for level in [Level.tab, .pane, .workspace] {
            let shown = [Step.previous, .next].map { step -> String in
                keys.binding(level, step, layout: layout, allowOption: option.sendsAlt)?.label
                    ?? "unbound → API, this machine only (run the setup-shortcuts action)"
            }
            print("  \(level.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0)) \(shown.joined(separator: "  /  "))")
        }
    }
    let herdr = Herdr(wrap: config.wrap)
    print("herdr socket:     \(herdr.socketPath)")
    var healthy = true
    do {
        let tabs = (try herdr.call("tab.list")["tabs"] as? [[String: Any]]) ?? []
        let focused = tabs.first { $0["focused"] as? Bool == true }
        let workspace = focused?["workspace_id"] as? String ?? "?"
        let inWorkspace = tabs.filter { $0["workspace_id"] as? String == workspace }.count
        print("herdr tabs:       \(tabs.count) total, \(inWorkspace) in focused workspace \(workspace)")
        let layout = try herdr.call("pane.layout")["layout"] as? [String: Any]
        let panes = (layout?["panes"] as? [[String: Any]])?.count ?? 0
        print("herdr panes:      \(panes) in focused tab")
    } catch {
        healthy = false
        print("herdr:            \(error)")
    }
    return healthy ? 0 : 1
}

func runSelfTest() -> Int32 {
    var failures = 0
    func expect(_ condition: Bool, _ name: String) {
        if condition { print("ok   \(name)") } else { print("FAIL \(name)"); failures += 1 }
    }

    var s = Stepper(settings: StepperSettings(threshold: 20, cooldown: 0.2, idleReset: 0.25))
    expect(s.feed(delta: 5, at: 0.00) == nil, "small delta does not step")
    expect(s.feed(delta: 5, at: 0.01) == nil, "accumulates below threshold")
    expect(s.feed(delta: 12, at: 0.02) == .next, "crossing threshold steps forward")
    expect(s.feed(delta: 40, at: 0.05) == nil, "cooldown swallows the rest of the burst")
    expect(s.feed(delta: 25, at: 0.30) == .next, "rolling on past the cooldown steps again")

    s = Stepper(settings: StepperSettings(threshold: 20, cooldown: 0.2, idleReset: 0.25))
    expect(s.feed(delta: 15, at: 0.0) == nil, "partial travel forward")
    expect(s.feed(delta: -15, at: 0.01) == nil, "reversal discards old travel")
    expect(s.feed(delta: -6, at: 0.02) == .previous, "reversed travel steps backwards")

    s = Stepper(settings: StepperSettings(threshold: 20, cooldown: 0.2, idleReset: 0.25))
    expect(s.feed(delta: 15, at: 0.0) == nil, "travel before a pause")
    expect(s.feed(delta: 10, at: 1.0) == nil, "a pause resets accumulated travel")

    s = Stepper(settings: StepperSettings(threshold: 10, cooldown: 0, idleReset: 0.25, onePerGesture: true))
    expect(s.feed(delta: 10, at: 0.0) == .next, "flick mode: first step fires")
    expect(s.feed(delta: 50, at: 0.1) == nil, "flick mode: one step per gesture")
    expect(s.feed(delta: 10, at: 0.5) == .next, "flick mode: next gesture fires again")

    expect(neighbourIndex(current: 0, count: 3, step: .previous, wrap: true) == 2, "wrap backwards")
    expect(neighbourIndex(current: 2, count: 3, step: .next, wrap: true) == 0, "wrap forwards")
    expect(neighbourIndex(current: 2, count: 3, step: .next, wrap: false) == nil, "no wrap at the end")
    expect(neighbourIndex(current: 0, count: 1, step: .next, wrap: true) == nil, "single item goes nowhere")

    let (config, warnings) = Config.parse("""
        # comment
        threshold = 35
        cooldown_ms = 120
        pane_modifier = "control"
        invert = true
        extra_hosts = ["com.example.term"]
        title_contains = "herdr # not a comment"
        bogus = 1
        """)
    expect(config.stepper.threshold == 35, "config: threshold")
    expect(abs(config.stepper.cooldown - 0.12) < 1e-9, "config: cooldown_ms")
    expect(config.paneModifier == .control, "config: pane_modifier")
    expect(config.invert, "config: invert")
    expect(config.hosts.contains("com.example.term") && config.hosts.contains("com.googlecode.iterm2"), "config: extra_hosts")
    expect(config.titleContains == "herdr # not a comment", "config: quoted # kept")
    expect(warnings == ["unknown key bogus"], "config: unknown keys warned")
    expect(config.workspaceModifier == .shift, "config: workspace_modifier defaults to shift")

    let (clash, clashWarnings) = Config.parse("pane_modifier = \"shift\"")
    expect(clash.workspaceModifier == .none && clashWarnings.count == 1, "config: clashing modifiers disable workspaces")
    let (custom, _) = Config.parse("workspace_modifier = \"command\"\npane_modifier = \"none\"")
    expect(custom.workspaceModifier == .command && custom.paneModifier == .none, "config: custom modifiers")

    // Config.write edits in place: keeps comments and unrelated keys.
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("thumbwheel-test-\(getpid())")
    try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    setenv("HERDR_PLUGIN_CONFIG_DIR", tmp.path, 1)
    let file = tmp.appendingPathComponent(Config.fileName)
    try? "# keep me\ndebug = true\ncooldown_ms = 100 # old\n# cooldown_ms = 5\n".write(to: file, atomically: true, encoding: .utf8)
    try? Config.write([("cooldown_ms", "300"), ("pane_modifier", "\"command\"")])
    let written = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    expect(written == "# keep me\ndebug = true\ncooldown_ms = 300\n# cooldown_ms = 5\npane_modifier = \"command\"\n",
           "config write: replaces in place, keeps comments, appends new keys")
    let (reread, rereadWarnings) = Config.load()
    expect(reread.stepper.cooldown == 0.3 && reread.paneModifier == .command && reread.debug && rereadWarnings.isEmpty,
           "config write: result parses back")
    try? FileManager.default.removeItem(at: tmp)
    unsetenv("HERDR_PLUGIN_CONFIG_DIR")

    // herdr shortcuts, resolved on a US layout.
    let ansi = KeyboardLayout.ansi
    let defaults = HerdrKeys()
    expect(defaults.binding(.tab, .next, layout: ansi)
           == KeyBinding(chords: [KeyChord(keyCode: 11, flags: .maskControl), KeyChord(keyCode: 45, flags: [])],
                         label: "ctrl+b, n"),
           "keys: default next tab is ctrl+b, n")
    expect(defaults.binding(.pane, .previous, layout: ansi)?.chords.last == KeyChord(keyCode: 48, flags: .maskShift),
           "keys: previous pane is prefix, shift+tab")
    expect(defaults.binding(.workspace, .next, layout: ansi) == nil, "keys: workspaces unbound by default")
    let withAlt = HerdrKeys.parse("[keys]\nprefix = \"ctrl+a\"\nnext_tab = [\"prefix+n\", \"ctrl+alt+]\"]")
    expect(withAlt.binding(.tab, .next, layout: ansi)?.label == "ctrl+alt+]"
           && withAlt.binding(.tab, .next, layout: ansi, allowOption: false)?.label == "ctrl+a, n",
           "keys: ⌥ shortcuts skipped when the terminal sends no Alt")
    let customKeys = HerdrKeys.parse("""
        prefix = "ctrl+a"   # top-level keys are not [keys]
        [keys]
        prefix = "ctrl+a"
        next_tab = ["alt+right", "prefix+n"]
        next_workspace = "prefix+]"
        previous_workspace = "f13"
        [[keys.command]]
        key = "prefix+t"
        """)
    expect(customKeys.binding(.tab, .next, layout: ansi)?.chords == [KeyChord(keyCode: 124, flags: .maskAlternate)],
           "keys: direct shortcut from a list")
    expect(HerdrKeys.parse("[keys]\nnext_tab = [\"prefix+n\", \"ctrl+alt+shift+f2\"]").binding(.tab, .next, layout: ansi)?.chords
           == [KeyChord(keyCode: 120, flags: [.maskControl, .maskAlternate, .maskShift])],
           "keys: a direct shortcut wins over a prefix one")
    expect(customKeys.binding(.workspace, .next, layout: ansi)?.chords
           == [KeyChord(keyCode: 0, flags: .maskControl), KeyChord(keyCode: 30, flags: [])],
           "keys: custom prefix and next_workspace")
    expect(customKeys.binding(.workspace, .previous, layout: ansi)?.chords == [KeyChord(keyCode: 105, flags: [])],
           "keys: function key")
    expect(HerdrKeys.chord("prefix+N", layout: ansi) == nil && HerdrKeys.chord("N", layout: ansi)
           == KeyChord(keyCode: 45, flags: .maskShift), "keys: uppercase adds shift")
    expect(HerdrKeys.chord("ctrl+percent", layout: ansi) == KeyChord(keyCode: 23, flags: [.maskControl, .maskShift]),
           "keys: named punctuation needing shift")
    expect(HerdrKeys.chord("ctrl++", layout: ansi) == KeyChord(keyCode: 24, flags: [.maskControl, .maskShift]),
           "keys: literal plus")
    expect(Config.parse("navigation = \"keys\"").0.navigation == .keys && Config().navigation == .auto,
           "config: navigation")

    // Posted shortcuts keep the fn / numeric-pad markers of F-keys and arrows.
    let src = CGEventSource(stateID: .privateState)
    let f2 = CGEvent(keyboardEventSource: src, virtualKey: 120, keyDown: true)!
    let f2Flags = HerdrKeys.eventFlags(created: f2.flags, chord: [.maskControl, .maskAlternate, .maskShift])
    expect(f2Flags.contains(.maskSecondaryFn) && f2Flags.contains([.maskControl, .maskAlternate, .maskShift]),
           "keys: F-keys keep the fn flag")
    let n = CGEvent(keyboardEventSource: src, virtualKey: 45, keyDown: true)!
    expect(HerdrKeys.eventFlags(created: n.flags.union(.maskShift), chord: []).intersection([.maskShift, .maskSecondaryFn]).isEmpty,
           "keys: letters get exactly the shortcut's modifiers")
    expect(f2Flags.rawValue & 0x20 != 0 && f2Flags.rawValue & 0x01 != 0 && f2Flags.rawValue & 0x02 != 0,
           "keys: modifiers say which side, like a real key press")
    expect(HerdrKeys.eventFlags(created: n.flags, chord: .maskAlternate, rightOption: true).rawValue & 0x60 == 0x40,
           "keys: right option when that is the one iTerm2 treats as Meta")

    // setup-shortcuts: edits herdr's config without losing anything.
    let fresh = ShortcutSetup.plan(for: "")
    expect(fresh.added.count == 6 && fresh.text.hasPrefix("[keys]\n")
           && fresh.text.contains("next_tab = [\"prefix+n\", \"ctrl+f2\"]")
           && fresh.text.contains("next_workspace = [\"prefix+]\", \"ctrl+f6\"]"),
           "setup: empty config gets a [keys] table")
    let existing = """
        theme = "dark"

        [keys]
        prefix = "ctrl+a"  # my prefix
        next_tab = "prefix+n" # keep comment
        previous_tab = ["prefix+p", "ctrl+left"]
        cycle_pane_previous = ["prefix+shift+tab", "ctrl+alt+shift+f3"]
        cycle_pane_next = [
          "prefix+tab",
        ]

        [[keys.command]]
        key = "ctrl+f5"
        command = "echo"
        """
    let edited = ShortcutSetup.plan(for: existing)
    let editedKeys = HerdrKeys.parse(edited.text)
    expect(edited.text.contains("next_tab = [\"prefix+n\", \"ctrl+f2\"] # keep comment"),
           "setup: extends a binding in place, keeps its comment")
    expect(!edited.added.contains { $0.field == "previous_tab" }, "setup: leaves an action with a direct shortcut alone")
    expect(!edited.added.contains { $0.field == "cycle_pane_next" }, "setup: skips multi-line values")
    expect(editedKeys.previousWorkspace == ["prefix+["], "setup: skips a shortcut already used elsewhere")
    expect(editedKeys.nextWorkspace == ["prefix+]", "ctrl+f6"] && editedKeys.prefix == "ctrl+a"
           && edited.text.hasPrefix("theme = \"dark\"\n\n[keys]\n# Added by"),
           "setup: inserts missing fields under the existing [keys]")
    expect(editedKeys.previousPane == ["prefix+shift+tab", "ctrl+f3"] && edited.removed.count == 1,
           "setup: replaces shortcuts an earlier version added")
    expect(ShortcutSetup.plan(for: edited.text).added.isEmpty, "setup: running twice adds nothing")
    let userAlt = ShortcutSetup.plan(for: "[keys]\nnext_tab = [\"prefix+n\", \"ctrl+alt+]\"]\n")
    expect(HerdrKeys.parse(userAlt.text).nextTab == ["prefix+n", "ctrl+alt+]", "ctrl+f2"],
           "setup: keeps the user's own ⌥ shortcut, adds one that works")
    expect(ShortcutSetup.normalize("Option+Control+F1") == "alt+ctrl+f1", "setup: normalizes modifier aliases")

    print(failures == 0 ? "all tests passed" : "\(failures) test(s) failed")
    return failures == 0 ? 0 : 1
}

// MARK: - Entry point

let arguments = Array(CommandLine.arguments.dropFirst())
let usage = """
    herdr-thumbwheel \(version): switch herdr tabs with your mouse's horizontal wheel.

    usage:
      herdr-thumbwheel run            run the daemon (the plugin starts this for you)
      herdr-thumbwheel check          show config, permission and herdr status
      herdr-thumbwheel settings       interactive settings screen (herdr opens it as a popup)
      herdr-thumbwheel setup-shortcuts [--dry-run|--yes]
                                      add recommended shortcuts to herdr's config
      herdr-thumbwheel probe [secs]   print raw scroll events (default 20s)
      herdr-thumbwheel self-test      run the built-in tests
      herdr-thumbwheel version
    """

switch arguments.first {
case "run": exit(runDaemon())
case "check": exit(runCheck())
case "settings": exit(runSettings())
case "setup-shortcuts": exit(runSetupShortcuts(arguments: Array(arguments.dropFirst())))
case "probe": exit(runProbe(seconds: arguments.dropFirst().first.flatMap(Double.init) ?? 20))
case "self-test": exit(runSelfTest())
case "version", "--version", "-V": print(version)
default:
    print(usage)
    exit(arguments.isEmpty || arguments.first == "help" || arguments.first == "--help" ? 0 : 64)
}
