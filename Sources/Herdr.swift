import Foundation

/// Minimal client for herdr's local socket API.
///
/// The socket serves one newline-terminated JSON request per connection, so
/// every call opens its own connection. A local AF_UNIX round trip is well
/// under a millisecond.
struct HerdrError: Error, CustomStringConvertible {
    let description: String
}

final class Herdr {
    let socketPath: String
    var wrap: Bool

    init(socketPath: String? = nil, wrap: Bool = true) {
        if let path = socketPath {
            self.socketPath = path
        } else if let path = launchSetting(flag: "--socket", env: "HERDR_SOCKET_PATH") {
            self.socketPath = path
        } else {
            self.socketPath = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/herdr/herdr.sock").path
        }
        self.wrap = wrap
    }

    func call(_ method: String, _ params: [String: Any] = [:]) throws -> [String: Any] {
        let request: [String: Any] = ["id": "thumbwheel", "method": method, "params": params]
        var payload = try JSONSerialization.data(withJSONObject: request)
        payload.append(0x0A)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw HerdrError(description: "socket(): errno \(errno)") }
        defer { close(fd) }

        var timeout = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigpipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = Array(socketPath.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard pathBytes.count < capacity else { throw HerdrError(description: "socket path too long") }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: pathBytes)
            buf[pathBytes.count] = 0
        }
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            throw HerdrError(description: "herdr is not running (connect \(socketPath): errno \(errno))")
        }

        let sent = payload.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
        guard sent == payload.count else { throw HerdrError(description: "send failed: errno \(errno)") }

        var response = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while !response.contains(0x0A) {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            response.append(chunk, count: n)
        }
        if let newline = response.firstIndex(of: 0x0A) {
            response = response.prefix(upTo: newline)
        }
        guard !response.isEmpty,
              let message = try JSONSerialization.jsonObject(with: response) as? [String: Any]
        else {
            throw HerdrError(description: "\(method): empty or unparseable reply")
        }
        if let error = message["error"] as? [String: Any] {
            throw HerdrError(description: "\(method): \(error["message"] as? String ?? "error")")
        }
        guard let result = message["result"] as? [String: Any] else {
            throw HerdrError(description: "\(method): reply carried no result")
        }
        return result
    }

    /// Focus the previous/next tab in the focused workspace.
    /// Returns a short description of what happened, for logs.
    @discardableResult
    func stepTab(_ step: Step) throws -> String {
        let result = try call("tab.list")
        guard let tabs = result["tabs"] as? [[String: Any]] else {
            throw HerdrError(description: "tab.list: no tabs in reply")
        }
        guard let current = tabs.first(where: { $0["focused"] as? Bool == true }),
              let workspace = current["workspace_id"] as? String,
              let currentID = current["tab_id"] as? String
        else { return "no focused tab" }

        let siblings = tabs.filter { $0["workspace_id"] as? String == workspace }
        guard let index = siblings.firstIndex(where: { $0["tab_id"] as? String == currentID }),
              let target = neighbourIndex(current: index, count: siblings.count, step: step, wrap: wrap),
              let targetID = siblings[target]["tab_id"] as? String
        else { return "no neighbouring tab" }

        _ = try call("tab.focus", ["tab_id": targetID])
        return "tab \(currentID) -> \(targetID)"
    }

    /// Focus the previous/next workspace, in sidebar order.
    @discardableResult
    func stepWorkspace(_ step: Step) throws -> String {
        let result = try call("workspace.list")
        guard let workspaces = result["workspaces"] as? [[String: Any]] else {
            throw HerdrError(description: "workspace.list: no workspaces in reply")
        }
        let ids = workspaces.compactMap { $0["workspace_id"] as? String }
        guard let current = workspaces.first(where: { $0["focused"] as? Bool == true })?["workspace_id"] as? String,
              let index = ids.firstIndex(of: current),
              let target = neighbourIndex(current: index, count: ids.count, step: step, wrap: wrap)
        else { return "no neighbouring workspace" }

        _ = try call("workspace.focus", ["workspace_id": ids[target]])
        return "workspace \(current) -> \(ids[target])"
    }

    /// Focus the previous/next pane in the focused tab, in the same order
    /// herdr's own cycle_pane_next / cycle_pane_previous bindings use.
    @discardableResult
    func stepPane(_ step: Step) throws -> String {
        let result = try call("pane.layout")
        guard let layout = result["layout"] as? [String: Any],
              let panes = layout["panes"] as? [[String: Any]]
        else { throw HerdrError(description: "pane.layout: no layout in reply") }

        let ids = panes.compactMap { $0["pane_id"] as? String }
        let focused = (layout["focused_pane_id"] as? String)
            ?? panes.first(where: { $0["focused"] as? Bool == true })?["pane_id"] as? String
        guard let focusedID = focused,
              let index = ids.firstIndex(of: focusedID),
              let target = neighbourIndex(current: index, count: ids.count, step: step, wrap: wrap)
        else { return "no neighbouring pane" }

        _ = try call("pane.focus", ["pane_id": ids[target]])
        return "pane \(focusedID) -> \(ids[target])"
    }
}

// MARK: - Saved SSH machines

extension Herdr {
    /// The herdr executable: run.sh forwards herdr's own path; otherwise the
    /// usual install locations.
    static func executable() -> String? {
        if let path = launchSetting(flag: "--herdr-bin", env: "HERDR_BIN_PATH"),
           FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.local/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Labels of enabled saved SSH machines (`herdr machine list --json`),
    /// or nil when herdr could not be asked.
    static func enabledMachines() -> [String]? {
        guard let bin = executable() else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: bin)
        process.arguments = ["machine", "list", "--json"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let watchdog = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: watchdog)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return nil }
        return rows.filter { $0["enabled"] as? Bool == true }.map { $0["label"] as? String ?? "?" }
    }
}
