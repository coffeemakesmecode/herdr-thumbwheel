import AppKit
import ApplicationServices
import Darwin

/// Decides whether a horizontal scroll at a given screen point is aimed at herdr.
///
/// macOS delivers scroll events to the window under the pointer, not to the
/// focused window, so the gate looks at what is under the pointer too. That
/// keeps the thumb wheel working normally in every other app, and matches
/// where the scroll would have landed anyway.
final class Gate {
    var config: Config

    private var herdrClientCache: (checkedAt: Double, running: Bool) = (-.infinity, false)

    init(config: Config) {
        self.config = config
    }

    struct Verdict {
        let accept: Bool
        let reason: String
    }

    /// Scroll events go to the window under the pointer; keystrokes go to the
    /// focused window. Each is checked where it would actually land.
    enum Target {
        case pointer(CGPoint)
        case focusedWindow
    }

    /// `needsFocus`: the step will be delivered as keystrokes, which go to the
    /// focused window, so a scroll only counts over that window.
    func check(_ target: Target, now: Double, needsFocus: Bool = false) -> Verdict {
        let pid: pid_t?
        switch target {
        case .pointer(let point):
            pid = Gate.windowOwnerPID(at: point) ?? NSWorkspace.shared.frontmostApplication?.processIdentifier
        case .focusedWindow:
            pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        guard let pid else { return Verdict(accept: false, reason: "no target window") }

        let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "pid \(pid)"
        guard config.hosts.contains(bundle) else {
            return Verdict(accept: false, reason: "\(bundle) is not a configured terminal")
        }

        if config.requireHerdrClient && !herdrClientRunning(now: now) {
            return Verdict(accept: false, reason: "no herdr client is running")
        }

        if needsFocus, case .pointer(let point) = target, !Gate.isFocusedWindow(at: point, pid: pid) {
            return Verdict(accept: false, reason: "the herdr window under the pointer is not focused; click it first")
        }

        if !config.titleContains.isEmpty {
            let title: String
            switch target {
            case .pointer(let point): title = Gate.windowTitle(at: point) ?? ""
            case .focusedWindow: title = Gate.focusedWindowTitle(of: pid) ?? ""
            }
            guard title.localizedCaseInsensitiveContains(config.titleContains) else {
                return Verdict(accept: false, reason: "window title \"\(title)\" lacks \"\(config.titleContains)\"")
            }
        }
        return Verdict(accept: true, reason: bundle)
    }

    static func focusedWindowTitle(of pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        var windowRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowRef) == .success,
              let w = windowRef, CFGetTypeID(w) == AXUIElementGetTypeID()
        else { return nil }
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w as! AXUIElement, kAXTitleAttribute as CFString, &titleRef) == .success
        else { return nil }
        return titleRef as? String
    }

    /// Short name of the process that posted a synthetic event, e.g.
    /// "logioptionsplus_agent". Empty for events from physical hardware.
    static func processName(_ pid: pid_t) -> String {
        guard pid > 0 else { return "" }
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return "" }
        return String(cString: name)
    }

    // MARK: - Window under the pointer

    /// Owner of the frontmost normal window containing `point`.
    /// Window bounds and owner PIDs do not need Screen Recording permission.
    static func windowOwnerPID(at point: CGPoint) -> pid_t? {
        guard let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return nil }

        let ownPID = getpid()
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.contains(point),
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  pid != ownPID
            else { continue }
            if let alpha = window[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            return pid
        }
        return nil
    }

    /// Is the window under `point` the frontmost window of `pid`, with `pid`
    /// the active app? Keystrokes posted now would land in that window.
    static func isFocusedWindow(at point: CGPoint, pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]]
        else { return false }
        let ownPID = getpid()
        var underPointer: Int?
        var frontOfApp: Int?
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let owner = window[kCGWindowOwnerPID as String] as? pid_t, owner != ownPID,
                  let number = window[kCGWindowNumber as String] as? Int
            else { continue }
            if let alpha = window[kCGWindowAlpha as String] as? Double, alpha <= 0 { continue }
            if frontOfApp == nil && owner == pid { frontOfApp = number }
            if underPointer == nil,
               let boundsDict = window[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: boundsDict), bounds.contains(point) {
                underPointer = number
            }
            if frontOfApp != nil && underPointer != nil { break }
        }
        return underPointer != nil && underPointer == frontOfApp
    }

    /// Title of the window under `point`, via Accessibility. Nil without permission.
    static func windowTitle(at point: CGPoint) -> String? {
        let system = AXUIElementCreateSystemWide()
        var element: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
              let hit = element
        else { return nil }

        var windowRef: CFTypeRef?
        let window: AXUIElement
        if AXUIElementCopyAttributeValue(hit, kAXWindowAttribute as CFString, &windowRef) == .success,
           let w = windowRef, CFGetTypeID(w) == AXUIElementGetTypeID() {
            window = w as! AXUIElement
        } else {
            window = hit
        }
        var titleRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &titleRef) == .success else {
            return nil
        }
        return titleRef as? String
    }

    // MARK: - herdr client detection

    /// Is any interactive herdr client (not `herdr server`) running?
    /// Cached for two seconds; the check walks the process table.
    func herdrClientRunning(now: Double) -> Bool {
        if now - herdrClientCache.checkedAt < 2 { return herdrClientCache.running }
        let running = Gate.findHerdrClient()
        herdrClientCache = (now, running)
        return running
    }

    static func findHerdrClient() -> Bool {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let filled = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard filled > 0 else { return false }

        var name = [CChar](repeating: 0, count: 256)  // proc_name needs room for the 2*MAXCOMLEN name
        for pid in pids.prefix(Int(filled)) where pid > 0 {
            guard proc_name(pid, &name, UInt32(name.count)) > 0,
                  String(cString: name) == "herdr"
            else { continue }
            let args = arguments(of: pid)
            // `herdr server` is the headless server; every other invocation
            // that stays alive is an attached UI client.
            if args.count >= 2 && args[1] == "server" { continue }
            return true
        }
        return false
    }

    /// argv of another process via KERN_PROCARGS2.
    static func arguments(of pid: pid_t) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return [] }

        let argc = buffer.withUnsafeBytes { $0.load(as: Int32.self) }
        var index = MemoryLayout<Int32>.size
        // Skip the executable path and the NUL padding after it.
        while index < size && buffer[index] != 0 { index += 1 }
        while index < size && buffer[index] == 0 { index += 1 }

        var args: [String] = []
        var start = index
        while index < size && args.count < Int(argc) {
            if buffer[index] == 0 {
                args.append(String(decoding: buffer[start..<index], as: UTF8.self))
                start = index + 1
            }
            index += 1
        }
        return args
    }
}
