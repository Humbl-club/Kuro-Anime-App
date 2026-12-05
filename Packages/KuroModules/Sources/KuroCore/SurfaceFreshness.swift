import Foundation
import Observation

/// Top-level surfaces whose staleness and pull-to-refresh cooldown are tracked uniformly.
public enum KuroSurfaceID: String, Hashable, Sendable, CaseIterable {
    case home
    case collection
    case discover
    case clubs
    case taste
    case browse
    case search
    case schedule

    /// Surfaces carrying account-scoped or account-personalized rows cleared on session transitions.
    public var isAccountScoped: Bool {
        switch self {
        case .home, .collection, .discover, .clubs, .taste:
            return true
        case .browse, .search, .schedule:
            return false
        }
    }
}

/// Time-to-live for automatic background staleness checks and minimum manual pull-to-refresh interval.
public struct SurfaceFreshnessPolicy: Sendable, Equatable {
    public let staleTTL: TimeInterval
    public let manualCooldown: TimeInterval

    public init(staleTTL: TimeInterval, manualCooldown: TimeInterval) {
        self.staleTTL = staleTTL
        self.manualCooldown = manualCooldown
    }

    public static func defaultPolicy(for surface: KuroSurfaceID) -> SurfaceFreshnessPolicy {
        switch surface {
        case .home:
            return SurfaceFreshnessPolicy(staleTTL: 300, manualCooldown: 15)
        case .collection:
            return SurfaceFreshnessPolicy(staleTTL: 300, manualCooldown: 15)
        case .discover:
            return SurfaceFreshnessPolicy(staleTTL: 900, manualCooldown: 30)
        case .clubs:
            return SurfaceFreshnessPolicy(staleTTL: 120, manualCooldown: 15)
        case .taste:
            return SurfaceFreshnessPolicy(staleTTL: 300, manualCooldown: 15)
        case .browse:
            return SurfaceFreshnessPolicy(staleTTL: 300, manualCooldown: 15)
        case .search:
            return SurfaceFreshnessPolicy(staleTTL: 60, manualCooldown: 10)
        case .schedule:
            return SurfaceFreshnessPolicy(staleTTL: 300, manualCooldown: 30)
        }
    }
}

/// Outcome returned by pull-to-refresh workflows.
public enum KuroRefreshOutcome: Equatable, Sendable {
    case refreshed
    case upToDate
    case failed
}

/// Single session-scoped freshness and pull-to-refresh cooldown ledger across Kuro surfaces.
@MainActor
@Observable
public final class SurfaceFreshnessLedger {
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private let policyForSurface: @Sendable (KuroSurfaceID) -> SurfaceFreshnessPolicy
    private var lastLoadedAt: [KuroSurfaceID: Date] = [:]

    public init(
        now: @escaping @MainActor () -> Date = Date.init,
        policyForSurface: @escaping @Sendable (KuroSurfaceID) -> SurfaceFreshnessPolicy = {
            SurfaceFreshnessPolicy.defaultPolicy(for: $0)
        }
    ) {
        self.now = now
        self.policyForSurface = policyForSurface
    }

    public func markLoaded(_ surface: KuroSurfaceID, at date: Date? = nil) {
        lastLoadedAt[surface] = date ?? now()
    }

    public func lastLoadDate(for surface: KuroSurfaceID) -> Date? {
        lastLoadedAt[surface]
    }

    public func isStale(_ surface: KuroSurfaceID) -> Bool {
        guard let loaded = lastLoadedAt[surface] else { return true }
        let ttl = policyForSurface(surface).staleTTL
        return now().timeIntervalSince(loaded) >= ttl
    }

    public func canManualRefresh(_ surface: KuroSurfaceID) -> Bool {
        guard let loaded = lastLoadedAt[surface] else { return true }
        let cooldown = policyForSurface(surface).manualCooldown
        return now().timeIntervalSince(loaded) >= cooldown
    }

    public func invalidate(_ surface: KuroSurfaceID) {
        lastLoadedAt.removeValue(forKey: surface)
    }

    public func invalidateAll() {
        lastLoadedAt.removeAll()
    }

    public func clearPrivateState() {
        for surface in KuroSurfaceID.allCases where surface.isAccountScoped {
            lastLoadedAt.removeValue(forKey: surface)
        }
    }
}
