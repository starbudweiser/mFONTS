import XCTest

final class FontHealthTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/test")
    private let arial = FontRecord(postScript: "ArialMT", family: "Arial", path: "/System/Library/Fonts/Supplemental/Arial.ttf")

    func testSystemDuplicates() {
        let fonts = [
            arial,
            FontRecord(postScript: "PTSans-Regular", family: "PT Sans", path: "/System/Library/Fonts/Supplemental/PTSans.ttc"),
            FontRecord(postScript: "ArialMT", family: "Arial", path: "/Users/test/Library/Fonts/Arial.ttf"),
            FontRecord(postScript: "Arial-Narrow-Custom", family: "Arial", path: "/Volumes/Ext/lib.rightfontlibrary/a.otf"),
            FontRecord(postScript: "PTSans-Regular", family: "PT Sans", path: "/Library/Fonts/PTSans-Regular.ttf"),
            FontRecord(postScript: "Inter-Regular", family: "Inter", path: "/Library/Fonts/Inter-Regular.ttf"),
            // Une police livrée ailleurs dans /System n'est pas un doublon.
            FontRecord(postScript: "ArialMT", family: "Arial", path: "/System/Library/PrivateFrameworks/X/Arial.ttf"),
        ]
        let found = FontHealth.conflicts(fonts, home: home)
        XCTAssertEqual(Set(found.map(\.font.path)), ["/Users/test/Library/Fonts/Arial.ttf", "/Volumes/Ext/lib.rightfontlibrary/a.otf", "/Library/Fonts/PTSans-Regular.ttf"])
        XCTAssertEqual(found.count, 3)
        let byPath = Dictionary(uniqueKeysWithValues: found.map { ($0.font.path, $0) })
        XCTAssertEqual(byPath["/Users/test/Library/Fonts/Arial.ttf"]?.place, .userFolder)
        XCTAssertEqual(byPath["/Users/test/Library/Fonts/Arial.ttf"]?.sameName, true)
        XCTAssertEqual(byPath["/Volumes/Ext/lib.rightfontlibrary/a.otf"]?.sameName, false)
        XCTAssertEqual(byPath["/Volumes/Ext/lib.rightfontlibrary/a.otf"]?.place, .registered)
        XCTAssertEqual(byPath["/Library/Fonts/PTSans-Regular.ttf"]?.place, .sharedFolder)
        XCTAssertEqual(byPath["/Library/Fonts/PTSans-Regular.ttf"]?.critical, false)
        XCTAssertEqual(found.last?.font.family, "PT Sans", "les doublons critiques passent en premier")
    }

    func testProtectionList() {
        for family in ["Arial", "Helvetica", "Helvetica Neue", "Tahoma", "Trebuchet MS", "Verdana", "Times", "Times New Roman",
                       "Georgia", "Courier New", "Lucida Grande", "Menlo", "SF Pro", "SF Pro Display", "arial"] {
            XCTAssertTrue(SystemFontProtection.isCritical(family: family), family)
        }
        for family in ["Inter", "Arial Rounded Custom", "Timesaver", "SF Profile", "PT Sans"] {
            XCTAssertFalse(SystemFontProtection.isCritical(family: family), family)
        }
        XCTAssertTrue(SystemFontProtection.isReferencePath("/System/Library/Fonts/Supplemental/Arial.ttf"))
        XCTAssertFalse(SystemFontProtection.isReferencePath("/Library/Fonts/Arial.ttf"))
    }

    func testOrphanedDisabledFontsOnly() {
        let present: Set<String> = ["/Users/test/Fonts/kept.ttf", "/Users/test/Fonts/My Font.ttf", "/Volumes"]
        let exists: (String) -> Bool = { present.contains($0) }
        let entries: [Any] = [
            "file:///Users/test/Fonts/kept.ttf",
            "file:///Users/test/Fonts/My%20Font.ttf",
            "file:///Users/test/Fonts/deleted.ttf",
            "file:///Users/test/.Trash/old.otf",
            "file:///Volumes/Absent/lib/x.ttf",
            "com.example.font-name",
            "file://serveur/partage/y.ttf",
            ["unknown": "shape"],
        ]
        let orphans = FontHealth.orphans(entries, exists: exists)
        XCTAssertEqual(orphans.map(\.path), ["/Users/test/Fonts/deleted.ttf", "/Users/test/.Trash/old.otf", "/Volumes/Absent/lib/x.ttf"])
        XCTAssertEqual(orphans.map(\.reason), [.deleted, .trash, .unmounted])
        let after = FontHealth.pruned(entries, removing: Set(orphans.map(\.path) + ["/Users/test/Fonts/kept.ttf"]), exists: exists)
        XCTAssertEqual(after.count, 5, "un fichier présent n'est jamais retiré, une forme inconnue non plus")
        XCTAssertEqual(after.first as? String, "file:///Users/test/Fonts/kept.ttf")
    }

    func testAffectedProcesses() {
        let lsof = """
        p10
        cMail
        n/System/Library/Fonts/LastResort.otf
        n/Users/test/Fonts/gone.ttf
        n/Users/test/Fonts/gone.ttf
        n/Users/test/notes.txt
        p11
        ccom.apple.WebKit.WebContent
        n/System/Library/Fonts/Helvetica.ttc
        """
        let found = FontHealth.affected(lsof: lsof) { $0.hasPrefix("/System/") }
        XCTAssertEqual(found.map(\.pid), [10])
        XCTAssertEqual(found.first?.gonePaths, ["/Users/test/Fonts/gone.ttf"])
    }

    func testRepairStepsAreOrderedAndIdempotent() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("fonts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        var stored: [Any] = ["file:///x/gone.ttf", "file:///x/here.ttf"]
        var commands: [String] = [], released: [String] = []
        var repairer = FontRepairer(backupFolder: folder)
        repairer.readDisabled = { stored }
        repairer.writeDisabled = { stored = $0; return true }
        repairer.exists = { $0 == "/x/here.ttf" }
        repairer.unregister = { released.append($0.path); return .notRegistered }
        repairer.command = { tool, args in
            commands.append(([tool] + args).joined(separator: " "))
            return tool.hasSuffix("killall") ? (1, "No matching processes belonging to you were found") : (0, "")
        }
        let first = repairer.repair(unregistering: ["/x/gone.ttf", "/System/Library/Fonts/Helvetica.ttc"], removing: ["/x/gone.ttf"])
        XCTAssertEqual(first.map(\.step), [.unregister, .preferences, .cache, .daemon])
        XCTAssertTrue(first.allSatisfy(\.ok))
        XCTAssertEqual(released, ["/x/gone.ttf"], "jamais une police du système")
        XCTAssertEqual(stored.count, 1)
        XCTAssertEqual(commands, ["/usr/bin/atsutil databases -removeUser", "/usr/bin/killall fontd"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        let second = repairer.repair(unregistering: [], removing: ["/x/gone.ttf"])
        XCTAssertEqual(second[1].count, 0)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
    }

    func testRepairReportsFailures() {
        var repairer = FontRepairer(backupFolder: FileManager.default.temporaryDirectory)
        repairer.readDisabled = { [] }
        repairer.unregister = { _ in .failed("refusé") }
        repairer.command = { _, _ in (2, "boum") }
        let results = repairer.repair(unregistering: ["/x/a.ttf"], removing: [])
        XCTAssertEqual(results.map(\.ok), [false, true, false, false])
        XCTAssertEqual(results[0].errors, ["/x/a.ttf : refusé"])
    }

    func testActiveFontsUnderRemovedItem() {
        let paths = ["/Users/test/lib/a.otf", "/Users/test/lib/sub/b.ttf", "/Users/test/library/c.ttf", "/System/Library/Fonts/Helvetica.ttc"]
        XCTAssertEqual(FontRelease.active(under: URL(fileURLWithPath: "/Users/test/lib"), paths: paths).map(\.lastPathComponent), ["a.otf", "b.ttf"])
        XCTAssertEqual(FontRelease.active(under: URL(fileURLWithPath: "/Users/test/lib/a.otf"), paths: paths).count, 1)
        XCTAssertEqual(FontRelease.active(under: URL(fileURLWithPath: "/System/Library/Fonts"), paths: paths), [])
    }

    func testGoneReasons() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("font-\(UUID().uuidString).ttf")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertNil(FontHealth.gone(file.path))
        XCTAssertEqual(FontHealth.gone(file.path + ".absent"), .deleted)
        XCTAssertEqual(FontHealth.gone("/Volumes/hd-absent-\(UUID().uuidString)/a.ttf"), .unmounted)
    }
}
