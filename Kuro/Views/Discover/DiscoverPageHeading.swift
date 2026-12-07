import SwiftUI

// MARK: - Page section heading (Discover + Clubs redesign §4, §12.3; Home grammar G§4)
// Home's "Coming up." heading as a Discover-local view: the title in SF 24 (22 compact) semibold,
// tracking −0.85, ink, a VoiceOver header; the summary on the right in SF 10 (9 compact)
// `HomeInk.calendarSummary` #656C66, on the first baseline, 9 pt apart. When the two do not fit on
// one line (a long title, German, accessibility sizes) the summary stacks under the title. The
// Clubs lane builds `ClubPageHeading` with the same values; the integrator may fold both into one
// shared view (§12.3). Values copied from `HomeCalendarCard.swift:78-113`.

struct DiscoverPageHeading: View {
    let title: String
    var summary: String? = nil
    var compact: Bool = false
    /// The summary is the NEW marker ("● 3 new since Tue", usability spec §5.6): the 5 pt ink dot leads it.
    var marksNew: Bool = false

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stacked
        } else {
            // A long title ("Manga new to you.", "Because you loved Frieren.") keeps its one line and
            // the summary steps under it, instead of the title wrapping beside the summary.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    titleText.fixedSize(horizontal: true, vertical: false)
                    if let summary, !summary.isEmpty {
                        Spacer(minLength: 0)
                        summaryText(summary, alignment: .trailing)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                stacked
            }
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 4) {
            titleText
            if let summary, !summary.isEmpty { summaryText(summary, alignment: .leading) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var titleText: some View {
        Text(title)
            .font(.kuroCustom(compact ? 22 : 24, weight: .semibold, relativeTo: .title2, maxSize: 40))
            .tracking(-0.85)
            .foregroundStyle(Color.kuroInk)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func summaryText(_ summary: String, alignment: TextAlignment) -> some View {
        HStack(alignment: .center, spacing: 5) {
            if marksNew {
                Circle().fill(Color.kuroInk.opacity(0.7)).frame(width: 5, height: 5).accessibilityHidden(true)
            }
            Text(summary)
                .font(.kuroCustom(compact ? 9 : 10, relativeTo: .caption2, maxSize: 20))
                .monospacedDigit()
                .foregroundStyle(HomeInk.calendarSummary)
                .multilineTextAlignment(alignment)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A section's purpose (R1, usability spec §5.6): one question in 12 pt `kuroMuted`, at most two lines,
/// 6 pt under the heading and 14 pt above the content.
struct DiscoverPurposeLine: View {
    let text: String

    var body: some View {
        Text(KuroCardText.balancedHeadline(text))
            .font(.kuroCustom(12, relativeTo: .footnote, maxSize: 24))
            .foregroundStyle(Color.kuroMuted)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, DiscoverIssueLayout.headingToPurpose)
            .padding(.bottom, DiscoverIssueLayout.purposeToContent)
    }
}

/// The section heading block: optional top hairline rule, heading with top-right "See all ›" or NEW marker,
/// and the editorial purpose line.
struct DiscoverSectionHeader: View {
    let title: String
    let purpose: String?
    let newMarker: String?
    let compact: Bool
    var showDivider: Bool = true
    var seeAllTitle: String? = nil
    var seeAllSpoken: String? = nil
    var onSeeAll: (() -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showDivider {
                Rectangle()
                    .fill(Color.kuroHairline)
                    .frame(height: 0.5)
                    .padding(.bottom, 16)
            }
            if let seeAllTitle, let onSeeAll {
                headingWithSeeAll(seeAllTitle: seeAllTitle, onSeeAll: onSeeAll)
                if let newMarker, !newMarker.isEmpty {
                    newMarkerBadge(newMarker)
                        .padding(.top, 4)
                }
            } else {
                DiscoverPageHeading(title: title, summary: newMarker, compact: compact, marksNew: newMarker != nil)
            }
            if let purpose, !purpose.isEmpty {
                DiscoverPurposeLine(text: purpose)
            }
        }
    }

    @ViewBuilder
    private func headingWithSeeAll(seeAllTitle: String, onSeeAll: @escaping () -> Void) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                titleLabel
                seeAllButton(seeAllTitle: seeAllTitle, alignment: .leading, action: onSeeAll)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    titleLabel
                    Spacer(minLength: 8)
                    seeAllButton(seeAllTitle: seeAllTitle, alignment: .trailing, action: onSeeAll)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    titleLabel
                    seeAllButton(seeAllTitle: seeAllTitle, alignment: .leading, action: onSeeAll)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var titleLabel: some View {
        Text(title)
            .font(.kuroCustom(compact ? 22 : 24, weight: .semibold, relativeTo: .title2, maxSize: 40))
            .tracking(-0.85)
            .foregroundStyle(Color.kuroInk)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func seeAllButton(seeAllTitle: String, alignment: Alignment, action: @escaping () -> Void) -> some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            action()
        } label: {
            Text(seeAllTitle)
                .font(.kuroCustom(12, weight: .medium, relativeTo: .footnote, maxSize: 24))
                .monospacedDigit()
                .foregroundStyle(Color.kuroInkSecondary)
                .frame(minHeight: 44, alignment: alignment)
                .contentShape(Rectangle())
        }
        .buttonStyle(HomeContactStyle())
        .accessibilityLabel(seeAllSpoken ?? seeAllTitle)
    }

    private func newMarkerBadge(_ marker: String) -> some View {
        HStack(alignment: .center, spacing: 5) {
            Circle()
                .fill(Color.kuroInk.opacity(0.7))
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(marker)
                .font(.kuroCustom(compact ? 9 : 10, relativeTo: .caption2, maxSize: 20))
                .monospacedDigit()
                .foregroundStyle(HomeInk.calendarSummary)
        }
    }
}

/// The section's quiet text action ("See all 8 ›"): 13 pt medium ink in a 44 pt target.
struct DiscoverTextAction: View {
    let title: String
    let spoken: String
    let action: () -> Void

    var body: some View {
        Button {
            KuroAccessibility.impactHaptic(.light)
            action()
        } label: {
            Text(title)
                .font(.kuroCustom(13, weight: .medium, relativeTo: .footnote, maxSize: 26))
                .monospacedDigit()
                .foregroundStyle(Color.kuroInk)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(HomeContactStyle())
        .accessibilityLabel(spoken)
    }
}
