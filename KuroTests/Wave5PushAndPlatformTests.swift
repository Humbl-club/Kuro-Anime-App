import Foundation
import KuroCore
import Testing
@testable import Kuro

@MainActor
@Suite("Wave 5 push & localization")
struct Wave5PushAndPlatformTests {
    @Test("PushTokenManager hex-encodes APNs tokens as lowercase 2-digit hex")
    func hexTokenEncoding() {
        let bytes = Data([0x00, 0x0A, 0xFF, 0x42])
        #expect(PushTokenManager.hexToken(from: bytes) == "000aff42")
        #expect(PushTokenManager.optInKey(userId: "ABC-DEF") == "com.kuro.account.abc-def.clubsPushOptIn")
    }

    @Test("ReleaseNotificationLink accepts club notifications alongside anime and manga")
    func releaseNotificationClubLinks() throws {
        let clubId = "11111111-1111-4111-8111-111111111111"
        let clubURL = ReleaseNotificationLink.validatedURL(
            userInfo: [ReleaseNotificationLink.userInfoKey: "kuro://club/\(clubId)"],
            identifier: "club-event"
        )
        #expect(clubURL?.absoluteString == "kuro://club/\(clubId)")
        #expect(clubURL.flatMap(DeepLink.from(url:)) == .club(id: clubId))

        let animeURL = ReleaseNotificationLink.validatedURL(
            userInfo: [ReleaseNotificationLink.userInfoKey: "kuro://anime/42"],
            identifier: "airing"
        )
        #expect(animeURL?.absoluteString == "kuro://anime/42")

        let rejectedQuery = ReleaseNotificationLink.validatedURL(
            userInfo: [ReleaseNotificationLink.userInfoKey: "kuro://club/\(clubId)?evil=1"],
            identifier: "club-event"
        )
        #expect(rejectedQuery == nil)

        let rejectedHost = ReleaseNotificationLink.validatedURL(
            userInfo: [ReleaseNotificationLink.userInfoKey: "https://evil.example/club/\(clubId)"],
            identifier: "club-event"
        )
        #expect(rejectedHost == nil)
    }

    @Test("Main app bundle declares English and German localizations")
    func cfBundleLocalizationsDeclared() throws {
        let localizations = Bundle.main.localizations
        #expect(localizations.contains("en"))
        #expect(localizations.contains("de"))
    }
}
