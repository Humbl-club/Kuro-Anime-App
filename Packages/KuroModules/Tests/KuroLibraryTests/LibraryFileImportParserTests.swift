import Foundation
import Testing
@testable import KuroLibrary

@Suite("Gate L5: File-first MAL XML, JSON, and CSV import independence")
struct LibraryFileImportParserTests {
    @Test("Parses MAL XML without any OAuth or network dependency")
    func parsesMALXML() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <myanimelist>
          <anime>
            <series_animedb_id>52991</series_animedb_id>
            <series_title><![CDATA[Sousou no Frieren]]></series_title>
            <my_watched_episodes>28</my_watched_episodes>
            <my_score>10</my_score>
            <my_status>Completed</my_status>
          </anime>
        </myanimelist>
        """
        let items = try LibraryFileImportParser.parse(Data(xml.utf8), filename: "export.xml")
        #expect(items.count == 1)
        #expect(items[0].medium == "anime")
        #expect(items[0].externalId == "52991")
        #expect(items[0].status == "completed")
        #expect(items[0].progress == 28)
        #expect(items[0].scoreRaw == "10")
    }

    @Test("Parses Kuro JSON export format and generic JSON arrays")
    func parsesJSONExports() throws {
        let json = """
        {
          "version": 1,
          "entries": [
            {
              "kind": "anime",
              "mal_id": 52991,
              "title": "Frieren",
              "status": "COMPLETED",
              "progress": 28,
              "rating": 10,
              "tags": ["Fantasy", "Journey"]
            },
            {
              "kind": "manga",
              "mal_id": 126287,
              "title": "Sousou no Frieren",
              "status": "CURRENT",
              "progress": 130,
              "volumes_progress": 13,
              "rating": 9,
              "notes": "Favorite print edition"
            }
          ]
        }
        """
        let items = try LibraryFileImportParser.parse(Data(json.utf8), filename: "kuro-export.json")
        #expect(items.count == 2)
        #expect(items[0].medium == "anime")
        #expect(items[0].externalId == "52991")
        #expect(items[0].status == "completed")
        #expect(items[0].tags == ["Fantasy", "Journey"])
        #expect(items[1].medium == "manga")
        #expect(items[1].externalId == "126287")
        #expect(items[1].status == "reading")
        #expect(items[1].volumesProgress == 13)
        #expect(items[1].notes == "Favorite print edition")
    }

    @Test("Parses UTF-8 BOM RFC 4180 CSV exports with quoted commas and semicolons")
    func parsesCSVExports() throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let csv = """
        kind,kuro_id,mal_id,title,status,progress,volumes_progress,rating,notes,tags\r
        anime,10,52991,"Frieren, Beyond Journey's End",COMPLETED,28,,10,"Loved ""this"" show","Fantasy; Calm"\r
        manga,20,126287,Vagabond,CURRENT,120,14,10,,Seinen\r
        """
        var data = bom
        data.append(Data(csv.utf8))
        let items = try LibraryFileImportParser.parse(data, filename: "library.csv")
        #expect(items.count == 2)
        #expect(items[0].sourceTitle == "Frieren, Beyond Journey's End")
        #expect(items[0].notes == "Loved \"this\" show")
        #expect(items[0].tags == ["Fantasy", "Calm"])
        #expect(items[1].medium == "manga")
        #expect(items[1].volumesProgress == 14)
    }

    @Test("Rejects empty, malformed, and unclosed-quote files cleanly")
    func rejectsInvalidInputs() {
        #expect(throws: MALExportError.malformed) {
            _ = try LibraryFileImportParser.parse(Data(), filename: "empty.csv")
        }
        #expect(throws: MALExportError.malformed) {
            _ = try LibraryFileImportParser.parse(Data("{bad json".utf8), filename: "broken.json")
        }
        #expect(throws: MALExportError.malformed) {
            _ = try LibraryFileImportParser.parse(Data("title,status\n\"unclosed,CURRENT".utf8), filename: "bad.csv")
        }
    }

    @Test("Parses Kuro JSON export object dates, kuro:<id> / bounded title:<slug> IDs, and marks absent fields unavailable")
    func parsesKuroExportDatesAndUnavailableFields() throws {
        let longTitle = String(repeating: "Frieren ", count: 20).trimmingCharacters(in: .whitespaces)
        let json = """
        {
          "format": "kuro-library-export",
          "version": 1,
          "entries": [
            {
              "kind": "anime",
              "kuro_id": 42,
              "mal_id": null,
              "title": "Steins;Gate",
              "status": "COMPLETED",
              "progress": 24,
              "started_on": { "raw": "2019-04", "precision": "month" },
              "finished_on": { "raw": "2019-05-01", "precision": "day" }
            },
            {
              "kind": "manga",
              "title": "\(longTitle)",
              "status": "CURRENT"
            }
          ]
        }
        """
        let items = try LibraryFileImportParser.parse(Data(json.utf8), filename: "kuro-library.json")
        #expect(items.count == 2)
        #expect(items[0].externalId == "kuro:42")
        #expect(items[0].startedRaw == "2019-04")
        #expect(items[0].finishedRaw == "2019-05-01")
        #expect(items[0].unavailableFields.contains("score"))
        #expect(items[0].unavailableFields.contains("notes"))

        #expect(items[1].externalId.hasPrefix("title:"))
        #expect(items[1].externalId.count <= 100)
        #expect(items[1].unavailableFields.isSuperset(of: ["score", "notes", "started_raw", "finished_raw", "volumes_progress"]))

        let sparseCSV = "title,status,progress\nCowboy Bebop,COMPLETED,26\n"
        let csvItems = try LibraryFileImportParser.parse(Data(sparseCSV.utf8), filename: "simple.csv")
        #expect(csvItems.count == 1)
        #expect(csvItems[0].externalId == "title:cowboy bebop")
        #expect(csvItems[0].unavailableFields.isSuperset(of: ["score", "notes", "started_raw", "finished_raw"]))
    }
}
