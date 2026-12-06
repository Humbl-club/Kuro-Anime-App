import SwiftUI

// MARK: - MANGA DETAIL VIEW
// Routes every manga detail presentation to the editorial `MangaDetailPage`
// (`Kuro/Views/DetailPages/Prototype/MangaDetailSections.swift`).

struct MangaDetailView: View {
    let manga: Manga

    var body: some View {
        MangaDetailPage(manga: manga)
    }
}
