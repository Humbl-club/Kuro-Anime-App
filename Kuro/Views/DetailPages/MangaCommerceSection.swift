import SwiftUI

// MARK: - Physical Manga Commerce Section (Wave 5: Thalia primary, Amazon secondary)
// Calm monochrome editorial hairline grammar matching `DetailWhereToWatchSection`.
// Mandatory UWG § 5a "Anzeige · Affiliate" disclosure visible above the merchant links.

struct MangaCommerceSection: View {
    let payload: MangaCommercePayload
    let onSelectOffer: (MangaCommerceOffer, URL) -> Void

    private var german: Bool { KuroLocale.isGerman }

    var body: some View {
        let validOffers = payload.offers.compactMap { offer -> (MangaCommerceOffer, URL)? in
            guard let url = MangaCommerceURLBuilder.validatedURL(offer.url) else { return nil }
            return (offer, url)
        }
        if !validOffers.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                headerRow
                    .padding(.bottom, payload.edition == nil ? 8 : 4)

                if let edition = payload.edition {
                    Text(edition.summaryLine(german: german))
                        .font(.detailSF(10.5, relativeTo: .footnote))
                        .foregroundStyle(DetailInk.creditRole)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 10)
                }

                Rectangle()
                    .fill(DetailInk.creditRule)
                    .frame(height: 1)

                ForEach(validOffers, id: \.0.id) { offer, url in
                    Button {
                        KuroAccessibility.impactHaptic(.light)
                        onSelectOffer(offer, url)
                    } label: {
                        offerRow(offer)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(accessibilityLabel(for: offer))
                    .accessibilityHint(KuroLocale.text(
                        "Opens external bookstore link.",
                        "Öffnet den externen Buchhandels-Link."
                    ))
                }

                Text(KuroLocale.text(
                    "Affiliate links. Purchases support Kuro at no extra cost.",
                    "Affiliate-Links. Einkäufe unterstützen Kuro ohne Mehrkosten."
                ))
                .font(.detailSF(9, relativeTo: .caption2))
                .foregroundStyle(DetailInk.note)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8)
            }
            .padding(.top, 28)
            .accessibilityElement(children: .contain)
        }
    }

    private var headerRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                headingText.fixedSize()
                Spacer(minLength: 8)
                disclosureTag
            }
            VStack(alignment: .leading, spacing: 4) {
                headingText.fixedSize(horizontal: false, vertical: true)
                disclosureTag
            }
        }
    }

    private var headingText: some View {
        Text(KuroLocale.text("Buy in print.", "Als Buch kaufen."))
            .font(.detailSF(17, .semibold, relativeTo: .title3))
            .tracking(-0.4)
            .foregroundStyle(Color.kuroInk)
            .detailLineHeight(17 * 1.4, size: 17, relativeTo: .title3)
            .accessibilityAddTraits(.isHeader)
    }

    private var disclosureTag: some View {
        Text(payload.disclosure.text(german: german))
            .font(.detailSF(9.5, .medium, relativeTo: .caption2))
            .foregroundStyle(DetailInk.creditRole)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(Color.kuroControlFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(DetailInk.creditRule, lineWidth: 1)
            )
            .lineLimit(1)
    }

    private func offerRow(_ offer: MangaCommerceOffer) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(offer.displayName)
                    .font(.detailSF(12.5, offer.isPrimary ? .semibold : .medium, relativeTo: .subheadline))
                    .foregroundStyle(Color.kuroInk)
                    .lineLimit(1)
                Text(subtitle(for: offer))
                    .font(.detailSF(10.5, relativeTo: .footnote))
                    .foregroundStyle(DetailInk.creditRole)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if offer.isPrimary {
                    Text(KuroLocale.text("Bookstore", "Buchhandel"))
                        .font(.detailSF(10, .semibold, relativeTo: .caption2))
                        .foregroundStyle(Color.kuroInk)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.kuroWhite)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.kuroKeyRim, lineWidth: 1)
                        )
                        .lineLimit(1)
                }
                Image(systemName: "arrow.up.right")
                    .font(.detailSF(11.5, .medium, relativeTo: .footnote))
                    .foregroundStyle(Color.kuroInk)
            }
        }
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle().fill(DetailInk.creditRule).frame(height: 1)
        }
    }

    private func subtitle(for offer: MangaCommerceOffer) -> String {
        if offer.isISBNMatch, let vol = payload.edition?.volumeNumber {
            return german ? "Band \(vol) · Deutsche Ausgabe" : "Vol. \(vol) · German print edition"
        }
        if offer.isISBNMatch {
            return german ? "Deutsche Print-Ausgabe · ISBN" : "German print edition · ISBN"
        }
        if offer.merchantSlug.hasPrefix("thalia") {
            let domain = offer.merchantSlug == "thalia_at" ? "thalia.at" : "thalia.de"
            return german ? "Print-Suche auf \(domain)" : "Search print on \(domain)"
        }
        return german ? "Taschenbuch auf amazon.de" : "Paperback on amazon.de"
    }

    private func accessibilityLabel(for offer: MangaCommerceOffer) -> String {
        "\(offer.displayName), \(subtitle(for: offer)), \(payload.disclosure.text(german: german))"
    }
}
