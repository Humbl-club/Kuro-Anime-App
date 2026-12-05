//
//  KuroApp.swift
//  Kuro
//
//  Created by Max Dev on 29.09.25.
//

@preconcurrency import CoreSpotlight
import KuroCore
import KuroLibrary
import SwiftUI

@main
struct KuroApp: App {
    /// Installs the notification delegate before launch finishes (a tap that launched the app is seen).
    @UIApplicationDelegateAdaptor(KuroAppDelegate.self) private var appDelegate
    @State private var identity = AppComposition.shared.identity
    @State private var guest = AppComposition.shared.guest
    @State private var auth = AppComposition.shared.auth
    @State private var session = AppComposition.shared.session
    @State private var library = AppComposition.shared.library
    @State private var libraryActions = AppComposition.shared.libraryActions
    @State private var home = AppComposition.shared.home
    @State private var catalog = AppComposition.shared.catalog
    @State private var search = AppComposition.shared.search
    @State private var discovery = AppComposition.shared.discovery
    @State private var recommendations = AppComposition.shared.recommendations
    @State private var releases = AppComposition.shared.releases
    @State private var social = AppComposition.shared.social
    @State private var availability = AppComposition.shared.availability
    @State private var clubs = AppComposition.shared.clubs
    @State private var collection = AppComposition.shared.collection
    @State private var upNext = AppComposition.shared.upNext
    @State private var libraryTags = AppComposition.shared.libraryTags
    @State private var customLists = AppComposition.shared.customLists
    @State private var imports = AppComposition.shared.imports
    @State private var concierge = AppComposition.shared.concierge
    @State private var taste = AppComposition.shared.taste
    @State private var deviceIntelligence = AppComposition.shared.deviceIntelligence
    @State private var support = AppComposition.shared.support
    @State private var libraryExport = AppComposition.shared.libraryExport
    @State private var banner = AppComposition.shared.banner
    @State private var flags = AppComposition.shared.flags
    @State private var interactionTelemetry = AppComposition.shared.interactionTelemetry
    @State private var outboundLinks = AppComposition.shared.outboundLinks
    @State private var artworkMaterials = AppComposition.shared.artworkMaterials
    @State private var songPreview = AppComposition.shared.songPreview
    @State private var widgets = AppComposition.shared.widgets
    @State private var notificationLinks = AppComposition.shared.notificationLinks
    @State private var pushTokens = AppComposition.shared.pushTokens
    @State private var spotlight = AppComposition.shared.spotlight
    @State private var freshness = AppComposition.shared.freshness
    @State private var networkMonitor = AppComposition.shared.networkMonitor
    @State private var pendingDeepLink: DeepLink? = nil
    @State private var lastBackgroundedAt: Date? = nil
    @Environment(\.scenePhase) private var scenePhase

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--kuro-skip-auth") {
            // The preview session has no user id: onboarding falls back to the device-level key.
            UserDefaults.standard.set(true, forKey: OnboardingCompletion.legacyDeviceKey)
        }
        #endif
        // Make image loading feel instant when revisiting screens.
        // AsyncImage uses URLSession/URLCache under the hood; we also leverage this in ImagePipeline.
        let mem = 64 * 1024 * 1024
        let disk = 256 * 1024 * 1024
        URLCache.shared = URLCache(memoryCapacity: mem, diskCapacity: disk, diskPath: "kuro_url_cache")
    }

    var body: some Scene {
        WindowGroup {
            RootView(pendingDeepLink: $pendingDeepLink)
                .environment(identity)
                .environment(guest)
                .environment(auth)
                .environment(session)
                .environment(library)
                .environment(libraryActions)
                .environment(home)
                .environment(catalog)
                .environment(search)
                .environment(discovery)
                .environment(recommendations)
                .environment(releases)
                .environment(social)
                .environment(availability)
                .environment(clubs)
                .environment(collection)
                .environment(upNext)
                .environment(libraryTags)
                .environment(customLists)
                .environment(imports)
                .environment(concierge)
                .environment(taste)
                .environment(deviceIntelligence)
                .environment(support)
                .environment(libraryExport)
                .environment(banner)
                .environment(flags)
                .environment(interactionTelemetry)
                .environment(outboundLinks)
                .environment(artworkMaterials)
                .environment(songPreview)
                .environment(pushTokens)
                .environment(spotlight)
                .environment(freshness)
                .environment(networkMonitor)
                // The current design system is light-first (black-on-white editorial).
                // Until we have a full dark palette, keep system appearance stable.
                .preferredColorScheme(.light)
                .onOpenURL { url in
                    guard identity.configError == nil else { return }
                    if let link = DeepLink.from(url: url) {
                        // Auth callbacks are handled immediately at the app level (before the auth
                        // gate), not passed to ContentView. The funnel decides whether the link may
                        // be applied (pending flow on this device, PKCE exchange; spec D12).
                        if case .authCallback(let payload) = link {
                            Task { await session.handleAuthCallback(payload) }
                        } else {
                            pendingDeepLink = link
                        }
                    }
                }
                .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { userActivity in
                    guard identity.configError == nil,
                          let url = userActivity.webpageURL,
                          let link = DeepLink.from(url: url) else { return }
                    // Universal links never route into authCallback (strictly kuro:// only).
                    guard case .authCallback = link else {
                        pendingDeepLink = link
                        return
                    }
                }
                .onContinueUserActivity(CSSearchableItemActionType) { userActivity in
                    guard identity.configError == nil,
                          let identifier = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                          let link = KuroSpotlightIndexer.deepLink(fromSpotlightIdentifier: identifier) else { return }
                    pendingDeepLink = link
                }
                .onChange(of: networkMonitor.isConnected) { _, connected in
                    if connected,identity.isAuthenticated {
                        // Permission signals missed while offline are not replayed by Realtime.
                        // Erase private copies before re-reading under current memberships.
                        clubs.invalidateSharedDisclosure()
                        Task { await home.drain() }
                    }
                }
                .onChange(of: scenePhase) { _, newPhase in
                    if newPhase == .active {
                        guard identity.configError == nil, identity.isAuthenticated else { return }
                        widgets.appDidBecomeActive()
                        let returnedAfterLongBackground = lastBackgroundedAt.map { Date().timeIntervalSince($0) >= 60 } ?? false
                        if returnedAfterLongBackground {
                            lastBackgroundedAt = nil
                            Task {
                                await session.refreshSessionIfNeeded()
                                await home.restorePendingProjection()
                                await home.drain()
                                await clubs.refreshMyClubsIfStale()
                                await releases.refreshReleaseNotifications()
                            }
                            pushTokens.refreshOptInState()
                            spotlight.syncFromCurrentGraph(library: library, collection: collection, home: home, catalog: catalog)
                        } else {
                            Task { await home.drain() }
                        }
                    } else if newPhase == .background {
                        lastBackgroundedAt = Date()
                        widgets.appWillResignActive()
                    }
                }
                // A tapped release notification opens its title journey exactly like a `kuro://` link
                // (navigation contract N10); cold start: routed once the scene is up.
                .onChange(of: notificationLinks.pendingURL, initial: true) { _, url in
                    guard url != nil, identity.configError == nil,
                          let next = notificationLinks.take(), let link = DeepLink.from(url: next) else { return }
                    pendingDeepLink = link
                }
        }
    }
}

private struct RootView: View {
    @Binding var pendingDeepLink: DeepLink?
    @Environment(IdentityStore.self) private var identity
    @Environment(GuestSession.self) private var guest
    @Environment(NetworkMonitor.self) private var networkMonitor

    var body: some View {
        VStack(spacing: 0) {
            if !networkMonitor.isConnected {
                Text(KuroLocale.text("Offline", "Offline"))
                    .font(.kuroCaption(weight: .medium))
                    .tracking(1.2)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.kuroInkSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                    .background(Color.kuroCanvasQuiet)
            }

            Group {
                switch guest.presentation {
                case .configError:
                    ZStack {
                        Color.kuroCanvasPage.ignoresSafeArea()
                        VStack(spacing: 16) {
                            KuroWordmark()
                            Text(KuroLocale.text("Configuration error", "Konfigurationsfehler"))
                                .font(.kuroTitle())
                                .foregroundStyle(Color.kuroInk)
                                .accessibilityAddTraits(.isHeader)
                            Text(identity.configError ?? "")
                                .font(.kuroMeta())
                                .foregroundStyle(Color.kuroInkSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                    }
                case .bootstrapping:
                    // The branded page loader (spec §5.4: launch and bootstrap), on the same white page as
                    // the launch overlay, so launch → bootstrap reads as one surface.
                    ZStack {
                        Color.kuroCanvasPage.ignoresSafeArea()
                        KuroLoadingView(scope: .page)
                    }
                case .setPassword:
                    // A password-reset link signed this account in: a new password comes first (D12).
                    AuthSetPasswordView()
                case .signedIn:
                    // The signed-in subtree's identity is the account: a direct A-to-B switch rebuilds it, so no
                    // A drafts, conversations, selections or tasks survive (a same-user token refresh keeps the id).
                    ContentView(pendingDeepLink: $pendingDeepLink)
                        .id(identity.currentUserId ?? "")
                case .guest:
                    // W5 (behind `guest_browsing_v1`): the normal pager with invitation pages and sign-up sheets.
                    ContentView(pendingDeepLink: $pendingDeepLink)
                        .id("guest")
                case .authWall:
                    AuthView()
                }
            }
            .frame(maxHeight: .infinity)
        }
        .onChange(of: networkMonitor.isConnected) { _, connected in
            if connected {
                ConciergeAnalytics.shared.flushIfNeeded()
            }
        }
        .task {
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.didReceiveMemoryWarningNotification
            ).map({ _ in () }) {
                AppComposition.shared.memoryPressure.trimCachesForMemoryPressure()
            }
        }
    }
}
