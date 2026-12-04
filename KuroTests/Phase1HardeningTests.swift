import Foundation
import KuroCore
import Testing
@testable import Kuro

@MainActor
@Suite("Phase 1 hardening: legal, UGC moderation, push cleanup", .timeLimit(.minutes(1)))
struct Phase1HardeningTests {
    @Test("KuroLegalLinks exposes DE/EN privacy, terms, and impressum links while keeping root shortcuts")
    func legalLinksByLocale() {
        #expect(KuroLegalLinks.privacy?.absoluteString == "https://kuro-legal.vercel.app/privacy")
        #expect(KuroLegalLinks.terms?.absoluteString == "https://kuro-legal.vercel.app/terms")
        #expect(KuroLegalLinks.privacy(german: true)?.absoluteString == "https://kuro-legal.vercel.app/datenschutz#de")
        #expect(KuroLegalLinks.privacy(german: false)?.absoluteString == "https://kuro-legal.vercel.app/datenschutz#en")
        #expect(KuroLegalLinks.terms(german: true)?.absoluteString == "https://kuro-legal.vercel.app/nutzungsbedingungen#de")
        #expect(KuroLegalLinks.terms(german: false)?.absoluteString == "https://kuro-legal.vercel.app/nutzungsbedingungen#en")
        #expect(KuroLegalLinks.impressum(german: true)?.absoluteString == "https://kuro-legal.vercel.app/impressum#de")
        #expect(KuroLegalLinks.impressum(german: false)?.absoluteString == "https://kuro-legal.vercel.app/impressum#en")
    }

    @Test("SupportStore.prepareReport selects report_content, fills message and email, and clears stale error state")
    func prepareReportDraft() {
        let store = SupportStore(client: nil, accountSession: AccountSessionCoordinator())
        store.draft = ContactDraft(topic: .general, email: "old@example.com", name: "Old", message: "Old text", consent: true)

        store.prepareReport(context: "Report about comment c1", prefillEmail: "  mod@example.com ")

        #expect(store.state == .idle)
        #expect(store.draft.topic == .reportContent)
        #expect(store.draft.message == "Report about comment c1")
        #expect(store.draft.email == "mod@example.com")
        #expect(store.draft.name.isEmpty)
        #expect(store.draft.consent == false)
    }

    @Test("PushTokenManager.removeDeletedAccountData clears persisted club push opt-in for deleted user")
    func pushOptInRemovedOnAccountDeletion() async throws {
        let store = try TestDefaults()
        defer { store.tearDown() }
        let userId = "ABC-123-DEF"
        let key = PushTokenManager.optInKey(userId: userId)
        store.defaults.set(true, forKey: key)

        let manager = PushTokenManager(
            client: nil,
            accountSession: AccountSessionCoordinator(),
            userDefaults: store.defaults
        )
        try await manager.removeDeletedAccountData(userId: userId)

        #expect(store.defaults.object(forKey: key) == nil)
        #expect(!manager.isClubPushOptedIn)
    }

    @Test("SocialActivityStore blocks, lists, unblocks case-insensitively and clears on sign-out")
    func socialUserBlockingLifecycle() async throws {
        let targetId = "BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"
        let harness = try PublicDataHarness { request in
            switch request.resource {
            case "rpc/list_blocked_users_v1":
                return .json(#"[{"blocked_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","display_name":"Kai","created_at":"2026-12-03T10:00:00Z"}]"#)
            case "rpc/block_user_v1", "rpc/unblock_user_v1":
                return .json(#"{"success":true}"#)
            default:
                return .emptyArray
            }
        }
        defer { Task { await harness.tearDown() } }

        await harness.service.session.applySession(userId: LifecycleFixtures.userA, email: "a@example.com")
        let social = harness.service.social

        await social.loadBlockedUsersIfNeeded()
        #expect(social.blockedUsers.count == 1)
        #expect(social.isBlocked(targetId))

        let target2 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
        try await social.blockUser(userId: target2, displayName: "Ren")
        #expect(social.isBlocked(target2.uppercased()))
        let blockCall = try #require(harness.server.requests.last { $0.resource == "rpc/block_user_v1" })
        #expect(blockCall.canonicalBody == #"{"p_blocked_user_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc"}"#)

        try await social.unblockUser(userId: targetId)
        #expect(!social.isBlocked(targetId))
        let unblockCall = try #require(harness.server.requests.last { $0.resource == "rpc/unblock_user_v1" })
        #expect(unblockCall.canonicalBody == #"{"p_blocked_user_id":"BBBBBBBB-BBBB-4BBB-8BBB-BBBBBBBBBBBB"}"#)

        await harness.service.session.endSession()
        #expect(social.blockedUsers.isEmpty)
        #expect(!social.isBlocked(target2))
    }

    @Test("ClubsStore.removeClubMember posts remove_club_member with p_club_id and p_user_id")
    func removeClubMemberRPCShape() async throws {
        let harness = try ClubsHarness { request in
            switch request.resource {
            case "rpc/remove_club_member":
                return .json(#"{"success":true,"removed":true}"#)
            default:
                return .emptyArray
            }
        }
        defer { Task { await harness.tearDown() } }

        await harness.service.session.applySession(userId: LifecycleFixtures.userA, email: "a@example.com")
        let beforeScope = harness.service.social.friendScopeGeneration
        try await harness.clubs.removeClubMember(clubId: "club-1", userId: "user-2")

        let sent = try #require(harness.server.requests.first { $0.resource == "rpc/remove_club_member" })
        #expect(sent.canonicalBody == #"{"p_club_id":"club-1","p_user_id":"user-2"}"#)
        #expect(harness.service.social.friendScopeGeneration > beforeScope)
    }
}
