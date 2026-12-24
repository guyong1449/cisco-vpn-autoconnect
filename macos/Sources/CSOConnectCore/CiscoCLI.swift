import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var canceled = false
    private var bannerDecision: Bool?
    public init() {}
    public func cancel() { lock.lock(); canceled = true; lock.unlock() }
    public func decideBanner(accept: Bool) { lock.lock(); bannerDecision = accept; lock.unlock() }
    func takeBannerDecision() -> Bool? {
        lock.lock(); defer { lock.unlock() }
        let result = bannerDecision; bannerDecision = nil; return result
    }
    public var isCanceled: Bool { lock.lock(); defer { lock.unlock() }; return canceled }
}

private final class OutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()
    private var closed = false
    func append(_ data: Data) { lock.lock(); defer { lock.unlock() }; bytes.append(data) }
    func close() { lock.lock(); defer { lock.unlock() }; closed = true }
    func take() -> (Data, Bool) {
        lock.lock()
        defer { lock.unlock() }
        let result = bytes
        bytes.removeAll(keepingCapacity: false)
        return (result, closed)
    }
}

private final class Session {
    let process = Process()
    let input = Pipe()
    let output = Pipe()
    let buffer = OutputBuffer()
    private var stopped = false

    init(executable: String, arguments: [String]) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        let buffer = self.buffer
        output.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty { buffer.close(); handle.readabilityHandler = nil }
            else { buffer.append(chunk) }
        }
        do { try process.run() }
        catch {
            output.fileHandleForReading.readabilityHandler = nil
            throw ConnectFailure.cannotStart
        }
        // Close the parent's copies of the pipe ends used by the child.
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()
    }

    func send(_ value: String) throws {
        guard process.isRunning, value.rangeOfCharacter(from: .newlines) == nil,
              let data = (value + "\n").data(using: .utf8) else { throw ConnectFailure.cannotStart }
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        try? input.fileHandleForWriting.close()
        let graceful = ProcessInfo.processInfo.systemUptime + 0.5
        while process.isRunning && ProcessInfo.processInfo.systemUptime < graceful {
            Thread.sleep(forTimeInterval: 0.03)
        }
        if process.isRunning {
            process.terminate()
            let until = ProcessInfo.processInfo.systemUptime + 0.8
            while process.isRunning && ProcessInfo.processInfo.systemUptime < until {
                Thread.sleep(forTimeInterval: 0.03)
            }
            // This PID belongs only to our child CLI, never Cisco's daemon or
            // another GUI / user's session.
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
        output.fileHandleForReading.readabilityHandler = nil
        try? output.fileHandleForReading.close()
    }

    deinit { stop() }
}

public struct CiscoCLI {
    public let executable: String?
    public init(executable: String? = CiscoCLI.installedPath()) { self.executable = executable }

    public static func installedPath() -> String? {
        ["/opt/cisco/secureclient/bin/vpn", "/opt/cisco/anyconnect/bin/vpn"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    }

    private func command(_ args: [String], timeout: Double = 8) -> String? {
        guard let path = executable, let session = try? Session(executable: path, arguments: args) else { return nil }
        defer { session.stop() }
        try? session.input.fileHandleForWriting.close()
        var output = Data()
        let end = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < end {
            let (chunk, closed) = session.buffer.take()
            output.append(chunk)
            if output.count > 128 * 1024 { return nil }
            if closed && !session.process.isRunning { break }
            Thread.sleep(forTimeInterval: 0.025)
        }
        let (tail, _) = session.buffer.take()
        output.append(tail)
        return String(decoding: output, as: UTF8.self)
    }

    public func state() -> VPNState {
        guard executable != nil else { return .unavailable }
        if let result = command(["state"]) {
            let state = VPNState.parse(result)
            if state != .unknown { return state }
        }
        // 'stats' is also documented by Cisco for macOS. This fallback only
        // trusts a complete explicit tunnel-statistics response.
        if let stats = command(["stats"]) {
            let state = VPNState.parse(stats)
            if state != .unknown { return state }
            if stats.matches(#"(?im)^\s*Time Connected:\s*\d+:\d+:\d+\s*$"#),
               stats.matches(#"(?im)^\s*Client Address:\s*[0-9a-fA-F:.]+\s*$"#),
               stats.matches(#"(?im)^\s*Server Address:\s*\S+\s*$"#) { return .connected }
            if stats.matches(#"(?i)not connected|no active (?:vpn )?(?:connection|session)|no vpn connection"#) { return .disconnected }
        }
        return .unknown
    }

    public func disconnect() -> VPNState {
        guard executable != nil else { return .unavailable }
        _ = command(["disconnect"], timeout: 20)
        return state()
    }

    public enum Progress: String {
        case contacting = "Contacting Cisco…"
        case signingIn = "Signing in…"
        case waitingForDuo = "Open Duo Mobile and approve the request."
        case verifyingTunnel = "Verifying VPN session…"
    }

    /// Starts one user-requested connection. It never automatically retries a
    /// password or Push. The only password transport is the child's stdin pipe.
    public func connect(profile: Profile, password: String, cancellation: Cancellation,
                        timeout: Double = 150,
                        onProgress: (Progress) -> Void = { _ in },
                        onBanner: ((String) -> Void)? = nil) -> Result<VPNState, ConnectFailure> {
        guard let path = executable else { return .failure(.missingClient) }
        guard profile.validationError == nil else { return .failure(.invalidConfiguration) }
        guard !password.isEmpty && password.rangeOfCharacter(from: .controlCharacters) == nil
        else { return .failure(.credentialUnavailable) }

        switch state() {
        case .connected: return .success(.connected)
        case .disconnected: break
        case .unavailable: return .failure(.missingClient)
        case .connecting, .unknown: return .failure(.existingConnection)
        }
        if cancellation.isCanceled { return .failure(.canceled) }

        var driver = PromptDriver(profile: profile)
        let session: Session
        do {
            session = try Session(executable: path, arguments: ["-s"])
            onProgress(.contacting)
            try session.send("connect \(profile.server)")
        } catch { return .failure(.cannotStart) }
        defer { session.stop() }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var sawConnected = false
        while ProcessInfo.processInfo.systemUptime < deadline {
            if cancellation.isCanceled { return .failure(.canceled) }
            let (chunk, closed) = session.buffer.take()
            if !chunk.isEmpty, let action = driver.feed(String(decoding: chunk, as: UTF8.self)) {
                switch action {
                case .fail(let failure): return .failure(failure)
                case .reviewBanner(let banner):
                    guard let onBanner else { return .failure(.banner) }
                    onBanner(banner.replacingOccurrences(of: password, with: "<redacted>")
                        .replacingOccurrences(of: profile.username, with: "<redacted>"))
                    var decision: Bool?
                    while ProcessInfo.processInfo.systemUptime < deadline && !cancellation.isCanceled && session.process.isRunning {
                        if let answer = cancellation.takeBannerDecision() { decision = answer; break }
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                    if decision != true {
                        try? session.send("n")
                        return .failure(cancellation.isCanceled ? .canceled : .banner)
                    }
                    do { try session.send("y") } catch { return .failure(.cannotStart) }
                case .send(let response):
                    do {
                        switch response {
                        case .group(let number): try session.send(number)
                        case .username:
                            onProgress(.signingIn); try session.send(profile.username)
                        case .password: try session.send(password)
                        case .push(let option):
                            onProgress(.waitingForDuo); try session.send(option)
                        case .exit:
                            sawConnected = true
                            try? session.send("exit")
                        }
                    } catch { return .failure(.cannotStart) }
                }
            }
            if sawConnected || (closed && !session.process.isRunning) { break }
            Thread.sleep(forTimeInterval: 0.03)
        }
        // Release the script-mode CLI before asking a new CLI for status.
        session.stop()
        onProgress(.verifyingTunnel)
        if state() == .connected { return .success(.connected) }
        if cancellation.isCanceled { return .failure(.canceled) }
        return .failure(ProcessInfo.processInfo.systemUptime >= deadline ? .timedOut : .notConnected)
    }
}
