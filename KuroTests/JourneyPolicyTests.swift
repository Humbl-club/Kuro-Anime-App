//
//  JourneyPolicyTests.swift
//  KuroTests
//
//  The navigation contract's pure rules (docs/superpowers/specs/2026-11-02-navigation-contract-design.md
//  §5): journey page identity, the stack rules (push, N5 dedupe pop-to-existing, pop, collapse), the
//  tool-return rule (N7), the deep-link collapse order (N10), the shrinking header's offset → progress
//  (H1/H3), fold memory (F3) and the swipe-back rule (N2).
//

import Testing
import Foundation
import SwiftUI
import KuroCore
@testable import Kuro

@MainActor
@Suite("Navigation contract: journeys, collapse, folds")
struct JourneyPolicyTests {

    // MARK: Fixtures

    private func anime(_ id: Int) throws -> Anime {
        let json = #"{"id":\#(id),"is_adult":false,"genres":[],"created_at":0,"updated_at":0}"#
        return try JSONDecoder().decode(Anime.self, from: Data(json.utf8))
    }

    private func character(_ id: Int) throws -> Character {
        try JSONDecoder().decode(Character.self, from: Data(#"{"id":\#(id)}"#.utf8))
    }

    private func staff(_ id: Int) throws -> Staff {
        try JSONDecoder().decode(Staff.self, from: Data(#"{"id":\#(id)}"#.utf8))
    }

    private func studio(_ id: Int) throws -> Studio {
        try JSONDecoder().decode(Studio.self, from: Data(#"{"id":\#(id)}"#.utf8))
    }

    private func author(_ id: Int) throws -> Author {
        try JSONDecoder().decode(Author.self, from: Data(#"{"id":\#(id)}"#.utf8))
    }

    private func media(_ kind: MediaKind, _ id: Int) -> Media {
        Media(
            id: id, kind: kind, title: "Title \(id)", imageURL: nil, year: "2020",
            displayDescription: "", episodes: kind == .anime ? 12 : nil, chapters: kind == .manga ? 40 : nil,
            rating: nil, genres: nil, statusRaw: nil, formatRaw: nil,
            popularityValue: nil, trendingValue: nil, createdAtValue: nil
        )
    }

    private let a: JourneyPage = .media(MediaRoute(kind: .anime, id: 1))
    private let b: JourneyPage = .media(MediaRoute(kind: .manga, id: 2))
    private let c: JourneyPage = .club(id: "c-3")

    // MARK: Identity

    @Test("Page ids are kind-prefixed; equality is the id only (preloaded == key-only)")
    func identity() throws {
        let lane = AnyJourneyPage(id: "discover:trending", title: "Trending") { EmptyView() }
        let rows: [(page: JourneyPage, id: String)] = [
            (.media(MediaRoute(kind: .anime, id: 7)), "media:anime:7"),
            (.media(MediaRoute(kind: .manga, id: 7)), "media:manga:7"),
            (.club(id: "c-1"), "club:c-1"),
            (.character(try character(5)), "character:5"),
            (.staff(try staff(5)), "staff:5"),
            (.studio(try studio(5)), "studio:5"),
            (.author(try author(5)), "author:5"),
            (.browse, "browse"),
            (.seeAll(lane), "seeAll:discover:trending"),
            (.seasonOverview(lane), "season:discover:trending"),
            (.profileList(lane), "profileList:discover:trending"),
            (.custom(lane), "custom:discover:trending"),
        ]
        for row in rows { #expect(row.page.id == row.id) }
        #expect(Set(rows.map(\.page)).count == rows.count)

        #expect(JourneyPage.media(MediaRoute(anime: try anime(7))) == .media(MediaRoute(kind: .anime, id: 7)))
        #expect(JourneyPage.media(MediaRoute(kind: .anime, id: 7)) != .media(MediaRoute(kind: .manga, id: 7)))
        #expect(JourneyPage.staff(try staff(5)) != .author(try author(5)))
        // A route to a page and the page itself share an id (dedupe across both entry points).
        #expect(AppRoute.page(.club(id: "c-1")).id == AppRoute.club(id: "c-1").id)
    }

    // MARK: Stack rules (N1, N5)

    @Test("Push: onto an empty path, then on top")
    func push() {
        #expect(JourneyPolicy.push(b, root: a, path: []) == [b])
        #expect(JourneyPolicy.push(c, root: a, path: [b]) == [b, c])
        #expect(JourneyPolicy.step(opening: c, root: a, path: [b]) == .push(c))
    }

    @Test("N5: the page on top is never pushed again (double tap, root included)")
    func sameAsTop() {
        #expect(JourneyPolicy.step(opening: a, root: a, path: []) == .none)
        #expect(JourneyPolicy.step(opening: b, root: a, path: [b]) == .none)
        #expect(JourneyPolicy.push(b, root: a, path: [b]) == [b])
    }

    @Test("N5: a page already in the stack pops back to it; the root clears the path")
    func popToExisting() {
        let d: JourneyPage = .browse
        #expect(JourneyPolicy.step(opening: b, root: a, path: [b, c, d]) == .popTo(keep: 1))
        #expect(JourneyPolicy.push(b, root: a, path: [b, c, d]) == [b])
        #expect(JourneyPolicy.step(opening: a, root: a, path: [b, c]) == .popToRoot)
        #expect(JourneyPolicy.push(a, root: a, path: [b, c]).isEmpty)
    }

    @Test("Season ping-pong A → B → A returns to A instead of stacking forever")
    func pingPong() {
        var path: [JourneyPage] = []
        for page in [b, a, b, a, b] { path = JourneyPolicy.push(page, root: a, path: path) }
        #expect(path == [b])
        path = JourneyPolicy.push(c, root: a, path: path)
        path = JourneyPolicy.push(b, root: a, path: path)
        #expect(path == [b])
    }

    @Test("Back pops exactly one level; the root has nothing to pop")
    func pop() {
        #expect(JourneyPolicy.pop([b, c]) == [b])
        #expect(JourneyPolicy.pop([b]).isEmpty)
        #expect(JourneyPolicy.pop([]).isEmpty)
        #expect(JourneyPolicy.top(root: a, path: []) == a)
        #expect(JourneyPolicy.top(root: a, path: [b, c]) == c)
    }

    @Test("Navigator: pages push, double taps don't, an open page is popped to, close collapses")
    func navigator() {
        let navigator = JourneyNavigator(root: a)
        var closed = 0
        navigator.dismissJourney = { closed += 1 }
        navigator.routes.openMedia(MediaRoute(kind: .manga, id: 2))
        navigator.routes.openMedia(MediaRoute(kind: .manga, id: 2))
        navigator.routes.openClub("c-3")
        #expect(navigator.path == [b, c])
        navigator.routes.openPage(b)
        #expect(navigator.path == [b])
        navigator.pop()
        #expect(navigator.path.isEmpty)
        navigator.pop()
        #expect(navigator.path.isEmpty)
        navigator.open(b)
        navigator.close()
        #expect(closed == 1)
    }

    @Test("✕ closes the whole journey, except in a foreign sheet covering it (that sheet closes itself)")
    func closeRule() {
        #expect(JourneyContext.closesJourney(isCovered: false))
        #expect(!JourneyContext.closesJourney(isCovered: true))
        var closed = 0
        var dismissed = 0
        var covered = false
        let context = JourneyContext(isPushed: true, open: { _ in }, pop: {}, close: { closed += 1 },
                                     isCovered: { covered })
        context.closeOrDismiss { dismissed += 1 }
        covered = true
        context.closeOrDismiss { dismissed += 1 }
        #expect(closed == 1 && dismissed == 1)
    }

    @Test("H4: a journey's first page has no pull-to-refresh (pull-down dismisses); pushed and pager pages keep it")
    func pullToRefreshRule() {
        #expect(!JourneyContext.allowsPullToRefresh(inJourney: true, isPushed: false))
        #expect(JourneyContext.allowsPullToRefresh(inJourney: true, isPushed: true))
        #expect(JourneyContext.allowsPullToRefresh(inJourney: false, isPushed: false))
    }

    // MARK: Tools (N7)

    @Test("N7: tools never become pages; a tool leaves the path unchanged and closes back to it")
    func tools() {
        let tracking = AppRoute.trackingEditor(TrackingEditorRequest(media: media(.anime, 1)))
        let addToClub = AppRoute.addToClub(MediaKey(kind: .anime, id: 1))
        #expect(RoutePolicy.journeyPage(for: tracking) == nil)
        #expect(RoutePolicy.journeyPage(for: addToClub) == nil)
        #expect(RoutePolicy.journeyPage(for: .browse) == .browse)
        #expect(RoutePolicy.journeyPage(for: .media(MediaRoute(kind: .anime, id: 1))) == a)

        let navigator = JourneyNavigator(root: a)
        navigator.open(b)
        navigator.open(tracking)
        #expect(navigator.tool?.id == tracking.id)
        #expect(navigator.path == [b])
        navigator.open(tracking)                         // double tap: same tool stays
        #expect(navigator.tool?.id == tracking.id)
        navigator.tool = nil                             // Cancel / Save
        #expect(navigator.path == [b])
        #expect(navigator.top == b)

        // A page opened from inside the host's own tool closes the tool, then pushes.
        navigator.open(addToClub)
        navigator.open(c)
        #expect(navigator.tool == nil)
        #expect(navigator.path == [b, c])
    }

    @Test("Presenter slot: a page opens a new journey, the same page again changes nothing, a tool is a tool")
    func presenterSlot() throws {
        let slot = PresentationSlot()
        slot.routes.openMedia(MediaRoute(kind: .anime, id: 1))
        guard case .journey(let first) = slot.presented else { Issue.record("no journey"); return }
        #expect(first.root == a)
        slot.routes.openMedia(MediaRoute(anime: try anime(1)))
        guard case .journey(let same) = slot.presented else { Issue.record("journey lost"); return }
        #expect(same === first)
        slot.routes.presentAddToClub(MediaKey(kind: .anime, id: 1))
        guard case .tool(let tool) = slot.presented else { Issue.record("no tool"); return }
        #expect(tool.id == "addToClub:anime:1")
    }

    @Test("A presenter inside a journey forwards (push); while a foreign sheet covers it, it presents")
    func presenterForwards() {
        let navigator = JourneyNavigator(root: a)
        let slot = PresentationSlot()
        var covered = false
        slot.journey = JourneyContext(isPushed: false, open: { navigator.open($0) }, pop: {}, close: {},
                                      isCovered: { covered })
        slot.routes.openClub("c-3")
        #expect(navigator.path == [c])
        #expect(slot.presented == nil)
        covered = true
        slot.routes.openMedia(MediaRoute(kind: .manga, id: 2))
        #expect(navigator.path == [c])
        guard case .journey(let shown) = slot.presented else { Issue.record("not presented"); return }
        #expect(shown.root == b)
    }

    // MARK: Deep-link collapse (N10)

    @Test("N10: the onboarding cover finishes first")
    func coverFirst() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.coverOpen = true
        snapshot.openSheets = ["profile"]
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a)) == [.waitForCover])
    }

    @Test("N10: sheets, tool and journey close in order, then the target opens")
    func collapseOrder() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.openSheets = ["profile", "search"]
        snapshot.journeyTop = c
        let steps = NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
        #expect(steps == [.closeSheets(["profile", "search"]), .closeJourney, .openJourney(a)])
        #expect(NavigationCollapsePolicy.needsDismissalWait(steps))

        var toolOnly = NavigationCollapsePolicy.Snapshot()
        toolOnly.rootToolOpen = true
        #expect(NavigationCollapsePolicy.plan(toolOnly, target: .page) == [.closeRootTool, .performPageAction])

        let nothingOpen = NavigationCollapsePolicy.plan(.init(), target: .journey(a))
        #expect(nothingOpen == [.openJourney(a)])
        #expect(!NavigationCollapsePolicy.needsDismissalWait(nothingOpen))
    }

    @Test("N10: a link to the page already on top keeps that journey (only its tool closes)")
    func sameTargetOnTop() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.journeyTop = a
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a)) == [.keepJourney])
        snapshot.journeyToolOpen = true
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a)) == [.closeJourneyTool, .keepJourney])
        snapshot.openSheets = ["profile"]
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
                == [.closeSheets(["profile"]), .closeJourney, .openJourney(a)])
    }

    @Test("N10: a link to the top of a header journey (Search, Profile) keeps it; its tool closes")
    func sameTargetOnTopOfHeaderJourney() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.openSheets = ["search#1"]
        snapshot.sheetJourneyTops = ["search#1": a]
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a)) == [.keepJourney])
        snapshot.sheetJourneyTools = ["search#1"]
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
                == [.closeSheetJourneyTool("search#1"), .keepJourney])
        // A different target still collapses the header journey.
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(b))
                == [.closeSheets(["search#1"]), .openJourney(b)])
        // Another sheet open beside it: no keep.
        snapshot.openSheets = ["clubs.create#2", "search#1"]
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
                == [.closeSheets(["clubs.create#2", "search#1"]), .openJourney(a)])
    }

    @Test("N10: keeping a journey also closes the sheets its pages presented (club settings, providers)")
    func keptJourneyClosesItsPageSheets() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.journeyTop = a
        snapshot.journeySheets = [NavigationCollapsePolicy.rootJourney: ["club.settings#1"]]
        let steps = NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
        #expect(steps == [.closeJourneySheets(["club.settings#1"]), .keepJourney])
        #expect(NavigationCollapsePolicy.needsDismissalWait(steps))
        // A different target closes the whole journey (its sheets go with it).
        #expect(NavigationCollapsePolicy.plan(snapshot, target: .journey(b)) == [.closeJourney, .openJourney(b)])
    }

    @Test("N10: a pager page's own sheet (Clubs → Create) collapses before the target opens")
    func pagerPageSheetCollapses() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.openSheets = ["clubs.create#1"]
        let steps = NavigationCollapsePolicy.plan(snapshot, target: .journey(a))
        #expect(steps == [.closeSheets(["clubs.create#1"]), .openJourney(a)])
        #expect(NavigationCollapsePolicy.needsDismissalWait(steps))
        // Something unregistered over the pager is still dismissed first.
        var foreign = NavigationCollapsePolicy.Snapshot()
        foreign.foreignSheetOpen = true
        let foreignSteps = NavigationCollapsePolicy.plan(foreign, target: .page)
        #expect(foreignSteps == [.closeForeignSheet, .performPageAction])
        #expect(NavigationCollapsePolicy.needsDismissalWait(foreignSteps))
    }

    @Test("N10: a second link during the first link's dismissal waits instead of presenting at once")
    func dismissalInFlightWaits() {
        var snapshot = NavigationCollapsePolicy.Snapshot()
        snapshot.dismissalInFlight = true
        let steps = NavigationCollapsePolicy.plan(snapshot, target: .journey(b))
        #expect(steps == [.awaitDismissalInFlight, .openJourney(b)])
        #expect(NavigationCollapsePolicy.needsDismissalWait(steps))
        #expect(!NavigationCollapsePolicy.needsDismissalWait(NavigationCollapsePolicy.plan(.init(), target: .journey(b))))
    }

    @Test("Coordinator: a second link inside the dismissal window waits, and the last link wins")
    func coordinatorSecondLinkWaits() async throws {
        let navigation = KuroNavigationCoordinator(dismissalDelay: .milliseconds(150))
        var profileOpen = true
        navigation.registerLayer("profile#1", kind: .sheet, isPresented: { profileOpen }, close: { profileOpen = false })
        navigation.collapseThenOpen(a)
        #expect(!profileOpen)
        #expect(navigation.snapshot.dismissalInFlight)
        navigation.collapseThenOpen(b)                // nothing open any more, but the dismissal still runs
        #expect(navigation.journey == nil)            // not presented at once
        try await Task.sleep(for: .milliseconds(400))
        #expect(navigation.journey?.root == b)
        #expect(!navigation.snapshot.dismissalInFlight)
    }

    @Test("Coordinator: a header journey's top and its page's sheets reach the snapshot")
    func coordinatorHeaderJourneySnapshot() {
        let navigation = KuroNavigationCoordinator(dismissalDelay: .zero)
        let search = JourneyNavigator(root: c)
        search.open(a)
        var searchOpen = true
        var settingsOpen = true
        navigation.registerLayer("search#1", kind: .sheet, isPresented: { searchOpen }, close: { searchOpen = false })
        navigation.attachJourney(search, toLayer: "search")
        navigation.registerLayer("detail.providers#9", kind: .sheet, presentedInJourney: ObjectIdentifier(search),
                                 isPresented: { settingsOpen }, close: { settingsOpen = false })
        let snapshot = navigation.snapshot
        #expect(snapshot.openSheets == ["search#1"])
        #expect(snapshot.sheetJourneyTops == ["search#1": a])
        #expect(snapshot.journeySheets == ["search#1": ["detail.providers#9"]])
        navigation.collapseThenOpen(a)
        #expect(searchOpen)                          // kept
        #expect(!settingsOpen)                       // the page's sheet closed
        #expect(search.path == [a])
        navigation.detachJourney(search, fromLayer: "search")
        #expect(navigation.snapshot.sheetJourneyTops.isEmpty)
    }

    @Test("Coordinator: closes registered sheets, then opens the journey; a held link runs after the cover")
    func coordinator() async throws {
        let navigation = KuroNavigationCoordinator(dismissalDelay: .zero)
        var profileOpen = true
        var onboardingOpen = true
        navigation.registerLayer("profile", kind: .sheet, isPresented: { profileOpen }, close: { profileOpen = false })
        navigation.registerLayer("onboarding", kind: .cover, isPresented: { onboardingOpen }, close: { onboardingOpen = false })

        navigation.collapseThenOpen(b)
        #expect(profileOpen)                       // held: the cover finishes first
        #expect(navigation.journey == nil)

        onboardingOpen = false
        navigation.layerDidChange()
        #expect(!profileOpen)
        try await Task.sleep(for: .milliseconds(50))
        #expect(navigation.journey?.root == b)

        // Same page on top: kept (no new journey).
        let kept = navigation.journey
        navigation.collapseThenOpen(b)
        #expect(navigation.journey === kept)

        // A page link: everything collapses, then the action runs.
        var switched = false
        navigation.collapseThen { switched = true }
        #expect(navigation.journey == nil)
        try await Task.sleep(for: .milliseconds(50))
        #expect(switched)
    }

    // MARK: Shrinking header (H1, H3)

    @Test("Offset → progress is clamped 0…1; Reduce Motion snaps half way")
    func collapseProgress() {
        #expect(KuroCollapse.progress(offset: -40, distance: 200) == 0)
        #expect(KuroCollapse.progress(offset: 0, distance: 200) == 0)
        #expect(KuroCollapse.progress(offset: 100, distance: 200) == 0.5)
        #expect(KuroCollapse.progress(offset: 400, distance: 200) == 1)
        #expect(KuroCollapse.progress(offset: 150, start: 100, distance: 100) == 0.5)
        #expect(KuroCollapse.progress(offset: 10, distance: 0) == 1)
        #expect(KuroCollapse.displayProgress(0.3, reduceMotion: false) == 0.3)
        #expect(KuroCollapse.displayProgress(0.3, reduceMotion: true) == 0)
        #expect(KuroCollapse.displayProgress(0.5, reduceMotion: true) == 1)
        #expect(KuroCollapse.keyOpacity(0) == 1)
        #expect(KuroCollapse.keyOpacity(0.49) == 1)
        #expect(KuroCollapse.keyOpacity(0.5) == 0)
        #expect(KuroCollapse.keyOpacity(0.6) == 0)
        #expect(KuroCollapse.keyOpacity(1) == 0)
        #expect(KuroCollapse.barOpacity(0.25) == 0.5)
        #expect(KuroCollapse.barOpacity(0.5) == 1)
        #expect(KuroCollapse.titleOpacity(0.49) == 0)
        #expect(KuroCollapse.titleOpacity(0.5) == 1)
    }

    /// H2 (WCAG 1.4.11): the composited Back / ✕ glyph keeps ≥ 3:1 against what is behind it at EVERY
    /// collapse progress, over dark, mid and light artwork, with and without a material; the compact
    /// bar's title keeps ≥ 4.5:1 wherever it is visible. (Before the fix, white and ink glyphs cross-faded
    /// over a fading disc and bar: about 1:1 near p ≈ 0.3.)
    @Test("H2: chrome glyphs ≥ 3:1 and the bar title ≥ 4.5:1 at every collapse progress")
    func chromeContrastAcrossProgress() throws {
        let ink = try #require(KuroRGB(hex: "#252625"))
        let paper = try #require(KuroRGB(hex: "#F5F5F4"))
        let neutralDisc = try #require(KuroRGB(hex: "#EDEEEC"))
        let white = KuroRGB(1, 1, 1)
        func contrast(_ a: KuroRGB, _ b: KuroRGB) -> Double {
            let (l1, l2) = (max(a.luminance, b.luminance), min(a.luminance, b.luminance))
            return (l1 + 0.05) / (l2 + 0.05)
        }
        let arts = try ["#000000", "#2b3a55", "#808080", "#e8e2c8", "#ffffff"].map { try #require(KuroRGB(hex: $0)) }
        let materials: [ArtworkMaterial?] = [nil, .neutral, .fromHex("#2b3a55"), .fromHex("#e8e2c8"), .fromHex("#c0392b")]
        for step in 0...100 {
            let p = CGFloat(step) / 100
            for art in arts {
                // The bar's paper over the artwork at its opacity.
                let bar = KuroRGB.mix(art, paper, Double(KuroCollapse.barOpacity(p)))
                for material in materials {
                    let disc = material?.base ?? neutralDisc
                    let key = KuroRGB.mix(bar, disc, Double(KuroCollapse.keyOpacity(p)))
                    let glyph = KuroJourneyChromeKey.glyphIsWhite(progress: p, hasMaterial: material != nil) ? white : ink
                    #expect(contrast(glyph, key) >= 3, "glyph at p=\(p) over \(art.hex), material \(material?.base.hex ?? "none")")
                }
                if KuroCollapse.titleOpacity(p) > 0 {
                    let title = KuroRGB.mix(bar, ink, Double(KuroCollapse.titleOpacity(p)))
                    #expect(contrast(title, bar) >= 4.5, "title at p=\(p) over \(art.hex)")
                }
            }
        }
    }

    // MARK: Folds (F2, F3)

    @Test("Fold memory: per page and section, default until toggled, collapse remembered too")
    func foldMemory() {
        let folds = KuroFoldMemory()
        let page = KuroFold.page(kind: "anime", id: 7)
        #expect(!folds.isExpanded(page: page, section: "story"))
        #expect(folds.isExpanded(page: page, section: "songs", defaultExpanded: true))
        folds.setExpanded(true, page: page, section: "story")
        #expect(folds.isExpanded(page: page, section: "story"))
        #expect(!folds.isExpanded(page: KuroFold.page(kind: "manga", id: 7), section: "story"))
        folds.setExpanded(false, page: page, section: "songs")
        #expect(!folds.isExpanded(page: page, section: "songs", defaultExpanded: true))
        let binding = folds.binding(page: page, section: "episodes")
        binding.wrappedValue = true
        #expect(folds.isExpanded(page: page, section: "episodes"))
        #expect(KuroFold.accessibilityValue(expanded: true, german: false) == "Expanded")
        #expect(KuroFold.accessibilityValue(expanded: false, german: true) == "Zugeklappt")
        #expect(KuroFold.animation(reduceMotion: true) == nil)
    }

    // MARK: Swipe-back (N2)

    @Test("Edge swipe-back is allowed whenever there is a page to pop to and no transition runs")
    func popGesture() {
        #expect(!KuroPopGestureDelegate.allowsPop(stackCount: 1, isTransitioning: false))
        #expect(KuroPopGestureDelegate.allowsPop(stackCount: 2, isTransitioning: false))
        #expect(!KuroPopGestureDelegate.allowsPop(stackCount: 3, isTransitioning: true))
    }

    @Test("Root journey sheet allows left-side swipe dismiss only when unstacked and uncovered")
    func rootEdgeDismissGesture() {
        #expect(KuroPopGestureDelegate.allowsRootEdgeDismiss(
            stackCount: 1, isTransitioning: false, hasPresentedSheet: false, isModalInPresentation: false
        ))
        #expect(!KuroPopGestureDelegate.allowsRootEdgeDismiss(
            stackCount: 2, isTransitioning: false, hasPresentedSheet: false, isModalInPresentation: false
        ))
        #expect(!KuroPopGestureDelegate.allowsRootEdgeDismiss(
            stackCount: 1, isTransitioning: true, hasPresentedSheet: false, isModalInPresentation: false
        ))
        #expect(!KuroPopGestureDelegate.allowsRootEdgeDismiss(
            stackCount: 1, isTransitioning: false, hasPresentedSheet: true, isModalInPresentation: false
        ))
        #expect(!KuroPopGestureDelegate.allowsRootEdgeDismiss(
            stackCount: 1, isTransitioning: false, hasPresentedSheet: false, isModalInPresentation: true
        ))
        #expect(KuroPopGestureDelegate.isRootLeftEdgeStart(localX: 0))
        #expect(KuroPopGestureDelegate.isRootLeftEdgeStart(localX: 36))
        #expect(!KuroPopGestureDelegate.isRootLeftEdgeStart(localX: 60))
        #expect(KuroPopGestureDelegate.shouldCommitRootEdgeDismiss(translationX: 68, velocityX: 100))
        #expect(KuroPopGestureDelegate.shouldCommitRootEdgeDismiss(translationX: 30, velocityX: 400))
        #expect(!KuroPopGestureDelegate.shouldCommitRootEdgeDismiss(translationX: 20, velocityX: 150))
        #expect(KuroPopGestureDelegate.rootEdgeDismissDuration(remainingDistance: 350, velocityX: 2800) == 0.14)
        #expect(KuroPopGestureDelegate.rootEdgeDismissDuration(remainingDistance: 320, velocityX: 100) == 0.26)
        #expect(abs(KuroPopGestureDelegate.rootEdgeDismissDuration(remainingDistance: 200, velocityX: 1000) - 0.20) < 0.001)
    }
}
