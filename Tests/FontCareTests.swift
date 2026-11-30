import XCTest

final class FontCareTests: XCTestCase {
    func testCriticalDuplicateIsProtected() {
        func face(_ ps: String, _ family: String, _ path: String) -> FontRecord { FontRecord(postScript: ps, family: family, path: path) }
        let names: Set<String> = ["arialmt"]
        XCTAssertTrue(FontGuard.isCriticalDuplicate(face("ArialMT", "Arial", "/Volumes/lib/Arial.ttf"), systemNames: names))
        XCTAssertTrue(FontGuard.isCriticalDuplicate(face("ArialMT", "Autre nom", "/Volumes/lib/x.ttf"), systemNames: names), "même nom PostScript")
        XCTAssertTrue(FontGuard.isCriticalDuplicate(face("SFPro-Regular", "SF Pro", "/Users/t/a.otf"), systemNames: names))
        XCTAssertFalse(FontGuard.isCriticalDuplicate(face("ArialMT", "Arial", "/System/Library/Fonts/Supplemental/Arial.ttf"), systemNames: names))
        XCTAssertFalse(FontGuard.isCriticalDuplicate(face("Inter-Regular", "Inter", "/Users/t/Inter.otf"), systemNames: names))
    }

    func testGuardOnRealSystemFile() throws {
        let arial = URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/Arial.ttf")
        XCTAssertFalse(FontGuard.isProtected(arial), "la police du système n'est jamais refusée")
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("copie-\(UUID().uuidString).ttf")
        try FileManager.default.copyItem(at: arial, to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        XCTAssertTrue(FontGuard.isProtected(copy))
        XCTAssertTrue(FontGuard.criticalSystemNames.contains("arialmt"))
    }

    func testPlan() {
        var report = FontHealth.Report()
        let font = { (p: String) in FontRecord(postScript: "ArialMT", family: "Arial", path: p) }
        report.conflicts = [
            .init(font: font("/Volumes/lib/a.ttf"), systemPath: "/s", sameName: true, critical: true, place: .registered),
            .init(font: font("/Library/Fonts/a.ttf"), systemPath: "/s", sameName: true, critical: true, place: .sharedFolder),
        ]
        report.missing = [.init(path: "/x/gone.ttf", reason: .deleted)]
        report.orphans = [.init(path: "/x/old.ttf", reason: .trash), .init(path: "/Volumes/Z/y.ttf", reason: .unmounted)]
        report.affected = [.init(pid: 1, command: "Mail", gonePaths: ["/x/gone.ttf"])]
        let plan = FontRepairPlan(report: report)
        XCTAssertEqual(plan.release, ["/Volumes/lib/a.ttf", "/x/gone.ttf"])
        XCTAssertEqual(plan.orphans, ["/x/old.ttf"])
        XCTAssertEqual(plan.optionalOrphans, ["/Volumes/Z/y.ttf"])
        XCTAssertEqual(plan.manual.map(\.font.path), ["/Library/Fonts/a.ttf"])
        XCTAssertTrue(plan.mailAffected)
    }

    func testStoreMarksMissingFonts() throws {
        let db = try DB(path: ":memory:")
        try db.exec("CREATE TABLE font(id TEXT PRIMARY KEY, path TEXT, enabled INT, missing INT DEFAULT 0)")
        try db.exec("CREATE TABLE autoActive(font TEXT PRIMARY KEY)")
        for (id, path, on) in [("a", "/x/gone.ttf", 1), ("b", "/x/here.ttf", 1), ("c", "/Volumes/Z/c.ttf", 1)] {
            try db.exec("INSERT INTO font(id,path,enabled) VALUES(?,?,?)", [id, path, on])
        }
        try db.exec("INSERT INTO autoActive(font) VALUES('a')")
        func state() throws -> [String] {
            var out: [String] = []
            try db.query("SELECT id,enabled,missing FROM font ORDER BY id") { out.append("\($0.text(0))\($0.int(1))\($0.int(2))") }
            return out
        }
        let all = Set(try FontStore.paths(db))
        let gone: [String: FontHealth.Gone] = ["/x/gone.ttf": .deleted, "/Volumes/Z/c.ttf": .unmounted]
        XCTAssertEqual(try FontStore.apply(db, checked: all, gone: gone, includeUnmounted: false), ["/x/gone.ttf"])
        XCTAssertEqual(try state(), ["a01", "b10", "c10"])
        XCTAssertEqual(try FontStore.apply(db, checked: all, gone: gone), ["/Volumes/Z/c.ttf"])
        XCTAssertEqual(try FontStore.apply(db, checked: all, gone: gone), [], "idempotent")
        XCTAssertEqual(try state(), ["a01", "b10", "c01"])
        try FontStore.apply(db, checked: all, gone: [:])
        XCTAssertEqual(try state(), ["a00", "b10", "c00"], "un fichier revenu n'est plus manquant, mais reste désactivé")
        try FontStore.disable(db, paths: ["/x/here.ttf"])
        XCTAssertEqual(try state(), ["a00", "b00", "c00"])
    }

    func testJournalAppends() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("journal-\(UUID().uuidString)/j.log")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let journal = FontJournal(file: file)
        try journal.add("un"); try journal.add("deux")
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[1].hasSuffix("deux"))
    }
}
