import Foundation
import KuroCore
import Synchronization
import Testing

@MainActor
@Suite("Surface freshness & pull-to-refresh cooldowns")
struct SurfaceFreshnessTests {
    @Test("Account-scoped classification matches public vs private surfaces")
    func accountScopedClassification() {
        let scoped: [KuroSurfaceID] = [.home, .collection, .discover, .clubs, .taste]
        let publicSurfaces: [KuroSurfaceID] = [.browse, .search, .schedule]
        for surface in scoped {
            #expect(surface.isAccountScoped, "\(surface.rawValue) must be account-scoped")
        }
        for surface in publicSurfaces {
            #expect(!surface.isAccountScoped, "\(surface.rawValue) must stay public")
        }
    }

    @Test("Manual refresh cooldown and stale TTL advance deterministically with clock")
    func cooldownAndStaleness() {
        let clock = Mutex(Date(timeIntervalSince1970: 1_700_000_000))
        let ledger = SurfaceFreshnessLedger(now: { clock.withLock { $0 } })

        // Unloaded surfaces start stale and manually refreshable.
        #expect(ledger.isStale(.discover))
        #expect(ledger.canManualRefresh(.discover))
        #expect(ledger.lastLoadDate(for: .discover) == nil)

        ledger.markLoaded(.discover)
        #expect(!ledger.isStale(.discover))
        #expect(!ledger.canManualRefresh(.discover))

        // Inside 30s Discover manual cooldown (and well within 900s stale TTL).
        clock.withLock { $0.addTimeInterval(20) }
        #expect(!ledger.canManualRefresh(.discover))
        #expect(!ledger.isStale(.discover))

        // Past 30s manual cooldown, still fresh (< 900s stale TTL).
        clock.withLock { $0.addTimeInterval(15) } // t + 35s
        #expect(ledger.canManualRefresh(.discover))
        #expect(!ledger.isStale(.discover))

        // Past 900s stale TTL.
        clock.withLock { $0.addTimeInterval(870) } // t + 905s
        #expect(ledger.isStale(.discover))
        #expect(ledger.canManualRefresh(.discover))
    }

    @Test("clearPrivateState resets account-scoped surfaces while preserving public ones")
    func clearPrivateStatePreservesPublicSurfaces() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let ledger = SurfaceFreshnessLedger(now: { now })
        for surface in KuroSurfaceID.allCases {
            ledger.markLoaded(surface, at: now)
        }

        ledger.clearPrivateState()

        #expect(ledger.lastLoadDate(for: .home) == nil)
        #expect(ledger.lastLoadDate(for: .collection) == nil)
        #expect(ledger.lastLoadDate(for: .discover) == nil)
        #expect(ledger.lastLoadDate(for: .clubs) == nil)
        #expect(ledger.lastLoadDate(for: .taste) == nil)

        #expect(ledger.lastLoadDate(for: .browse) == now)
        #expect(ledger.lastLoadDate(for: .search) == now)
        #expect(ledger.lastLoadDate(for: .schedule) == now)

        ledger.invalidate(.search)
        #expect(ledger.lastLoadDate(for: .search) == nil)
        ledger.invalidateAll()
        #expect(ledger.lastLoadDate(for: .browse) == nil)
    }
}
