// mFONTS — « Ma signature » : écrite au stylet, à la souris, lue sur une photo ou reçue de mPLUME ; exportée en PNG, PDF et TTF.
// Coordonnées en mm, y vers le bas, 0 sur la ligne de base (même contrat que mPLUME).
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct SignVersion: Codable, Equatable {
    var strokes: [InkStroke]?              // écrite : points [x, y, t, pression, inclinaison]
    var loops: [[[Double]]]?               // lue sur papier : contours [x, y]
    var isEmpty: Bool { (strokes?.isEmpty ?? true) && (loops?.isEmpty ?? true) }
}

struct SignDoc: Codable {
    var weight = 1, color = 1, png = 2000
    var versions: [SignVersion?] = [nil, nil, nil]
}

enum SignArt {
    static let weights = [0.65, 1.0, 1.5]
    static let colors: [UInt32] = [0x111111, 0x1D2B4F, 0x0B4FC4]
    static let margin = 1.0

    static func color(_ i: Int) -> NSColor {
        let v = colors[min(max(i, 0), 2)]
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
    static func width(_ pressure: Double, _ weight: Int) -> Double { 0.66 * weights[min(max(weight, 0), 2)] * (0.4 + 1.1 * min(1, max(0, pressure))) }

    /// L'encre d'une version, en mm, y vers le HAUT, à remplir en « non nul ».
    static func path(_ v: SignVersion, weight: Int) -> CGPath {
        if let loops = v.loops, !loops.isEmpty {
            return Vectorizer.path(loops.map { $0.map { CGPoint(x: $0[0], y: -$0[1]) } }, minArea: 0.01)
        }
        let out = CGMutablePath()
        for s in v.strokes ?? [] where !s.isEmpty {
            func pt(_ a: [Double]) -> CGPoint { CGPoint(x: a[0], y: -a[1]) }
            for i in 1..<max(2, s.count) {
                let a = s[min(i - 1, s.count - 1)], b = s[min(i, s.count - 1)]
                let seg = CGMutablePath(); seg.move(to: pt(a))
                seg.addLine(to: a == b ? CGPoint(x: a[0] + 0.001, y: -a[1]) : pt(b))
                out.addPath(seg.copy(strokingWithWidth: width((a[3] + b[3]) / 2, weight), lineCap: .round, lineJoin: .round, miterLimit: 4))
            }
        }
        return out
    }

    private static func draw(_ path: CGPath, box: CGRect, scale: Double, color: Int, in g: CGContext) {
        g.scaleBy(x: scale, y: scale)
        g.translateBy(x: margin - box.minX, y: margin - box.minY)
        g.addPath(path); g.setFillColor(self.color(color).cgColor); g.fillPath(using: .winding)
    }

    /// Fond transparent, cadré sur l'encre avec 1 mm de marge.
    static func png(_ v: SignVersion, weight: Int, color: Int, width: Int) -> Data? {
        let p = path(v, weight: weight), box = p.boundingBoxOfPath
        guard !box.isNull, box.width > 0 else { return nil }
        let wmm = box.width + 2 * margin, hmm = box.height + 2 * margin
        let k = min(Double(width) / wmm, 4000 / hmm)
        let w = Int((wmm * k).rounded()), h = min(4000, Int((hmm * k).rounded(.up)))
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        draw(p, box: box, scale: k, color: color, in: g)
        guard let img = g.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])
    }

    /// Une page à la taille réelle de l'encre, en tracé vectoriel.
    static func pdf(_ v: SignVersion, weight: Int, color: Int) -> Data? {
        let p = path(v, weight: weight), box = p.boundingBoxOfPath
        guard !box.isNull, box.width > 0 else { return nil }
        let pt = 72 / 25.4
        var media = CGRect(x: 0, y: 0, width: (box.width + 2 * margin) * pt, height: (box.height + 2 * margin) * pt)
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let g = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
        g.beginPDFPage(nil); draw(p, box: box, scale: pt, color: color, in: g); g.endPDFPage(); g.closePDF()
        return data as Data
    }

    /// a et A : signature, b et B : paraphe, c et C : variante. Même échelle ; chaque dessin tient entre -300 et 950.
    static func ttf(_ versions: [SignVersion?], weight: Int, family: String) -> Data? {
        let paths: [CGPath?] = versions.map { v in v.flatMap { $0.isEmpty ? nil : path($0, weight: weight).normalized(using: .winding) } }
        let boxes = paths.compactMap { $0?.boundingBoxOfPath }.filter { !$0.isNull && $0.width > 0 }
        guard !boxes.isEmpty else { return nil }
        let k = min(1000 / boxes.map(\.height).max()!, 8000 / boxes.map(\.width).max()!)
        var glyphs = [FontGlyph(name: "space", unicodes: [0x20, 0xA0], advance: 300, path: CGMutablePath())]
        for (i, p) in paths.enumerated() {
            guard let p else { continue }
            var scale = CGAffineTransform(scaleX: k, y: k)
            guard let big = p.copy(using: &scale) else { continue }
            let b = big.boundingBoxOfPath
            let dy = b.maxY > 950 ? 950 - b.maxY : b.minY < -300 ? -300 - b.minY : 0
            var move = CGAffineTransform(translationX: 40 - b.minX, y: dy)
            guard let placed = big.copy(using: &move) else { continue }
            let lower = UInt32(97 + i)
            glyphs.append(FontGlyph(name: ["a", "b", "c"][i], unicodes: [lower, lower - 32], advance: Int(b.width.rounded()) + 80, path: placed))
        }
        return FontWriter.ttf(FontSpec(family: family, ascender: 950, descender: -300, lineGap: 0, glyphs: glyphs))
    }

    // MARK: lecture sur papier

    /// Encre sombre sur papier : écart au fond local (ombres comprises), taches retirées, contours en mm (70 mm de large).
    static func read(_ img: CGImage) -> SignVersion? {
        guard let r = Raster(img, maxSide: 1800) else { return nil }
        let w = r.w, h = r.h
        var sum = [Int](repeating: 0, count: (w + 1) * (h + 1))
        for y in 0..<h { var row = 0; for x in 0..<w { row += Int(r.luma[y * w + x]); sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row } }
        let rad = max(16, max(w, h) / 24)
        var ink = [Float](repeating: 0, count: w * h)
        var n = 0
        for y in 0..<h {
            let y0 = max(0, y - rad), y1 = min(h, y + rad + 1)
            for x in 0..<w {
                let x0 = max(0, x - rad), x1 = min(w, x + rad + 1)
                let bg = Double(sum[y1 * (w + 1) + x1] - sum[y0 * (w + 1) + x1] - sum[y1 * (w + 1) + x0] + sum[y0 * (w + 1) + x0]) / Double((x1 - x0) * (y1 - y0))
                let v = Float(max(0, min(1, (bg - Double(r.luma[y * w + x]) - 35) / 30 + 0.5)))
                ink[y * w + x] = v; if v > 0.5 { n += 1 }
            }
        }
        guard n > 60, n < w * h / 5 else { return nil }
        var cell = InkCell(cell: TypoCell(face: 0, rect: .zero, char: "a", variant: 1), pxPerMM: 10, w: w, h: h, ink: ink, inkPixels: n)
        cell.removeSpecks(minArea: max(12, w * h / 60_000))
        let loops = Vectorizer.loops(cell).map { Vectorizer.simplify($0, 0.8) }.filter { $0.count >= 4 && abs(Vectorizer.area($0)) > 8 }
        let all = loops.flatMap { $0 }
        guard loops.count <= 600, all.count <= 40_000, let xa = all.map(\.x).min(), let xb = all.map(\.x).max(), let yb = all.map(\.y).max(), xb - xa > 20 else { return nil }
        let k = 70 / (xb - xa)
        return SignVersion(loops: loops.map { $0.map { [($0.x - xa) * k, ($0.y - yb) * k] } })
    }

    /// La signature d'un fichier .mplume, assainie ; nil s'il n'en porte pas.
    static func fromPlume(_ url: URL) -> SignDoc? {
        struct File: Decodable { struct S: Decodable { var weight: Double?; var color: String?; var versions: [MPlumeFile.Trace?] }; var format: String; var signature: S? }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= PlumeImport.maxBytes,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.withUnsafeBytes({ $0.reduce(0) { $0 + ($1 == 0x5B ? 1 : 0) } }) <= 1_500_000,
              let f = try? JSONDecoder().decode(File.self, from: data), f.format == "mplume", let s = f.signature else { return nil }
        var doc = SignDoc()
        doc.weight = weights.firstIndex { abs($0 - (s.weight ?? 1)) < 0.01 } ?? 1
        doc.color = colors.firstIndex { String(format: "#%06X", $0) == (s.color ?? "").uppercased() } ?? 1
        for (i, t) in s.versions.prefix(3).enumerated() {
            guard let t, t.strokes.count <= 300 else { continue }
            let strokes = PlumeImport.sanitize(t).map { $0.filter { $0.count >= 4 && $0[3].isFinite && abs($0[0]) < 400 && abs($0[1]) < 400 } }.filter { !$0.isEmpty }
            if !strokes.isEmpty, strokes.reduce(0, { $0 + $1.count }) <= 20_000 { doc.versions[i] = SignVersion(strokes: strokes) }
        }
        return doc.versions.contains { $0 != nil } ? doc : nil
    }
}

@MainActor final class SignStore: ObservableObject {
    static let shared = SignStore()
    @Published var doc = SignDoc() { didSet { save() } }
    private var folder: URL { Catalog.dataDir.appendingPathComponent("Signature", isDirectory: true) }
    private var url: URL { folder.appendingPathComponent("signature.json") }
    private var loading = true

    private init() {
        if let d = try? Data(contentsOf: url), d.count < 8_000_000, let v = try? JSONDecoder().decode(SignDoc.self, from: d), v.versions.count == 3 { doc = v }
        loading = false
    }
    private func save() {
        guard !loading, let d = try? JSONEncoder().encode(doc) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Lisible par l'utilisateur seul.
        try? d.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
    var signed: Bool { doc.versions.contains { !($0?.isEmpty ?? true) } }
    /// Les versions reçues remplacent les leurs ; les autres restent.
    func receive(_ d: SignDoc) {
        var n = doc
        n.weight = d.weight; n.color = d.color
        for i in 0..<3 { if let v = d.versions[i] { n.versions[i] = v } }
        doc = n
    }
}

// MARK: - Vues

struct SignPad: NSViewRepresentable {
    let version: SignVersion?
    let weight: Int, color: Int
    let onChange: ([InkStroke]) -> Void
    func makeNSView(context: Context) -> InkPadView { let v = InkPadView(); update(v); return v }
    func updateNSView(_ v: InkPadView, context: Context) { update(v) }
    private func update(_ v: InkPadView) {
        v.sign = InkPadView.SignStyle(weight: weight, color: color, underlay: (version?.loops?.isEmpty ?? true) ? nil : SignArt.path(version!, weight: weight))
        v.strokes = version?.strokes ?? []; v.onChange = onChange
    }
}

/// La signature ajustée à son cadre, sur papier clair.
struct SignThumb: View {
    let version: SignVersion?
    let weight: Int, color: Int
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.984, green: 0.969, blue: 0.933))
            if let v = version, !v.isEmpty {
                Canvas { g, size in
                    let p = SignArt.path(v, weight: weight), b = p.boundingBoxOfPath
                    guard !b.isNull, b.width > 0 else { return }
                    let k = min((size.width - 16) / b.width, (size.height - 12) / b.height)
                    var t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: size.width / 2 - b.midX * k, ty: size.height / 2 + b.midY * k)
                    if let q = p.copy(using: &t) { g.fill(Path(q), with: .color(Color(nsColor: SignArt.color(color)))) }
                }
            } else { Text(L.t("sig.todo")).font(.system(size: 12)).foregroundStyle(Color(red: 0.36, green: 0.33, blue: 0.24)) }
        }
    }
}

private struct SignSeg: View {
    let options: [String]
    let selected: Int
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 3) {
            ForEach(options.indices, id: \.self) { i in
                Text(options[i]).font(.system(size: 12.5, weight: selected == i ? .semibold : .regular))
                    .foregroundStyle(selected == i ? Theme.selText : Theme.t2).lineLimit(1)
                    .frame(maxWidth: .infinity).frame(height: 24)
                    .background(selected == i ? Theme.selFill : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle()).onTapGesture { pick(i) }
            }
        }.padding(3).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
    }
}

struct SignatureView: View {
    @Binding var shown: Bool
    @ObservedObject var s = SignStore.shared
    @ObservedObject var ink = InkStore.shared
    @State private var ver = 0
    @State private var png = true
    @State private var pdf = true
    @State private var ttf = true
    @State private var message: String?
    @State private var cleared: (Int, SignVersion)?
    @State private var reading = false

    private var current: SignVersion? { s.doc.versions[ver] }
    private var names: [String] { [L.t("sig.v1"), L.t("sig.v2"), L.t("sig.v3")] }

    private func set(_ i: Int, _ v: SignVersion?) { s.doc.versions[i] = (v?.isEmpty ?? true) ? nil : v; message = nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L.t("sig.title")).font(.system(size: 17, weight: .bold))
                Spacer()
                Text(ink.stylus ? L.t("ink.stylus") : L.t("ink.nostylus")).font(.system(size: 13)).foregroundStyle(Theme.t2)
                if reading { ProgressView().controlSize(.small) }
                Button(L.t("sig.photo")) { choosePhoto() }.buttonStyle(ABtn()).disabled(reading)
                Button(L.t("sig.close")) { shown = false }.buttonStyle(ABtn()).keyboardShortcut(.cancelAction)
            }.padding(14)
            Divider()
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 12) {
                    SignPad(version: current, weight: s.doc.weight, color: s.doc.color) { st in
                        // Écrire par-dessus une signature lue sur papier la remplace.
                        set(ver, SignVersion(strokes: st)); cleared = nil
                    }.frame(height: 390)
                    HStack(spacing: 8) {
                        Text(message ?? L.t("sig.hint")).foregroundStyle(message == nil ? Theme.t2 : Theme.warn).lineLimit(2)
                        Spacer()
                        Button(L.t("ink.undo")) { if var st = current?.strokes, !st.isEmpty { st.removeLast(); set(ver, SignVersion(strokes: st)) } }
                            .buttonStyle(ABtn()).disabled(current?.strokes?.isEmpty ?? true).keyboardShortcut("z")
                        if let c = cleared, c.0 == ver, current == nil {
                            Button(L.t("sig.restore")) { set(ver, c.1); cleared = nil }.buttonStyle(ABtn())
                        } else {
                            Button(L.t("sig.clear")) { if let v = current { cleared = (ver, v); set(ver, nil) } }.buttonStyle(ABtn()).disabled(current == nil)
                        }
                    }.font(.system(size: 13))
                    HStack(spacing: 12) {
                        ForEach(0..<3, id: \.self) { i in
                            VStack(spacing: 6) {
                                SignThumb(version: s.doc.versions[i], weight: s.doc.weight, color: s.doc.color).frame(maxHeight: .infinity)
                                HStack {
                                    Text(names[i]).font(.system(size: 13, weight: .bold)); Spacer()
                                    Text(L.t("sig.key", ["a", "b", "c"][i])).font(.system(size: 12)).foregroundStyle(Theme.t2)
                                }
                            }.padding(9).background(ver == i ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 12))
                                .contentShape(Rectangle()).onTapGesture { ver = i; message = nil }
                        }
                    }
                }
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L.t("sig.stroke")).font(.system(size: 14, weight: .bold))
                        SignSeg(options: [L.t("sig.thin"), L.t("sig.normal"), L.t("sig.thick")], selected: s.doc.weight) { s.doc.weight = $0 }
                        HStack(spacing: 6) {
                            ForEach(0..<3, id: \.self) { i in
                                HStack(spacing: 6) {
                                    Circle().fill(Color(nsColor: SignArt.color(i))).frame(width: 10, height: 10).padding(2).background(Color(red: 0.984, green: 0.969, blue: 0.933), in: Circle())
                                    Text(L.t(["sig.black", "sig.night", "sig.blue"][i])).font(.system(size: 12.5)).foregroundStyle(s.doc.color == i ? Theme.text : Theme.t2).lineLimit(1).fixedSize()
                                }.frame(maxWidth: .infinity).frame(height: 28)
                                    .background(s.doc.color == i ? Theme.onFill : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle()).onTapGesture { s.doc.color = i }
                            }
                        }
                    }.padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 0) {
                        Text(L.t("sig.export")).font(.system(size: 14, weight: .bold)).padding(.bottom, 4)
                        row($png, "PNG", L.t("sig.png")) { SignSeg(options: ["1000", "2000", "4000 px"], selected: [1000, 2000, 4000].firstIndex(of: s.doc.png) ?? 1) { s.doc.png = [1000, 2000, 4000][$0] } }
                        Divider()
                        row($pdf, "PDF", L.t("sig.pdf")) { EmptyView() }
                        Divider()
                        row($ttf, "TTF", L.t("sig.ttf")) { EmptyView() }
                        Spacer(minLength: 8)
                        HStack(spacing: 8) {
                            Spacer()
                            Button(L.t("sig.install")) { install() }.buttonStyle(ABtn()).disabled(!s.signed)
                            Button(L.t("sig.save")) { export() }.buttonStyle(ABtn(kind: 1)).disabled(!s.signed || !(png || pdf || ttf))
                        }
                    }.padding(14).frame(maxHeight: .infinity, alignment: .top).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                }.frame(width: 320)
            }.padding(14)
        }
        .frame(width: 1120, height: 700)
        .background(Theme.bg)
    }

    private func row<V: View>(_ on: Binding<Bool>, _ title: String, _ text: String, @ViewBuilder extra: () -> V) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: on).toggleStyle(.checkbox).labelsHidden()
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.system(size: 13, weight: .bold))
                Text(text).font(.system(size: 12.5)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                extra()
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 11)
    }

    private func choosePhoto() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .pdf]; p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let u = p.url else { return }
        let slot = ver
        reading = true; message = nil
        Task.detached(priority: .userInitiated) {
            let v = Atelier.pageSource(u).image(0).flatMap(SignArt.read)
            await MainActor.run { reading = false; if let v { set(slot, v) } else { message = L.t("sig.photo.fail") } }
        }
    }

    /// Les fichiers cochés, à côté les uns des autres ; les images du paraphe et de la variante sont suffixées.
    static func files(_ doc: SignDoc, base: String, png: Bool, pdf: Bool, ttf: Bool) -> [(String, Data)] {
        var out: [(String, Data)] = []
        let suffix = ["", " - " + L.t("sig.v2").lowercased(), " - " + L.t("sig.v3").lowercased()]
        for i in 0..<3 {
            guard let v = doc.versions[i], !v.isEmpty else { continue }
            if png, let d = SignArt.png(v, weight: doc.weight, color: doc.color, width: doc.png) { out.append((base + suffix[i] + ".png", d)) }
            if pdf, let d = SignArt.pdf(v, weight: doc.weight, color: doc.color) { out.append((base + suffix[i] + ".pdf", d)) }
        }
        if ttf, let d = SignArt.ttf(doc.versions, weight: doc.weight, family: base) { out.append((base + ".ttf", d)) }
        return out
    }

    private func export() {
        let p = NSSavePanel(); p.nameFieldStringValue = L.t("sig.file"); p.canCreateDirectories = true
        p.message = L.t("sig.save.message")
        guard p.runModal() == .OK, let u = p.url else { return }
        let dir = u.deletingLastPathComponent(), base = String(u.deletingPathExtension().lastPathComponent.prefix(60))
        let files = Self.files(s.doc, base: base, png: png, pdf: pdf, ttf: ttf)
        var urls: [URL] = []
        for (name, d) in files {
            let f = dir.appendingPathComponent(name)
            // Le panneau n'a confirmé que le nom choisi : un autre fichier déjà là n'est pas écrasé.
            let target = FileManager.default.fileExists(atPath: f.path) && f.lastPathComponent != u.lastPathComponent ? Self.free(f) : f
            if (try? d.write(to: target, options: .atomic)) != nil { urls.append(target) }
        }
        message = urls.count == files.count && !urls.isEmpty ? L.t("sig.exported", urls.count) : L.t("ate.fail")
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    private static func free(_ u: URL) -> URL {
        for i in 2..<100 {
            let f = u.deletingLastPathComponent().appendingPathComponent(u.deletingPathExtension().lastPathComponent + " \(i)." + u.pathExtension)
            if !FileManager.default.fileExists(atPath: f.path) { return f }
        }
        return u.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + "." + u.pathExtension)
    }

    private func install() {
        let base = L.t("sig.file")
        guard let d = SignArt.ttf(s.doc.versions, weight: s.doc.weight, family: base) else { return }
        let u = Atelier.folder.appendingPathComponent(base + ".ttf")
        do {
            try d.write(to: u, options: .atomic)
            let n = Catalog.shared.addFiles([u], library: LibRec(id: "ecritures", name: L.t("ate.lib"), color: "#2C9ED6"))
            message = n > 0 ? L.t("sig.installed", base) : L.t("ate.fail")
        } catch { message = L.t("ate.fail") }
    }
}

/// Carte de l'étape « Importer » : ouvre la feuille.
struct SignatureCard: View {
    @ObservedObject var s = SignStore.shared
    @Binding var open: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(L.t("sig.title")).font(.system(size: 14, weight: .bold)) } icon: { Image(systemName: "signature").foregroundStyle(Theme.t2) }
            Text(L.t("sig.card")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                SignThumb(version: s.doc.versions.compactMap { $0 }.first, weight: s.doc.weight, color: s.doc.color).frame(width: 180, height: 62)
                Spacer(minLength: 8)
                Button(L.t("sig.open")) { open = true }.buttonStyle(ABtn(kind: 1))
            }
        }
    }
}
