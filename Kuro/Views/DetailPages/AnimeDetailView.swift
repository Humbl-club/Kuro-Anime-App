import SwiftUI

// MARK: - ANIME DETAIL VIEW
// Routes every anime detail presentation to the editorial `AnimeDetailPage`
// (`Kuro/Views/DetailPages/Prototype/AnimeDetailSections.swift`).

struct AnimeDetailView: View {
    let anime: Anime

    var body: some View {
        AnimeDetailPage(anime: anime)
    }
}
