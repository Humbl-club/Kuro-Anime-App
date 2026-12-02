import Compression
import Foundation
import KuroLibrary
import Testing

@Suite("MAL export parser: manga element names")
struct MALExportParserTests {
    private static func document(_ rows: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <myanimelist>
          <myinfo><user_export_type>2</user_export_type></myinfo>
        \(rows)
        </myanimelist>
        """.utf8)
    }

    /// A row shaped like a MyAnimeList manga export: `manga_mangadb_id` and `manga_title`, plus elements the
    /// parser does not read.
    @Test func parsesARowShapedLikeARealMangaExport() throws {
        let items = try MALExportParser.parse(Self.document("""
          <manga>
            <manga_mangadb_id>2</manga_mangadb_id>
            <manga_title><![CDATA[Berserk]]></manga_title>
            <manga_volumes>0</manga_volumes>
            <manga_chapters>0</manga_chapters>
            <my_id>0</my_id>
            <my_read_volumes>4</my_read_volumes>
            <my_read_chapters>37</my_read_chapters>
            <my_start_date>2024-03-00</my_start_date>
            <my_finish_date>0000-00-00</my_finish_date>
            <my_score>9</my_score>
            <my_status>Reading</my_status>
            <update_on_import>1</update_on_import>
          </manga>
        """))
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(item.medium == "manga" && item.externalId == "2")
        #expect(item.sourceTitle == "Berserk")
        #expect(item.status == "reading" && item.progress == 37 && item.volumesProgress == 4)
        #expect(item.scoreRaw == "9")
        #expect(item.startedRaw == "2024-03-00" && item.finishedRaw == nil)
    }

    @Test func stillParsesTheOlderSeriesMangaElements() throws {
        let items = try MALExportParser.parse(Self.document("""
          <manga>
            <series_mangadb_id>42</series_mangadb_id>
            <series_title>Old Shape</series_title>
            <my_read_chapters>3</my_read_chapters>
            <my_status>Completed</my_status>
          </manga>
        """))
        let item = try #require(items.first)
        #expect(item.externalId == "42" && item.sourceTitle == "Old Shape" && item.progress == 3)
    }

    @Test func rejectsAMangaRowWhoseTwoIdElementsDisagree() throws {
        let disagreeing = Self.document("""
          <manga>
            <manga_mangadb_id>2</manga_mangadb_id>
            <series_mangadb_id>3</series_mangadb_id>
            <my_status>Reading</my_status>
          </manga>
        """)
        #expect(throws: MALExportError.malformed) { try MALExportParser.parse(disagreeing) }

        let agreeing = try MALExportParser.parse(Self.document("""
          <manga>
            <manga_mangadb_id>2</manga_mangadb_id>
            <series_mangadb_id>2</series_mangadb_id>
            <my_status>Reading</my_status>
          </manga>
        """))
        #expect(agreeing.map(\.externalId) == ["2"])
    }

    @Test func mangaTitlePrefersMangaTitleAndFallsBackToSeriesTitle() throws {
        let items = try MALExportParser.parse(Self.document("""
          <manga>
            <manga_mangadb_id>1</manga_mangadb_id>
            <manga_title>Current</manga_title>
            <series_title>Older</series_title>
            <my_status>Reading</my_status>
          </manga>
          <manga>
            <manga_mangadb_id>2</manga_mangadb_id>
            <manga_title></manga_title>
            <series_title>Fallback</series_title>
            <my_status>Reading</my_status>
          </manga>
          <manga>
            <manga_mangadb_id>3</manga_mangadb_id>
            <my_status>Reading</my_status>
          </manga>
        """))
        #expect(items.map(\.sourceTitle) == ["Current", "Fallback", nil])
    }

    /// Anime rows are unchanged: the manga names do not stand in for `series_animedb_id`.
    @Test func animeRowsStillNeedSeriesAnimedbId() throws {
        let wrongElement = Self.document("""
          <anime>
            <manga_mangadb_id>5</manga_mangadb_id>
            <my_status>Watching</my_status>
          </anime>
        """)
        #expect(throws: MALExportError.malformed) { try MALExportParser.parse(wrongElement) }
    }

    @Test func parsesTagsAndRewatchingRereadingFlags() throws {
        let items = try MALExportParser.parse(Self.document("""
          <anime>
            <series_animedb_id>52991</series_animedb_id>
            <series_title>Frieren</series_title>
            <my_status>Completed</my_status>
            <my_rewatching>1</my_rewatching>
            <my_tags>Fantasy, fantasy, Adventure, \(String(repeating: "x", count: 25)), Comfort</my_tags>
          </anime>
          <manga>
            <manga_mangadb_id>126287</manga_mangadb_id>
            <manga_title>Witch Hat</manga_title>
            <my_status>Completed</my_status>
            <my_rereading>1</my_rereading>
            <my_tags>T1, T2, T3, T4, T5, T6, T7, T8, T9, T10, T11</my_tags>
          </manga>
        """))
        #expect(items.count == 2)
        #expect(items[0].status == "repeating")
        #expect(items[0].tags == ["Fantasy", "Adventure", "Comfort"])
        #expect(items[0].draft().tags == ["Fantasy", "Adventure", "Comfort"])
        #expect(items[1].status == "repeating")
        #expect(items[1].tags.count == 10)
    }

    @Test func decompressesValidXmlGzAndRejectsOversizedOrCorruptGzip() throws {
        let xml = Self.document("""
          <anime>
            <series_animedb_id>1</series_animedb_id>
            <series_title>Cowboy Bebop</series_title>
            <my_watched_episodes>26</my_watched_episodes>
            <my_status>Completed</my_status>
          </anime>
        """)
        let gzipped = try Self.gzip(xml, fileName: "animelist.xml")
        let items = try MALExportParser.parse(gzipped)
        #expect(items.count == 1)
        #expect(items.first?.externalId == "1")
        #expect(items.first?.sourceTitle == "Cowboy Bebop")

        // Corrupt trailer / payload
        var corrupt = gzipped
        corrupt[corrupt.count - 1] ^= 0xff
        #expect(throws: MALExportError.malformed) { try MALExportParser.parse(corrupt) }

        // Zip-bomb guard: > 32 MiB decompressed payload
        let oversized = Data(repeating: 0x20, count: MALExportParser.maxBytes + 1024)
        let gzBomb = try Self.gzip(oversized)
        #expect(throws: MALExportError.tooLarge) { try MALExportParser.parse(gzBomb) }
    }

    private static func gzip(_ raw: Data, fileName: String? = nil) throws -> Data {
        var compressed = Data()
        let chunkSize = 64 * 1024
        var scratch = [UInt8](repeating: 0, count: chunkSize)
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { dummy.deallocate() }
        var stream = compression_stream(dst_ptr: dummy, dst_size: 0, src_ptr: UnsafePointer(dummy), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_ENCODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else {
            throw MALExportError.malformed
        }
        defer { compression_stream_destroy(&stream) }
        raw.withUnsafeBytes { rawBuf in
            stream.src_ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress!
            stream.src_size = rawBuf.count
            while true {
                let status = scratch.withUnsafeMutableBytes { dstRaw in
                    stream.dst_ptr = dstRaw.bindMemory(to: UInt8.self).baseAddress!
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 { compressed.append(scratch, count: produced) }
                if status == COMPRESSION_STATUS_END { break }
            }
        }
        var crc: UInt32 = 0xffffffff
        for byte in raw {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320)
            }
        }
        crc ^= 0xffffffff
        let isize = UInt32(truncatingIfNeeded: raw.count)
        var out = Data([0x1f, 0x8b, 0x08, fileName == nil ? 0x00 : 0x08, 0, 0, 0, 0, 0, 0xff])
        if let fileName {
            out.append(contentsOf: fileName.utf8)
            out.append(0)
        }
        out.append(compressed)
        out.append(contentsOf: [
            UInt8(crc & 0xff), UInt8((crc >> 8) & 0xff), UInt8((crc >> 16) & 0xff), UInt8((crc >> 24) & 0xff),
            UInt8(isize & 0xff), UInt8((isize >> 8) & 0xff), UInt8((isize >> 16) & 0xff), UInt8((isize >> 24) & 0xff)
        ])
        return out
    }
}
