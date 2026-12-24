import Foundation
import XCTest
@testable import CSOConnectCore

final class CoreTests: XCTestCase {
    private func profile(group: String = "INTL-DUKE", push: Int? = nil) -> Profile {
        Profile(name: "Fixture", server: "vpn.duke.edu", group: group,
                username: "fixture-user", pushOption: push)
    }

    private func toDuo(_ push: Int? = nil) -> PromptDriver {
        var d = PromptDriver(profile: profile(push: push))
        XCTAssertEqual(d.feed("0) -Default-\n7) INTL-DUKE\nGroup: [0] "), .send(.group("7")))
        XCTAssertEqual(d.feed("Username: [] "), .send(.username))
        XCTAssertEqual(d.feed("Password: "), .send(.password))
        return d
    }

    func testGroupUsesCurrentMenuAndFragments() {
        var d = PromptDriver(profile: profile())
        XCTAssertNil(d.feed(">> state: Disconnected\r\n5- INTL-"))
        XCTAssertNil(d.feed("DUKE\n8- Library Resources Only\nGro"))
        XCTAssertEqual(d.feed("up: [8] "), .send(.group("5")))
        XCTAssertEqual(d.feed("Username:"), .send(.username))
        XCTAssertEqual(d.feed("Password: "), .send(.password))
        XCTAssertEqual(d.feed("1-Push to device A\n2-Passcode\nAnswer: "), .send(.push("1")))
        XCTAssertNil(d.feed(">> notice: waiting for user"))
        XCTAssertEqual(d.feed("\n>> state: Connected\n"), .send(.exit))
    }

    func testUnknownGroupFailsWithoutSendingCredentials() {
        var d = PromptDriver(profile: profile())
        XCTAssertEqual(d.feed("1) -Default-\n2) Other\nGroup: [1]"), .fail(.groupNotFound))
        XCTAssertNil(d.feed("Username:"))
    }

    func testDefaultGroupCanSkipMenu() {
        var d = PromptDriver(profile: profile(group: "-Default-"))
        XCTAssertEqual(d.feed("Username:"), .send(.username))
    }

    func testExplicitPushSelectionAndNoSecondAttempt() {
        var d = toDuo(3)
        XCTAssertEqual(d.feed("1-Push to device A\n3-Push to device B\nAnswer:"), .send(.push("3")))
        XCTAssertEqual(d.feed("Answer:"), .fail(.authentication))
        XCTAssertNil(d.feed("Answer:"))
    }

    func testAmbiguousAndNonPushOptionsDoNotGuess() {
        var d = toDuo()
        XCTAssertEqual(d.feed("1-Push to A\n2-Push to B\nAnswer:"), .fail(.ambiguousPush))
        d = toDuo(2)
        XCTAssertEqual(d.feed("1-Push to A\n2-Phone call\nAnswer:"), .fail(.pushNotFound))
        d = toDuo()
        XCTAssertEqual(d.feed("Answer:"), .fail(.pushNotFound))
    }

    func testCertificateAndBannerAreNotAutomaticallyAccepted() {
        var d = PromptDriver(profile: profile())
        XCTAssertEqual(d.feed("Untrusted server! accept? [y/n]"), .fail(.certificate))
        d = toDuo()
        XCTAssertEqual(d.feed("1-Push to A\nAnswer:"), .send(.push("1")))
        XCTAssertNil(d.feed(">> notice: Please respond to banner.\nVPN>\nUse only as authorized.\n"))
        XCTAssertEqual(d.feed("accept? [y/n]"), .reviewBanner("Use only as authorized."))
        XCTAssertEqual(d.feed(">> state: Connected\n"), .send(.exit))
    }

    func testStatusAndIdentityValidation() {
        XCTAssertEqual(VPNState.parse(">> state: Connected\n>> state: Disconnecting\n>> state: Disconnected"), .disconnected)
        XCTAssertEqual(VPNState.parse("Connected to something else"), .unknown)
        var p = profile()
        XCTAssertNil(p.validationError)
        let key = p.credentialAccount
        p.server = "vpn.example.com"
        XCTAssertNotEqual(p.credentialAccount, key)
        p.server = "vpn.duke.edu\nexit"
        XCTAssertNotNil(p.validationError)
        p.server = "vpn.duke.edu:99999"
        XCTAssertNotNil(p.validationError)
    }

    func testMockClientThroughRealPipes() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("vpn")
        let script = #"""
        #!/bin/sh
        case "$1" in
          state)
            if [ -f "$0.connected" ]; then printf '>> state: Connected\n'; else printf '>> state: Disconnected\n'; fi
            ;;
          disconnect)
            rm -f "$0.connected"
            printf '>> state: Disconnected\n'
            ;;
          -s)
            IFS= read -r command
            [ "$command" = 'connect vpn.duke.edu' ] || exit 10
            printf '5) -Default-\n7) INTL-DUKE\nGroup: [5] '
            IFS= read -r group; [ "$group" = 7 ] || exit 11
            printf 'Username: '
            IFS= read -r user; [ "$user" = fixture-user ] || exit 12
            printf 'Password: '
            IFS= read -r password; [ "$password" = fixture-password ] || exit 13
            printf '3-Push to phone\n4-Passcode\nAnswer: '
            IFS= read -r push; [ "$push" = 3 ] || exit 14
            touch "$0.connected"
            printf '>> state: Connected\n'
            IFS= read -r finish; [ "$finish" = exit ] || exit 15
            ;;
        esac
        """#
        try script.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        let cli = CiscoCLI(executable: file.path)
        XCTAssertEqual(cli.state(), .disconnected)
        let result = cli.connect(profile: profile(), password: "fixture-password",
                                 cancellation: Cancellation(), timeout: 5)
        XCTAssertEqual(try result.get(), .connected)
        XCTAssertEqual(cli.state(), .connected)
        XCTAssertEqual(cli.disconnect(), .disconnected)
    }
}
