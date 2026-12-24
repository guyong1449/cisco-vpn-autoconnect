import SwiftUI
import AppKit
import CSOConnectCore

@main
@MainActor
struct CSOConnectApp: App {
    @StateObject private var model = VPNModel()
    var body: some Scene {
        MenuBarExtra {
            MainPanel(model: model)
        } label: {
            Label("Cisco Auto Connect", systemImage: model.symbol)
                .accessibilityLabel("Cisco Auto Connect, \(model.statusTitle)")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
private final class PanelState: ObservableObject {
    @Published var edit: Profile?
    @Published var showDelete = false
    @Published var actionError: String?
    @Published var showQuit = false
}

@MainActor
struct MainPanel: View {
    @ObservedObject var model: VPNModel
    @StateObject private var panel = PanelState()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let profile = panel.edit {
                ProfileEditor(profile: profile, passwordSaved: model.passwordSaved(profile),
                              onSave: { updated, password in
                                  if let error = model.save(updated, password: password) { return error }
                                  panel.edit = nil
                                  return nil
                              }, onCancel: { panel.edit = nil })
            } else {
                HStack(alignment: .center) {
                    Image(systemName: model.symbol)
                        .font(.system(size: 26, weight: .regular))
                        .foregroundStyle(model.statusColor)
                        .frame(width: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Cisco Auto Connect").font(.headline)
                        Text(model.statusTitle)
                            .font(.subheadline).foregroundStyle(model.statusColor)
                    }
                    Spacer()
                    Button { model.refresh() } label: {
                        if model.refreshing { ProgressView().controlSize(.small) }
                        else { Image(systemName: "arrow.clockwise") }
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.busy || model.refreshing)
                    .help("Refresh Cisco VPN status")
                }
                Divider()
                Picker("VPN profile", selection: $model.selection) {
                    ForEach(model.profiles) { p in Text(p.name).tag(p.id) }
                }.disabled(model.busy)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.profile.server).font(.subheadline).textSelection(.enabled)
                    Text(model.profile.group).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Edit profile") { panel.edit = model.profile }
                    Button {
                        panel.edit = Profile(name: "New VPN", server: "", group: "-Default-")
                    } label: { Label("Add", systemImage: "plus") }
                    Spacer()
                    Button(role: .destructive) { panel.showDelete = true } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(model.profiles.count <= 1 || model.busy)
                    .help("Remove selected profile and its saved password")
                }
                .controlSize(.small)
                .disabled(model.busy)
                if panel.showDelete {
                    Text("Remove this profile and its Keychain password?")
                        .font(.caption)
                    HStack {
                        Button("Keep") { panel.showDelete = false }
                        Spacer()
                        Button("Remove", role: .destructive) {
                            panel.actionError = model.remove(model.profile)
                            panel.showDelete = false
                        }
                    }
                }
                if let banner = model.banner {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Cisco requires acknowledgement").font(.subheadline.weight(.semibold))
                        ScrollView { Text(banner).font(.caption).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(maxHeight: 135)
                        HStack {
                            Button("Decline") { model.decideBanner(false) }
                            Spacer()
                            Button("Accept banner") { model.decideBanner(true) }
                                .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(9)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                }
                if model.busy {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(model.message.isEmpty ? "Working…" : model.message)
                            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        if model.banner == nil && model.canCancel { Button("Cancel") { model.cancel() }.controlSize(.small) }
                    }
                } else {
                    Button {
                        if model.state == .connected { model.disconnect() }
                        else { model.connect() }
                    } label: {
                        Text(model.state == .connected ? "Disconnect" : "Connect · Duo Push")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(model.refreshing || ![VPNState.connected, .disconnected].contains(model.state))
                    if !model.message.isEmpty {
                        Text(model.message).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let error = panel.actionError { Text(error).font(.caption).foregroundStyle(.red) }
                Divider()
                HStack {
                    Button("Open Cisco Client") { model.openCisco() }
                    Spacer()
                    Button("Quit") {
                        if model.busy { panel.showQuit = true } else { NSApplication.shared.terminate(nil) }
                    }
                }.buttonStyle(.borderless)
                .font(.caption)
                if panel.showQuit {
                    Text("Wait for the connection attempt to finish, or cancel it first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 352)
    }
}

@MainActor
private final class ProfileDraft: ObservableObject {
    @Published var profile: Profile
    @Published var password = ""
    @Published var push: String
    @Published var error: String?

    init(profile: Profile) {
        self.profile = profile
        self.push = profile.pushOption.map { String($0) } ?? ""
    }
}

@MainActor
struct ProfileEditor: View {
    @StateObject private var draft: ProfileDraft
    private let passwordSaved: Bool
    let onSave: (Profile, String) -> String?
    let onCancel: () -> Void

    init(profile: Profile, passwordSaved: Bool,
         onSave: @escaping (Profile, String) -> String?, onCancel: @escaping () -> Void) {
        _draft = StateObject(wrappedValue: ProfileDraft(profile: profile))
        self.passwordSaved = passwordSaved
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("VPN profile").font(.headline)
            HStack {
                Button("DKU preset") {
                    draft.profile.server = "portal.dukekunshan.edu.cn"; draft.profile.group = "-Default-"; draft.profile.name = "DKU"
                }
                Button("Duke preset") {
                    draft.profile.server = "vpn.duke.edu"; draft.profile.group = "INTL-DUKE"; draft.profile.name = "Duke"
                }
            }.controlSize(.small)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow { Text("Name"); TextField("Name", text: $draft.profile.name).labelsHidden() }
                GridRow { Text("Server"); TextField("VPN hostname", text: $draft.profile.server).labelsHidden() }
                GridRow { Text("Group"); TextField("Exact group name", text: $draft.profile.group).labelsHidden() }
                GridRow { Text("NetID"); TextField("NetID / username", text: $draft.profile.username).labelsHidden() }
                GridRow {
                    Text("Password")
                    SecureField(passwordSaved ? "Saved in Keychain" : "Enter password", text: $draft.password).labelsHidden()
                }
                GridRow { Text("Push device"); TextField("Optional number", text: $draft.push).labelsHidden() }
            }
            Text("Passwords stay in the login Keychain. With one Duo device, leave its number empty. Use the number shown by Cisco if multiple Push devices are enrolled.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let error = draft.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel", action: onCancel)
                Spacer()
                Button("Save") {
                    let input = draft.push.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !input.isEmpty && Int(input) == nil { draft.error = "Enter a numeric Duo Push option."; return }
                    draft.profile.pushOption = Int(input)
                    draft.error = onSave(draft.profile, draft.password)
                    if draft.error == nil { draft.password = "" }
                }.buttonStyle(.borderedProminent)
            }
        }
    }
}
