import Foundation

public struct Profile: Codable, Equatable, Identifiable {
    public var id: UUID
    public var name: String
    public var server: String
    public var group: String
    public var username: String
    public var pushOption: Int?

    public init(id: UUID = UUID(), name: String, server: String, group: String,
                username: String = "", pushOption: Int? = nil) {
        self.id = id
        self.name = name
        self.server = server
        self.group = group
        self.username = username
        self.pushOption = pushOption
    }

    public static var defaults: [Profile] {
        [
            Profile(name: "DKU", server: "portal.dukekunshan.edu.cn", group: "-Default-"),
            Profile(name: "Duke", server: "vpn.duke.edu", group: "INTL-DUKE")
        ]
    }

    // Identity is part of the Keychain account: never re-use a saved password
    // when a profile is redirected to another server or username.
    public var credentialAccount: String { "\(id.uuidString)|\(server.lowercased())|\(username)" }

    public var validationError: String? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a profile name." }
        if !server.matches(#"^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?(?::[0-9]{1,5})?$"#)
            || server.contains("..") { return "Enter a VPN hostname (optional port), not a URL." }
        if let suffix = server.split(separator: ":").dropFirst().first,
           let port = Int(suffix), !(1...65535).contains(port) { return "Invalid server port." }
        if group.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            group.rangeOfCharacter(from: .controlCharacters) != nil {
            return "Enter the exact VPN group name."
        }
        if username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            username.rangeOfCharacter(from: .controlCharacters) != nil { return "Enter your username." }
        if let choice = pushOption, !(1...99).contains(choice) { return "Duo Push option must be 1–99." }
        return nil
    }
}

extension String {
    func matches(_ pattern: String) -> Bool {
        range(of: pattern, options: .regularExpression) != nil
    }
    func capture(_ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) else { return nil }
        return (0..<m.numberOfRanges).map { index in
            guard let r = Range(m.range(at: index), in: self) else { return "" }
            return String(self[r])
        }
    }
}
