import Foundation

/// Pure Maximal Marginal Relevance (MMR) re-ranker for Taste Deck batches.
/// Balances relevance (`rankScore`), genre cluster diversity (`clusterCap` per 12 cards),
/// franchise deduplication (`franchiseCap`), and pairwise Jaccard tag novelty (`lambda`).
nonisolated enum TasteDeckMMR {
    static func rerank(
        _ candidates: [TasteDeckCard],
        limit: Int,
        clusterCapPerTwelve: Int = 4,
        franchiseCap: Int = 1,
        lambda: Double = 0.72
    ) -> [TasteDeckCard] {
        guard limit > 0, !candidates.isEmpty else { return [] }
        let target = min(limit, candidates.count)
        let clusterCap = max(1, (max(target, 1) * max(1, clusterCapPerTwelve)) / 12)
        let maxFranchise = max(1, franchiseCap)

        // Normalize scores into [0, 1] preserving server rank ordering when rankScore is absent.
        let count = Double(max(1, candidates.count - 1))
        let rawScores: [Double] = candidates.enumerated().map { idx, card in
            if let score = card.rankScore, score.isFinite {
                return score
            }
            return candidates.count > 1 ? (1.0 - Double(idx) / count) : 1.0
        }
        let minScore = rawScores.min() ?? 0.0
        let maxScore = rawScores.max() ?? 1.0
        let span = maxScore - minScore
        let normScores: [Double] = rawScores.map { raw in
            guard span > 1e-9 else { return raw > 0 ? 1.0 : 0.0 }
            return max(0.0, min(1.0, (raw - minScore) / span))
        }

        let tagSets: [Set<String>] = candidates.map { card in
            if let tags = card.topTags, !tags.isEmpty {
                return Set(tags.map { $0.lowercased() })
            }
            return Set((card.genres ?? []).map { "genre:\($0.lowercased())" })
        }

        var remaining = Array(candidates.indices)
        var pickedIndices: [Int] = []
        pickedIndices.reserveCapacity(target)
        var clusterCounts: [String: Int] = [:]
        var franchiseCounts: [Int: Int] = [:]

        while pickedIndices.count < target, !remaining.isEmpty {
            var bestPos: Int? = nil
            var bestMMR: Double = -.infinity

            for (pos, idx) in remaining.enumerated() {
                let card = candidates[idx]
                let cluster = (card.cluster?.isEmpty == false ? card.cluster! : fallbackCluster(for: card))
                if clusterCounts[cluster, default: 0] >= clusterCap {
                    continue
                }
                if let fid = card.franchiseId, franchiseCounts[fid, default: 0] >= maxFranchise {
                    continue
                }

                let tags = tagSets[idx]
                var maxOverlap = 0.0
                if !pickedIndices.isEmpty && !tags.isEmpty {
                    for chosenIdx in pickedIndices {
                        let chosenTags = tagSets[chosenIdx]
                        guard !chosenTags.isEmpty else { continue }
                        let intersectionCount = tags.intersection(chosenTags).count
                        if intersectionCount > 0 {
                            let unionCount = tags.count + chosenTags.count - intersectionCount
                            if unionCount > 0 {
                                let jaccard = Double(intersectionCount) / Double(unionCount)
                                if jaccard > maxOverlap { maxOverlap = jaccard }
                            }
                        }
                    }
                }

                let mmr = lambda * normScores[idx] - (1.0 - lambda) * maxOverlap
                if mmr > bestMMR {
                    bestMMR = mmr
                    bestPos = pos
                }
            }

            guard let chosenPos = bestPos else { break }
            let chosenIdx = remaining.remove(at: chosenPos)
            let chosen = candidates[chosenIdx]
            let cluster = (chosen.cluster?.isEmpty == false ? chosen.cluster! : fallbackCluster(for: chosen))
            clusterCounts[cluster, default: 0] += 1
            if let fid = chosen.franchiseId {
                franchiseCounts[fid, default: 0] += 1
            }
            pickedIndices.append(chosenIdx)
        }

        // Backfill deterministically if strict caps starved the batch:
        // Stage 1: relax clusterCap first while still honoring franchiseCap.
        if pickedIndices.count < target {
            var deferred: [Int] = []
            for idx in remaining {
                guard pickedIndices.count < target else { break }
                let fid = candidates[idx].franchiseId
                if let fid, franchiseCounts[fid, default: 0] >= maxFranchise {
                    deferred.append(idx)
                    continue
                }
                if let fid {
                    franchiseCounts[fid, default: 0] += 1
                }
                pickedIndices.append(idx)
            }
            // Stage 2: last resort — relax franchiseCap only if unique franchises still starved the batch.
            for idx in deferred where pickedIndices.count < target {
                pickedIndices.append(idx)
            }
        }

        return pickedIndices.map { candidates[$0] }
    }

    private static func fallbackCluster(for card: TasteDeckCard) -> String {
        guard let genres = card.genres, !genres.isEmpty else { return "drama" }
        let lowered = Set(genres.map { $0.lowercased() })
        if lowered.contains("sci-fi") || lowered.contains("mecha") { return "scifi" }
        if lowered.contains("horror") || lowered.contains("thriller") || lowered.contains("psychological") { return "dark" }
        if lowered.contains("action") || lowered.contains("sports") { return "action" }
        if lowered.contains("comedy") || lowered.contains("slice of life") { return "comedy" }
        if lowered.contains("fantasy") || lowered.contains("adventure") { return "fantasy" }
        return "drama"
    }
}
