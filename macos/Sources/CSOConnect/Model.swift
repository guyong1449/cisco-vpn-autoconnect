import SwiftUI
import AppKit
import CSOConnectCore

@MainActor
final class VPNModel: ObservableObject {
    @Published private(set) var profiles: [Profile]
    @Published var selection: UUID {
        didSet { UserDefaults.standard.set(selection.uuidString, forKey: "activeProfile") }
    }
    @Published private(set) var state: VPNState = .unknown
    @Published private(set) var busy = false
    @Published private(set) var refreshing = false
    @Published var message = ""
    @Published private(set) var banner: String?
    private let cli = CiscoCLI()
    private var cancellation: Cancellation?
    private var timer: Timer?

    init() {
        let prefs = UserDefaults.standard
        let loaded: [Profile]
        if let data = prefs.data(forKey: "profiles"),
           let saved = try? JSONDecoder().decode([Profile].self, from: data), !saved.isEmpty {
            loaded = saved
        } else {
            loaded = Profile.defaults
        }
        let stored = prefs.string(forKey: "activeProfile").flatMap(UUID.init(uuidString:))
        profiles = loaded
        selection = loaded.first(where: { $0.id == stored })?.id ?? loaded[0].id
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 12, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    var profile: Profile { profiles.first(where: { $0.id == selection }) ?? profiles[0] }
    var canCancel: Bool { cancellation != nil }
    var statusTitle: String {
        if busy { return "Working..." }
        switch state {
        case .connected: return "Connected"
        case .disconnected: return "Disconnected"
        case .connecting: return "Cisco is connecting"
        case .unavailable: return "Cisco client not installed"
        case .unknown: return "Status unavailable"
        }
    }
    var symbol: String {
        if banner != nil { return "exclamationmark.shield" }
        if busy || state == .connecting { return "shield.lefthalf.filled" }
        return state == .connected ? "lock.shield.fill" : "lock.open"
    }
    var statusColor: Color {
        if busy { return .orange }
        return state == .connected ? .green : .secondary
    }

    private func persist(_ value: [Profile]) throws {
        let encoded = try JSONEncoder().encode(value)
        UserDefaults.standard.set(encoded, forKey: "profiles")
        profiles = value
    }

    func save(_ new: Profile, password: String) -> String? {
        guard let old = profiles.first(where: { $0.id == new.id }) else {
            return saveNew(new, password: password)
        }
        if let error = new.validationError { return error }
        if password.isEmpty && !PasswordStore.exists(new) { return "Enter the password for this account." }
        if !password.isEmpty && password.rangeOfCharacter(from: .controlCharacters) != nil {
            return "Passwords containing line breaks or control characters cannot be sent to Cisco's CLI."
        }
        do {
            if !password.isEmpty { try PasswordStore.write(password, for: new) }
            try persist(profiles.map { $0.id == new.id ? new : $0 })
            selection = new.id
            if old.credentialAccount != new.credentialAccount {
                do { try PasswordStore.delete(old) }
                catch { message = "Saved; old Keychain entry could not be removed." }
            }
            if old.credentialAccount == new.credentialAccount { message = "Profile saved." }
            else if !message.hasPrefix("Saved; old Keychain entry") { message = "Profile saved." }
            return nil
        } catch { return error.localizedDescription }
    }

    private func saveNew(_ new: Profile, password: String) -> String? {
        if let error = new.validationError { return error }
        if password.isEmpty || password.rangeOfCharacter(from: .controlCharacters) != nil {
            return "Enter a valid password."
        }
        do {
            try PasswordStore.write(password, for: new)
            try persist(profiles + [new])
            selection = new.id
            message = "Profile saved."
            return nil
        } catch { return error.localizedDescription }
    }

    func remove(_ profile: Profile) -> String? {
        guard profiles.count > 1 else { return "Keep at least one profile." }
        guard !busy else { return "Wait until the current operation finishes." }
        do {
            try PasswordStore.delete(profile)
            let remaining = profiles.filter { $0.id != profile.id }
            try persist(remaining)
            if selection == profile.id { selection = remaining[0].id }
            message = "Profile removed."
            return nil
        } catch { return error.localizedDescription }
    }

    func passwordSaved(_ profile: Profile) -> Bool { PasswordStore.exists(profile) }

    func refresh() {
        guard !busy && !refreshing else { return }
        refreshing = true
        let cli = self.cli
        Task {
            let current = await Task.detached(priority: .utility) { cli.state() }.value
            state = current
            refreshing = false
        }
    }

    func connect() {
        guard !busy, !refreshing else { return }
        let selected = profile
        if let error = selected.validationError { message = error; return }
        let password: String
        do {
            guard let saved = try PasswordStore.read(selected) else {
                message = "Open Profiles to save your password in Keychain."
                return
            }
            password = saved
        } catch { message = error.localizedDescription; return }

        let cli = self.cli
        let token = Cancellation()
        cancellation = token
        busy = true
        banner = nil
        message = "Connecting to \(selected.name)…"
        Task {
            let result = await Task.detached(priority: .userInitiated) { [weak self] in
                cli.connect(profile: selected, password: password, cancellation: token,
                    onProgress: { progress in
                        Task { @MainActor [weak self] in self?.message = progress.rawValue }
                    },
                    onBanner: { text in
                        Task { @MainActor [weak self] in self?.banner = text }
                    })
            }.value
            cancellation = nil
            banner = nil
            switch result {
            case .success(let current):
                state = current
                message = "Cisco reports an established VPN session."
            case .failure(let error):
                message = error.localizedDescription
            }
            busy = false
            refresh()
        }
    }

    func decideBanner(_ approve: Bool) {
        cancellation?.decideBanner(accept: approve)
        banner = nil
        if approve { message = "Waiting for Cisco…" }
    }

    func cancel() { cancellation?.cancel() }

    func disconnect() {
        guard !busy && !refreshing else { return }
        busy = true
        message = "Disconnecting…"
        let cli = self.cli
        Task {
            state = await Task.detached(priority: .userInitiated) { cli.disconnect() }.value
            message = state == .disconnected ? "Disconnected." : "Cisco did not confirm disconnection."
            busy = false
        }
    }

    func openCisco() {
        let candidates = [
            "/Applications/Cisco/Cisco Secure Client.app",
            "/Applications/Cisco/Cisco AnyConnect Secure Mobility Client.app",
            "/Applications/Cisco Secure Client.app"
        ]
        if let path = candidates.first(where: { FileManager.default.fileExists(atPath: $0) }) {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        } else {
            message = "Cisco Secure Client was not found in Applications."
        }
    }
}
