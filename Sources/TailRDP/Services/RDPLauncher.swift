import Foundation
import Combine

struct SessionEndNotice: Equatable {
    let profileID: String
    let message: String
    var endKind: SessionEndKind = .paused
    var errInfoCode: String?
    var durationSeconds: TimeInterval = 0
    var userInitiated: Bool = false

    var abnormalEnd: Bool { endKind == .crashed }
}

@MainActor
final class RDPLauncher: ObservableObject {
    @Published private(set) var activeSessions: Set<String> = []
    @Published private(set) var sessionEndNotice: SessionEndNotice?

    var detectedPath: String? {
        DependencyChecker.freerdp(override: nil).path
    }

    var binaryPath: String? {
        let override = UserDefaults.standard.string(forKey: AppSettingsKey.freerdpBinaryPath)
        return DependencyChecker.freerdp(override: override).path
    }

    private var processes: [String: Process] = [:]
    private var stderrPipes: [String: Pipe] = [:]
    private var userDisconnects: Set<String> = []
    private var sessionStartedAt: [String: Date] = [:]
    private var sessionSettingsUsed: [String: RDPSettings] = [:]
    /// Bumped before each launch so stale termination handlers from a prior client are ignored.
    private var sessionGeneration: [String: UInt64] = [:]

    func isActive(_ id: String) -> Bool { activeSessions.contains(id) }

    func lastUsedSettings(for profileID: String) -> RDPSettings? {
        sessionSettingsUsed[profileID]
    }

    func buildArguments(for profile: HostProfile, password: String?) -> [String] {
        if !profile.launchCommandOverride.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let custom = FreeRDPCommandLine.arguments(from: profile.launchCommandOverride, password: password) {
            return custom
        }
        return generatedArguments(for: profile, password: password)
    }

    func commandLineValidationError(for profile: HostProfile) -> String? {
        let command = profile.launchCommandOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return nil }
        return FreeRDPCommandLine.validationError(for: command)
    }

    func generatedPreviewCommand(for profile: HostProfile) -> String {
        let bin = (binaryPath as NSString?)?.lastPathComponent ?? "sdl-freerdp"
        let masked = CredentialStore.shared.hasPassword(for: profile.id) ? "••••••" : nil
        return ([bin] + generatedArguments(for: profile, password: masked)).joined(separator: " ")
    }

    func previewCommand(for profile: HostProfile) -> String {
        let custom = profile.launchCommandOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return FreeRDPCommandLine.sanitized(custom) ?? custom
        }
        return generatedPreviewCommand(for: profile)
    }

    private func generatedArguments(for profile: HostProfile, password: String?) -> [String] {
        let s = profile.settings
        var a: [String] = [
            "/v:\(profile.address):\(profile.rdpPort)",
            "/u:\(profile.rdpUsernameForConnect)"
        ]
        if let password, !password.isEmpty { a.append("/p:\(password)") }
        a += [
            "/sec:nla",
            // tofu: pin server cert on first connect; changed cert → SDL prompt.
            "/cert:tofu",
            "/network:\(s.network.flag)",
            "/gfx:\(s.codec.flag)",
            "/bpp:\(s.bpp)"
        ]
        if s.fullscreen {
            // Native display size; the dynamic flag keeps the remote matched after leaving fullscreen.
            // Needs FreeRDP >= 3.34 on macOS (earlier builds hide the menu bar and lag in /f).
            a += ["/f", "+dynamic-resolution"]
        } else if s.dynamicResolution {
            a.append("/dynamic-resolution")
        } else {
            a.append("/size:\(s.width)x\(s.height)")
        }
        if s.multiMonitor { a.append("/multimon") }
        a.append(s.clipboard ? "+clipboard" : "-clipboard")
        if s.sound { a.append("/sound") }
        if s.mapCmdToCtrl { a.append("/kbd:remap:0x15b=0x1d,remap:0x15c=0x1d") }
        // Gnome Remote Desktop: auto-reconnect causes black-screen stalls after pause.
        if s.autoReconnect, !profile.isLinux { a.append("+auto-reconnect") }
        return a
    }

    func launch(profile: HostProfile) async -> String? {
        guard let bin = binaryPath else {
            return "sdl-freerdp not found — install with: brew install freerdp"
        }
        guard !profile.address.isEmpty else { return "No address set for this machine" }
        guard let password = CredentialStore.shared.password(for: profile.id), !password.isEmpty else {
            return "No saved sign-in for this machine"
        }
        if let error = commandLineValidationError(for: profile) {
            return "Launch command invalid — \(error)"
        }

        let generation = (sessionGeneration[profile.id] ?? 0) + 1
        sessionGeneration[profile.id] = generation

        await terminateClients(to: profile)

        let args = buildArguments(for: profile, password: password)
        AppLog.rdp.info("Launching RDP to \(profile.id, privacy: .public) gen=\(generation)")
        AppLog.rdp.debug("argv: \(AppLog.redactedArgv(args), privacy: .public)")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: bin)
        proc.arguments = args
        let errPipe = Pipe()
        proc.standardError = errPipe
        stderrPipes[profile.id] = errPipe
        // FreeRDP logs every WARN/ERROR to stderr for the whole session. Unread, the pipe
        // fills (64 KiB) and the client blocks mid-write: a frozen window. Drain it live.
        let stderrTail = StderrTail()
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                stderrTail.append(chunk)
            }
        }

        let profileID = profile.id
        proc.terminationHandler = { [weak self] finished in
            errPipe.fileHandleForReading.readabilityHandler = nil
            stderrTail.append(errPipe.fileHandleForReading.readDataToEndOfFile())
            let stderrText = stderrTail.text
            let reason: String
            switch finished.terminationReason {
            case .exit: reason = "exit"
            case .uncaughtSignal: reason = "signal"
            @unknown default: reason = "unknown"
            }
            Task { @MainActor in
                guard self?.sessionGeneration[profileID] == generation else { return }
                let started = self?.sessionStartedAt[profileID] ?? Date()
                let duration = Date().timeIntervalSince(started)
                let loggedOut = self?.userDisconnects.remove(profileID) != nil
                let end = SessionEndClassifier.classify(
                    loggedOut: loggedOut,
                    stderr: stderrText,
                    exitCode: finished.terminationStatus,
                    reason: reason
                )
                AppLog.rdp.info(
                    "RDP ended \(profileID, privacy: .public) kind=\(String(describing: end.kind), privacy: .public) code=\(finished.terminationStatus)"
                )
                AppLog.rdp.debug("stderr tail: \(AppLog.stderrTail(stderrText), privacy: .public)")
                self?.sessionEndNotice = SessionEndNotice(
                    profileID: profileID,
                    message: end.message,
                    endKind: end.kind,
                    errInfoCode: end.errInfoCode,
                    durationSeconds: duration,
                    userInitiated: loggedOut
                )
                self?.activeSessions.remove(profileID)
                self?.processes[profileID] = nil
                self?.stderrPipes[profileID] = nil
                self?.sessionStartedAt[profileID] = nil
            }
        }

        do { try proc.run() } catch {
            return "launch failed: \(error.localizedDescription)"
        }

        processes[profile.id] = proc
        activeSessions.insert(profile.id)
        sessionStartedAt[profile.id] = Date()
        sessionSettingsUsed[profile.id] = profile.settings
        return nil
    }

    func disconnect(profileID: String) {
        userDisconnects.insert(profileID)
        processes[profileID]?.terminate()
    }

    func clearSessionEndNotice(for profileID: String) {
        if sessionEndNotice?.profileID == profileID {
            sessionEndNotice = nil
        }
    }

    /// End any local FreeRDP client still connected to this host (including orphans from a prior app run).
    private func terminateClients(to profile: HostProfile) async {
        let tracked = processes[profile.id]
        let target = profile.address.isEmpty ? nil : "/v:\(profile.address):\(profile.rdpPort)"
        activeSessions.remove(profile.id)
        processes[profile.id] = nil
        stderrPipes[profile.id] = nil
        sessionStartedAt[profile.id] = nil

        await Task.detached {
            if let tracked {
                tracked.terminate()
                tracked.waitUntilExit()
            }
            guard let target else { return }
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            proc.arguments = ["-f", "(sdl-freerdp|xfreerdp).*\(target)"]
            try? proc.run()
            proc.waitUntilExit()
            try? await Task.sleep(for: .milliseconds(250))
        }.value
    }
}

/// Last bytes of a client's stderr — enough for session-end classification, bounded for long sessions.
final class StderrTail: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int

    init(limit: Int = 64 * 1024) { self.limit = limit }

    func append(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(chunk)
        if data.count > limit { data = Data(data.suffix(limit)) }
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self)
    }
}
