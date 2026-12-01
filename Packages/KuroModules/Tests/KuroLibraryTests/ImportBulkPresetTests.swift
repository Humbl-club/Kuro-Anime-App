import Foundation
import KuroLibrary
import Testing

@Suite("Import bulk presets")
struct ImportBulkPresetTests {
    private static func item(
        id: String,
        currentStatus: String = "WATCHING",
        currentProgress: Int = 5,
        currentRating: Int? = nil,
        currentNotes: String? = nil,
        incomingStatus: String = "WATCHING",
        incomingProgress: Int = 5,
        incomingRating: Int? = nil,
        incomingNotes: String? = nil,
        incomingLists: [String]? = nil,
        incomingTags: [String]? = nil,
        changedFields: [ImportField]
    ) throws -> ImportReviewItem {
        let payload: [String: Any] = [
            "medium": "anime",
            "external_id": id,
            "media_id": Int(id) ?? 1,
            "title": "Title \(id)",
            "disposition": "changes",
            "changed_fields": changedFields.map(\.rawValue),
            "incoming": [
                "status": incomingStatus,
                "progress": incomingProgress,
                "normalized_rating": incomingRating as Any,
                "notes": incomingNotes as Any,
                "custom_lists": incomingLists as Any,
                "tags": incomingTags as Any,
                "unavailable_fields": []
            ],
            "current": [
                "status": currentStatus,
                "progress": currentProgress,
                "normalized_rating": currentRating as Any,
                "notes": currentNotes as Any,
                "unavailable_fields": []
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        return try JSONDecoder().decode(ImportReviewItem.self, from: data)
    }

    @Test("sourceAhead approves progress advances, missing scores/notes and additive tags without overwriting Kuro edits")
    func sourceAheadPreservesKuroEdits() throws {
        let ahead = try Self.item(
            id: "101",
            currentStatus: "PLANNING",
            currentProgress: 2,
            currentRating: 9,
            currentNotes: "Keep my note",
            incomingStatus: "COMPLETED",
            incomingProgress: 12,
            incomingRating: 7,
            incomingNotes: "Different note",
            incomingTags: ["Classic"],
            changedFields: [.status, .progress, .score, .notes, .tags]
        )
        let behind = try Self.item(
            id: "102",
            currentStatus: "COMPLETED",
            currentProgress: 24,
            currentRating: nil,
            currentNotes: nil,
            incomingStatus: "WATCHING",
            incomingProgress: 10,
            incomingRating: 8,
            incomingNotes: "New note",
            changedFields: [.status, .progress, .score, .notes]
        )

        let aheadMap = ImportBulkPreset.approvedFields(for: .sourceAhead, items: [ahead, behind])
        #expect(aheadMap[ahead.id] == [.status, .progress, .tags])
        #expect(aheadMap[behind.id] == [.score, .notes])

        let allMap = ImportBulkPreset.approvedFields(for: .allChanged, items: [ahead, behind])
        #expect(allMap[ahead.id] == Set(ahead.changedFields))
        #expect(allMap[behind.id] == Set(behind.changedFields))

        let keepMap = ImportBulkPreset.approvedFields(for: .keepAll, items: [ahead, behind])
        #expect(keepMap.isEmpty)
    }
}
