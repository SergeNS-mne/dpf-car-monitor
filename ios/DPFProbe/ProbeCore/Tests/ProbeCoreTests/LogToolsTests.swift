import XCTest
@testable import ProbeCore

final class LogToolsTests: XCTestCase {
    func testCRC32AndGzipRoundTrip() {
        XCTAssertEqual(CRC32.checksum(Data("123456789".utf8)), 0xCBF4_3926)
        let text = Data(String(repeating: "{\"event\":\"poll\",\"cmd\":\"018B\"}\n", count: 2000).utf8)
        let gz = Gzip.compress(text)!
        XCTAssertLessThan(gz.count, text.count / 10)
        XCTAssertEqual(Gzip.decompress(gz), text)
        XCTAssertEqual(Gzip.decompress(Gzip.compress(Data())!), Data())
        XCTAssertNil(Gzip.decompress(Data("not gzip".utf8)))
    }

    #if os(macOS)
    /// Файл читается обычным gunzip (Mac, Python) — формат стандартный.
    func testGzipReadableBySystemGunzip() throws {
        let text = Data("строка журнала\n".utf8) + Data(repeating: 0x41, count: 10_000)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dpf-test-\(UUID().uuidString).gz")
        try Gzip.compress(text)!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
        p.arguments = ["-c", url.path]
        let pipe = Pipe()
        p.standardOutput = pipe
        try p.run()
        let out = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertEqual(out, text)
    }
    #endif

    // Отрывок поездки 21.11 (формат журнала телефона).
    private let trip = """
    {"event":"app_launch","mono":100,"ts":"2026-11-21T19:22:08.957+03:00"}
    {"cmd":"018B","event":"poll","mono":101,"regen_read":"passive","trigger_pct":48.6,"ts":"2026-11-21T19:22:10.000+03:00"}
    {"cmd":"22061F","event":"poll","mono":101.3,"soot_g":7.1,"ts":"2026-11-21T19:22:10.300+03:00"}
    {"cmd":"010D","event":"poll","mono":101.6,"speed_kmh":100,"ts":"2026-11-21T19:22:10.600+03:00"}
    {"event":"km_since_regen","km":390.96,"mono":102,"ts":"2026-11-21T19:22:11.000+03:00"}
    {"cmd":"018B","event":"poll","mono":104,"regen_read":"passive","trigger_pct":48.7,"ts":"2026-11-21T19:22:13.000+03:00"}
    {"cmd":"22061F","event":"poll","mono":104.3,"soot_g":6.7,"ts":"2026-11-21T19:22:13.300+03:00"}
    {"cmd":"010D","event":"poll","mono":104.6,"speed_kmh":110,"ts":"2026-11-21T19:22:13.600+03:00"}
    {"2203E6":"78","2203F2":"39","event":"health_group","group":"oil","mono":105,"ts":"2026-11-21T19:22:14.000+03:00"}
    {"event":"oil_level_settled","level_mm":120,"mono":105.1,"volume_l":5.7,"ts":"2026-11-21T19:22:14.100+03:00"}
    {"2203FB":"7F","22052E":"87","2203C5":"FE","016B":"0528285B28","event":"health_group","group":"egr","mono":106,"ts":"2026-11-21T19:22:15.000+03:00"}
    {"count":0,"event":"engine_faults","mil":false,"mono":107,"pending":"","stored":"","ts":"2026-11-21T19:22:16.000+03:00"}
    """

    func testTripSummary() {
        let s = TripSummary.from(LogLines.parse(Data(trip.utf8)))
        XCTAssertEqual(s.polls, 6)
        XCTAssertEqual(s.maxSpeed, 110)
        XCTAssertEqual(s.sootStart, 7.1)
        XCTAssertEqual(s.sootEnd, 6.7)
        XCTAssertFalse(s.activeRegen)
        XCTAssertEqual(s.kmSinceRegenStart, 390.96)
        XCTAssertEqual(s.oilLevelMM, 120)
        XCTAssertEqual(s.engineFaults, "")
        XCTAssertEqual(TripSummary.clock(s.start), "21.11 19:22")
        XCTAssertTrue(s.text.contains("Сажа: 7,1 г → 6,7 г"))
        XCTAssertTrue(JSONSerialization.isValidJSONObject(s.jsonLine))
    }

    func testCSV() {
        let lines = LogLines.parse(Data(trip.utf8))
        let polls = LogCSV.pollRows(lines)
        XCTAssertEqual(polls.count, 2)
        let h = LogCSV.pollHeader
        XCTAssertEqual(polls[0][h.firstIndex(of: "время")!], "2026-11-21 19:22:10")
        XCTAssertEqual(polls[0][h.firstIndex(of: "сажа_г")!], "7,10")
        XCTAssertEqual(polls[1][h.firstIndex(of: "скорость_кмч")!], "110")
        XCTAssertEqual(polls[1][h.firstIndex(of: "пробег_с_регенерации_км")!], "390,96")

        let health = LogCSV.healthRows(lines)
        XCTAssertEqual(health.count, 2)
        let hh = LogCSV.healthHeader
        XCTAssertEqual(health[0][hh.firstIndex(of: "масло_мм")!], "120")
        XCTAssertEqual(health[0][hh.firstIndex(of: "масло_л")!], "5,7")
        XCTAssertEqual(health[0][hh.firstIndex(of: "масло_верный_замер")!], "да")
        XCTAssertEqual(health[1][hh.firstIndex(of: "EGR_задано")!], "49,8")
        XCTAssertEqual(health[1][hh.firstIndex(of: "газы_EGR_C")!], "51")
        let csv = LogCSV.render(header: hh, rows: health)
        XCTAssertTrue(csv.hasPrefix("время;группа;"))
    }
}
