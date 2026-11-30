// mFONTS — données de démonstration (MFONTS_DEMO=1, avec un dossier personnel isolé : CFFIXED_USER_HOME).
// Bibliothèques faites des polices du système et collections aux noms neutres : sert aux captures publiques.
import AppKit
import CoreText

@MainActor
enum DemoData {
    static var enabled: Bool { ProcessInfo.processInfo.environment["MFONTS_DEMO"] != nil }

    static func loadIfNeeded() {
        let c = Catalog.shared
        guard enabled, c.fonts.isEmpty else { return }
        let sys = "/System/Library/Fonts"
        // polices visibles seulement (les familles « .xxx » sont des polices internes du système)
        let dir = sys + "/Supplemental"
        let files = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).map { URL(fileURLWithPath: dir + "/" + $0) }.filter { u in
            guard let ds = CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor], let d = ds.first,
                  let fam = CTFontDescriptorCopyAttribute(d, kCTFontFamilyNameAttribute) as? String else { return false }
            return !fam.hasPrefix(".")
        }
        _ = c.addFiles(files, library: LibRec(id: "demo-supplemental", name: "Mac Supplemental", color: "#2C9ED6"))
        func pick(_ families: [String]) -> [FontRec] { c.fonts.filter { families.contains($0.family) } }
        c.createCollection("Brand guidelines", adding: pick(["Futura", "Baskerville", "Avenir Next"]))
        c.createCollection("Editorial", adding: pick(["Georgia", "Didot", "Hoefler Text", "Charter"]))
        c.createCollection("Posters", adding: pick(["Impact", "Copperplate", "Rockwell", "Bodoni 72", "Herculanum", "Chalkduster", "Zapfino", "Trattatello", "Snell Roundhand", "Apple Chancery", "Futura", "Didot", "Phosphate", "Luminari", "Party LET", "Bradley Hand"]))
        c.createCollection("Web UI", adding: pick(["Helvetica Neue", "Verdana", "Trebuchet MS", "Gill Sans"]))
    
        if let posters = c.collections.first(where: { $0.name == "Posters" }) { c.selection = .collection(posters.id) }
    }

    /// MFONTS_HEALTH=0…5 (mode démo seulement) : ouvre « Santé des polices » dans l'état voulu de la maquette.
    static func showHealthIfAsked() {
        guard enabled, let state = ProcessInfo.processInfo.environment["MFONTS_HEALTH"].flatMap(Int.init) else { return }
        if ProcessInfo.processInfo.environment["MFONTS_APPEARANCE"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
        let home = NSHomeDirectory(), system = "/System/Library/Fonts/", sup = system + "Supplemental/"
        func resolution(_ arial: String) -> [FontHealth.Resolution] {
            [("Arial", arial), ("Tahoma", sup + "Tahoma.ttf"), ("Trebuchet MS", sup + "Trebuchet MS.ttf"), ("Helvetica", system + "Helvetica.ttc"), ("Verdana", sup + "Verdana.ttf")]
                .map { FontHealth.Resolution(name: $0.0, postScript: $0.0, path: $0.1) }
        }
        func conflict(_ ps: String, _ family: String, _ path: String, _ critical: Bool, _ place: FontHealth.Place) -> FontHealth.Conflict {
            .init(font: FontRecord(postScript: ps, family: family, path: path), systemPath: sup, sameName: true, critical: critical, place: place)
        }
        let pt = ["Regular", "Bold", "Italic", "BoldItalic"].map { conflict("PTSans-" + $0, "PT Sans", "/Library/Fonts/PTSans-\($0).ttf", false, .sharedFolder) }
        var healthy = FontHealth.Report()
        healthy.scanned = 1028; healthy.resolutions = resolution(sup + "Arial.ttf")
        healthy.conflicts = [conflict("PTMono-Regular", "PT Mono", "/Library/Fonts/PTMono-Regular.ttf", false, .sharedFolder)] + pt
            + ["Regular", "Bold", "Italic", "BoldItalic"].map { conflict("PTSerif-" + $0, "PT Serif", "/Library/Fonts/PTSerif-\($0).ttf", false, .sharedFolder) }
        var broken = healthy
        broken.resolutions = resolution(home + "/Library/Fonts/Arial.ttf")
        broken.conflicts = [conflict("ArialMT", "Arial", home + "/Library/Fonts/Arial.ttf", true, .userFolder),
                            conflict("HelveticaNeue", "Helvetica Neue", "/Volumes/Typo/Studio.rightfontlibrary/HelveticaNeue.ttc", true, .registered)] + pt
        broken.missing = [.init(path: home + "/.Trash/Marbold.ttf", reason: .trash), .init(path: home + "/Downloads/Studio/Studio-Sans.otf", reason: .deleted)]
        broken.orphans = [.init(path: home + "/Fonts/OldBrand-Bold.otf", reason: .deleted), .init(path: home + "/.Trash/Marbold-Italic.ttf", reason: .trash),
                          .init(path: "/Volumes/Archive/Fonts/Agency.ttf", reason: .unmounted)]
        broken.affected = [.init(pid: 86791, command: "Mail", gonePaths: ["a", "b"]), .init(pid: 90112, command: "com.apple.WebKit.WebContent", gonePaths: ["a"])]
        var after = healthy
        after.conflicts = [broken.conflicts[0]]; after.resolutions = broken.resolutions
        let all = FontCare.Stage.allCases
        let finished: [FontCare.StageResult] = [.init(stage: .unregister, ok: true, count: 2), .init(stage: .preferences, ok: true, count: 2)]
        let care = FontCare.shared
        switch state {
        case 0: care.showSample(healthy, phase: .report)
        case 3: care.showSample(broken, phase: .repairing, stages: all, results: finished, current: .cache)
        case 4: care.showSample(after, phase: .done, stages: all, results: finished + [.init(stage: .cache, ok: true, count: 0), .init(stage: .daemon, ok: true, count: 0),
                    .init(stage: .mail, ok: true, count: 1), .init(stage: .catalog, ok: true, count: 2),
                    .init(stage: .verify, ok: false, count: 4, errors: ["Arial → " + home + "/Library/Fonts/Arial.ttf"])])
        default: care.showSample(broken, phase: .report, confirming: state == 2)
        }
        Catalog.shared.selection = .health
        if state == 5 { Catalog.shared.blocked = .init(fonts: Array(Catalog.shared.fonts.filter { $0.family == "Arial" || $0.family == "Verdana" }.prefix(2)), others: 12, session: false) }
    }
}
