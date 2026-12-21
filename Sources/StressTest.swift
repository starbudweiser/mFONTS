// Essais de résistance : entrées hostiles ou dégénérées. Lancés à la main (--stress-import, --stress-identify), toujours dans un dossier
// de données jetable (variable MFONTS_DATA_DIR).
import Foundation
import AppKit
import CoreGraphics
import Darwin
import CoreText

enum StressTest {
    /// Mémoire résidente du processus, en Mo.
    static func rssMB() -> Double {
        var info = mach_task_basic_info(); var n = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n) } }
        return r == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }

    @MainActor static func importZips(_ dir: URL) async {
        guard ProcessInfo.processInfo.environment["MFONTS_DATA_DIR"] != nil else { print("MFONTS_DATA_DIR requis : refus de toucher aux vraies données"); return }
        let zips = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "zip" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        let cat = Catalog.shared
        for z in zips {
            let t0 = Date(), before = rssMB(), n0 = cat.fonts.count
            let n = await cat.importArchive(z, fallback: nil)
            print(String(format: "%-22@ ajoutées %3d · fiches +%d · %.2f s · mémoire %.0f → %.0f Mo", z.lastPathComponent as NSString, n, cat.fonts.count - n0, Date().timeIntervalSince(t0), before, rssMB()))
        }
        print("terminé")
    }

    /// Lit une police (descripteurs CoreText, comme l'ajout à une bibliothèque) : lancé en sous-processus par le fuzz.
    static func fontProbe(_ path: String) {
        let u = URL(fileURLWithPath: path)
        guard SafeFiles.isFont(u) else { print("refusée"); return }
        let ds = (CTFontManagerCreateFontDescriptorsFromURL(u as CFURL) as? [CTFontDescriptor]) ?? []
        for d in ds { _ = CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute); let f = CTFontCreateWithFontDescriptor(d, 24, nil); var g = CGGlyph(0); var c: UniChar = 65; if CTFontGetGlyphsForCharacters(f, &c, &g, 1) { _ = CTFontCreatePathForGlyph(f, g, nil) } }
        print("lue \(ds.count)")
    }

    // MARK: images hostiles

    static func image(_ w: Int, _ h: Int, fill: (inout [UInt8]) -> Void) -> CGImage? {
        guard w > 0, h > 0, w * h < 400_000_000 else { return nil }
        var px = [UInt8](repeating: 255, count: w * h * 4)
        fill(&px)
        return px.withUnsafeMutableBytes { b in
            CGContext(data: b.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
        }
    }

    @MainActor static func identify() {
        guard ProcessInfo.processInfo.environment["MFONTS_DATA_DIR"] != nil else { print("MFONTS_DATA_DIR requis"); return }
        FMMemory.shared.overrideFile = Catalog.dataDir.appendingPathComponent("memoire-stress.json")
        let m = IdentifyModel.shared
        var bad = 0
        func run(_ name: String, _ img: CGImage?) {
            guard let img else { print("  (image \(name) non créée)"); return }
            let t0 = Date(), r0 = rssMB()
            m.load(img, remember: false)
            let end = Date().addingTimeInterval(90)
            while m.phase != .done && m.phase != .noText && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let ok = m.phase == .done || m.phase == .noText
            if !ok { bad += 1 }
            print(String(format: "%@ %-28@ phase %@ · %d lignes · %.2f s · mémoire %.0f → %.0f Mo", ok ? "OK  " : "LENT", name as NSString, "\(m.phase)" as NSString, m.lines.count, Date().timeIntervalSince(t0), r0, rssMB()))
        }
        let only = ProcessInfo.processInfo.environment["STRESS_ONLY"] == "burst"
        if !only {
        run("1×1", image(1, 1) { _ in })
        run("2×2", image(2, 2) { _ in })
        run("1×4000", image(1, 4000) { _ in })
        run("4000×1", image(4000, 1) { _ in })
        run("blanc 3000×3000", image(3000, 3000) { _ in })
        run("noir 3000×3000", image(3000, 3000) { p in for i in stride(from: 0, to: p.count, by: 4) { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0 } })
        run("bruit 2000×2000", image(2000, 2000) { p in var g = SystemRandomNumberGenerator(); for i in p.indices where i % 4 != 3 { p[i] = UInt8.random(in: 0...255, using: &g) } })
        run("damier 1px 2000×2000", image(2000, 2000) { p in for y in 0..<2000 { for x in 0..<2000 where (x + y) % 2 == 0 { let o = (y * 2000 + x) * 4; p[o] = 0; p[o + 1] = 0; p[o + 2] = 0 } } })
        run("rayures 1px 4000×300", image(4000, 300) { p in for y in 0..<300 { for x in stride(from: 0, to: 4000, by: 2) { let o = (y * 4000 + x) * 4; p[o] = 0; p[o + 1] = 0; p[o + 2] = 0 } } })
        run("géant 12000×8000 blanc", image(12000, 8000) { _ in })
        for (t, f, s, a) in [("Boulangerie", "Didot", 6, 0), ("Hamburgefonstiv", "Futura", 400, 0), ("Typographie", "Avenir Next", 90, 1), ("Le Couturier des Cuisiniers", "Zapfino", 80, 0),
                             (String(repeating: "Wxyz ", count: 60), "Helvetica Neue", 40, 0), ("🙂🙂🙂 日本語のテキスト", "Hiragino Sans", 80, 0), ("اختبار", "Geeza Pro", 80, 0), ("A", "Didot", 200, 0)] {
            run("« \(t.prefix(14)) » \(f) \(s)", IdentifySelfTest.sign(t, font: f, size: CGFloat(s), angle: CGFloat(a) * 0.5))
        }
        }
        // Chargements en rafale : seul le dernier compte, la mémoire doit rester stable.
        if let img = IdentifySelfTest.sign("Boulangerie", font: "Didot", size: 90, angle: 0) {
            for n in [1, 2, 5, 10, 20, 40] {
                let r0 = rssMB(), t0 = Date()
                for _ in 0..<n { m.load(img, remember: false) }
                let end = Date().addingTimeInterval(60)
                while m.phase != .done && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
                let ok = m.phase == .done
                if !ok { bad += 1 }
                print(String(format: "%@ rafale %2d chargements : phase %@ · %.1f s · mémoire %.0f → %.0f Mo", ok ? "OK  " : "LENT", n, "\(m.phase)" as NSString, Date().timeIntervalSince(t0), r0, rssMB()))
            }
        }
        // Fichier de mémoire corrompu : jamais de plantage.
        let f = Catalog.dataDir.appendingPathComponent("memoire-stress.json")
        for (n, d) in [("vide", Data()), ("json cassé", Data("{\"letters\":[{\"ch\":".utf8)), ("type faux", Data("{\"letters\":42}".utf8)), ("énorme", Data(repeating: 0x5B, count: 5_000_000))] {
            try? d.write(to: f)
            let mem = FMMemory.shared
            mem.overrideFile = nil; mem.overrideFile = f
            mem.reloadForTest()
            print("mémoire \(n) : lettres \(mem.counts.letters)")
        }
        print(bad == 0 ? "TOUT OK" : "ÉCHECS : \(bad)")
    }
}
