import Foundation

public enum VPNState: String, Equatable {
    case connected, disconnected, connecting, unknown, unavailable

    // Cisco outputs multiple states during transitions; the final explicit
    // state wins. Never infer VPN connectivity from an unrelated utun device.
    public static func parse(_ text: String) -> VPNState {
        var latest: VPNState = .unknown
        for line in text.components(separatedBy: .newlines) {
            if let values = line.capture(#"(?i)^\s*(?:>>\s*)?(?:Connection\s+)?state:\s*(Connected|Disconnected|Connecting|Disconnecting|Reconnecting)\s*$"#) {
                switch values[1].lowercased() {
                case "connected": latest = .connected
                case "disconnected": latest = .disconnected
                default: latest = .connecting
                }
            }
        }
        return latest
    }
}

public enum Response: Equatable {
    case group(String), username, password, push(String), exit
}

public enum ConnectFailure: Error, Equatable, LocalizedError {
    case invalidConfiguration, existingConnection, missingClient, credentialUnavailable
    case cannotStart, timedOut, canceled, groupNotFound, pushNotFound
    case ambiguousPush, certificate, banner, unsupported, authentication, notConnected

    public var errorDescription: String? {
        switch self {
        case .invalidConfiguration: return "Complete the profile before connecting."
        case .existingConnection: return "Cisco is already connecting or changing state. Wait, then refresh."
        case .missingClient: return "Install Cisco Secure Client first."
        case .credentialUnavailable: return "Save your password in Keychain before connecting."
        case .cannotStart: return "Cisco CLI could not start."
        case .timedOut: return "Cisco did not finish in time. Check the official client; no automatic retry was sent."
        case .canceled: return "Connection attempt canceled."
        case .groupNotFound: return "Your saved group was not found in Cisco's current group menu."
        case .pushNotFound: return "No matching Duo Push option was returned by Cisco."
        case .ambiguousPush: return "Multiple Duo Push devices appeared. Select your device number in the profile."
        case .certificate: return "Cisco reported a certificate or server identity problem. Review it in Cisco; do not bypass it."
        case .banner: return "Cisco requires a policy acknowledgement. Review the banner in its official client."
        case .unsupported: return "Cisco needs a different authentication step. Open its official client to continue."
        case .authentication: return "Cisco rejected authentication or Duo approval."
        case .notConnected: return "Cisco did not report an established connection."
        }
    }
}

public enum PromptAction: Equatable {
    case send(Response)
    case fail(ConnectFailure)
    case reviewBanner(String)
}

/// Prompt-driven, fail-closed dialogue. No passwords, raw Cisco output, or
/// selected device details are written to logs. Each credential is sent once.
public struct PromptDriver {
    private enum Phase: Equatable { case group, username, password, duo, approval, done }
    private var phase: Phase = .group
    private var buffer = ""
    private let profile: Profile

    public init(profile: Profile) { self.profile = profile }

    private static func normalizedGroup(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: #"[\s_-]+"#, with: "", options: .regularExpression)
    }

    private static func menu(_ text: String) -> [(String, String)] {
        text.components(separatedBy: .newlines).compactMap { line in
            guard let values = line.capture(#"^\s*(?:>>\s*)?([0-9]+)\s*[-.):]\s*(.*?)\s*$"#) else { return nil }
            return (values[1], values[2])
        }
    }

    public mutating func feed(_ chunk: String) -> PromptAction? {
        guard phase != .done else { return nil }
        buffer += chunk.replacingOccurrences(of: "\r", with: "")
        // Preserve fragmented prompts; retain only a bounded transcript.
        if buffer.count > 32_768 { buffer = String(buffer.suffix(32_768)) }
        let text = buffer.replacingOccurrences(of: #"\x1B\[[0-9;]*[A-Za-z]"#, with: "", options: .regularExpression)
        let lower = text.lowercased()
        let last = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").last ?? ""
        if lower.matches(#"(?i)certificate (?:is )?(?:invalid|untrusted|not trusted|expired|verification failed)|untrusted server|server identity.*(?:fail|cannot)|certificate (?:warning|error)|(?:accept|trust|continue).*certificate|证书.*(?:错误|不受信任|无效)"#) {
            return finish(.fail(.certificate))
        }
        if lower.matches(#"(?i)login failed|authentication failed|authentication rejected|access denied|incorrect password|invalid credentials|duo.*(?:denied|rejected|timeout|failed)|approval.*(?:denied|rejected)"#) {
            return finish(.fail(.authentication))
        }
        if lower.matches(#"(?i)respond to (?:the )?banner|accept (?:the )?banner"#) {
            if last.matches(#"(?i)(?:accept|agree|acknowledge|continue|proceed).*(?:\[y/n\]|\(y/n\)|yes/no|yes or no|\[yes/no\])\s*[:?]?$"#) {
                guard phase == .approval,
                      let marker = text.range(of: #"(?i)(?:respond to|accept) (?:the )?banner[^\n]*\n"#, options: .regularExpression) else {
                    return finish(.fail(.banner))
                }
                let banner = String(text[marker.upperBound...]).components(separatedBy: "\n").dropLast()
                    .joined(separator: "\n").replacingOccurrences(of: "VPN>", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !banner.isEmpty else { return finish(.fail(.banner)) }
                return step(.reviewBanner(banner), .approval)
            }
            return nil
        }
        if last.matches(#"(?i)(?:accept|agree|acknowledge|continue|proceed).*(?:\[y/n\]|\(y/n\)|yes/no|yes or no|\[yes/no\])\s*[:?]?$"#) {
            return finish(.fail(.banner))
        }
        if VPNState.parse(text) == .connected {
            return finish(.send(.exit))
        }
        switch phase {
        case .group:
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:group|组|分组)\s*[:：]\s*(?:\[[^\]]*\])?\s*$"#) {
                let choices = Self.menu(text).filter { !$0.1.matches(#"(?i)push|passcode|password|phone call"#) }
                let desired = Self.normalizedGroup(profile.group)
                if let option = choices.first(where: { Self.normalizedGroup($0.1) == desired }) {
                    return step(.send(.group(option.0)), .username)
                }
                // A default used only when the prompt itself names the exact group.
                if choices.isEmpty, let displayed = last.capture(#"\[([^\]]+)\]"#),
                   Self.normalizedGroup(displayed[1]) == desired {
                    return step(.send(.group("")), .username)
                }
                // Cisco sometimes prints the group prompt before listing options.
                if !choices.isEmpty { return finish(.fail(.groupNotFound)) }
            }
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:username|user name|用户名)\s*[:：].*$"#) {
                // Some single-group servers skip the menu entirely; only the
                // explicitly configured default group may use that flow.
                let displayedGroup = text.components(separatedBy: "\n").compactMap {
                    $0.capture(#"(?i)^\s*(?:>>\s*)?(?:group|组|分组)\s*[:：]\s*([^\[\]\n]+?)\s*$"#)?[1]
                }.last
                if Self.normalizedGroup(profile.group) == "default" ||
                   displayedGroup.map(Self.normalizedGroup) == Self.normalizedGroup(profile.group) {
                    return step(.send(.username), .password)
                }
                return finish(.fail(.groupNotFound))
            }
        case .username:
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:username|user name|用户名)\s*[:：].*$"#) {
                return step(.send(.username), .password)
            }
        case .password:
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:password|密码)\s*[:：]\s*$"#) {
                return step(.send(.password), .duo)
            }
        case .duo:
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:answer|second password|2nd password|mfa option|security key|答|回答|二次密码)\s*[:：]\s*$"#) {
                let push = Self.menu(text).filter { $0.1.matches(#"(?i)\b(?:duo\s+)?push\b|推送"#) }
                if let target = profile.pushOption {
                    guard push.contains(where: { $0.0 == String(target) }) else {
                        return finish(.fail(.pushNotFound))
                    }
                    return step(.send(.push(String(target))), .approval)
                }
                if push.count == 1 { return step(.send(.push(push[0].0)), .approval) }
                if push.count > 1 { return finish(.fail(.ambiguousPush)) }
                // Only send 'push' for endpoints that explicitly announce
                // their keyword-based Push flow. Never guess numeric choices.
                if lower.matches(#"(?i)(?:enter|type)\s+['"]?push['"]?\b"#) {
                    return step(.send(.push("push")), .approval)
                }
                // Some DKU/Duke servers explicitly document option 1 but their
                // script-mode prompt only exposes "Answer:"; require the menu
                // to actually be present rather than guessing.
                return finish(.fail(.pushNotFound))
            }
        case .approval:
            // Never send a second Duo request even if the prompt is shown again.
            if last.matches(#"(?i)^\s*(?:>>\s*)?(?:answer|second password|2nd password|username|password)\s*[:：]\s*$"#) {
                return finish(.fail(.authentication))
            }
        case .done: break
        }
        if lower.matches(#"(?i)open (?:your|the) browser|single sign.on|saml authentication|unsupported authentication"#) {
            return finish(.fail(.unsupported))
        }
        return nil
    }

    private mutating func step(_ action: PromptAction, _ next: Phase) -> PromptAction {
        phase = next
        buffer.removeAll(keepingCapacity: false)
        return action
    }
    private mutating func finish(_ action: PromptAction) -> PromptAction { step(action, .done) }
}
