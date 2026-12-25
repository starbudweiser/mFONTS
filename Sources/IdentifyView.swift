// mFONTS — panneau « Identifier une police » : image déposée, lettres lues, polices proches (Liste, Contre-épreuve, Planche).
import SwiftUI
import Darwin
import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers
import PDFKit

extension Notification.Name {
    static let toggleIdentify = Notification.Name("mfonts.toggleIdentify")
    static let openIdentify = Notification.Name("mfonts.openIdentify")
    static let openIdentifySite = Notification.Name("mfonts.openIdentifySite")
}

/// Passe l'image aux sites d'identification ouverts dans le navigateur de mFONTS.
enum IdentifyBridge {
    nonisolated(unsafe) static var pendingUpload: URL?
    /// Site à ouvrir dans le navigateur du tiroir « Trouver des polices ».
    nonisolated(unsafe) static var pendingPortal: Portal?
    /// Ouverture demandée depuis la barre des menus, avant que la fenêtre existe.
    nonisolated(unsafe) static var pendingOpen = false
    static let sites: [Portal] = [
        Portal(id: "idf-wtf", name: "WhatTheFont", url: "https://www.myfonts.com/pages/whatthefont", kind: "web", license: "mixed"),
        Portal(id: "idf-wfi", name: "WhatFontIs", url: "https://www.whatfontis.com/", kind: "web", license: "mixed"),
        Portal(id: "idf-fsm", name: "Matcherator", url: "https://www.fontsquirrel.com/matcherator", kind: "web", license: "mixed"),
    ]
    static func myFonts(_ name: String) -> Portal {
        let q = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? name
        return Portal(id: "idf-mf", name: "MyFonts", url: "https://www.myfonts.com/search?query=" + q, kind: "web", license: "commercial")
    }
}

// MARK: - Modèle

@MainActor
final class IdentifyModel: ObservableObject {
    static let shared = IdentifyModel()

    enum Phase: Equatable { case empty, reading, ranking, done, noText }
    enum View3: String { case list, proof, sheet }
    struct Recent: Codable, Identifiable, Hashable { let id: String; let title: String }

    @Published var phase: Phase = .empty
    @Published var image: CGImage?
    @Published var lines: [FMLine] = []
    @Published var lineIndex = 0 { didSet { if oldValue != lineIndex { userPicked = false; rerank() } } }
    @Published var hits: [FMHit] = []
    /// Classement avant filtre par catégorie.
    private var rawHits: [FMHit] = []
    /// Catégorie votée par l'IA (pondérée par sa confiance) quand elle est nette, sinon nil.
    @Published var aiCategory: String?
    @Published var catFilter = true { didSet { mergeAI() } }
    /// Textes tels que Vision les a lus, et lignes déjà corrigées par la mémoire (l'IA n'y touche pas).
    private var readTexts: [String] = []
    private var memFixed = Set<Int>()
    /// Lignes telles que lues avant la mémoire, et ce que la mémoire a appliqué à chacune (pour annuler).
    private var rawLines: [FMLine] = []
    private var memUsed: [Int: [FMMemory.Used]] = [:]
    var memoryApplied: Bool { memUsed[lineIndex] != nil }

    /// Police trouvée sur le web et posée sur l'image sans être installée.
    @Published var webShown: String?
    @Published private(set) var webShownFont: CTFont?

    /// Aperçu en superposition d'une police gratuite trouvée sur le web : le fichier est chargé en mémoire, rien n'est installé.
    func showWeb(_ name: String) {
        if webShown == name { webShown = nil; webShownFont = nil; return }
        webShown = name; webShownFont = nil
        Task {
            var f: CTFont?
            if let face = FMIndex.shared.faces(named: name).first { f = await FMIndex.shared.font(face, size: 100) }
            if f == nil, let fam = RemoteCatalog.shared.families.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }), let u = fam.preview,
               u.scheme == "https", let (d, r) = try? await URLSession.shared.data(from: u), (r as? HTTPURLResponse)?.statusCode == 200, d.count < 20_000_000,
               let desc = CTFontManagerCreateFontDescriptorFromData(d as CFData) { f = CTFontCreateWithFontDescriptor(desc, 100, nil) }
            guard self.webShown == name else { return }
            if let f { self.webShownFont = f } else { self.webShown = nil }
        }
    }

    /// Page web ouverte par-dessus la recherche (panneau glissant refermable).
    @Published var page: Portal?

    /// Polices trouvées sur le web quand rien ne ressemble en local.
    @Published var web: [FMWebFont] = []
    @Published var webState: AIState = .idle
    /// Meilleur score local en dessous duquel la recherche web part d'elle-même (avis de l'IA activé).
    static let webThreshold = 70
    /// Change quand la mémoire apprend ou s'efface, pour rafraîchir ses compteurs.
    @Published var memTick = 0
    @Published var compared = 0
    @Published var elapsed = 0.0
    @Published var selected: String?
    /// Vrai quand l'utilisateur a choisi une police lui-même : le classement ne la remplace plus par la première.
    var userPicked = false
    func pick(_ id: String) { selected = id; userPicked = true; webShown = nil; webShownFont = nil }
    @Published var view: View3 = .list
    @Published var filter = 0
    @Published var excluded: Set<Int> = []
    @Published var preview = ""
    @Published var recents: [Recent] = []
    @Published var aiState: AIState = .idle
    @Published var ai: [FMSuggestion] = []
    @Published var aiOn = UserDefaults.standard.bool(forKey: "identifyAI") { didSet { UserDefaults.standard.set(aiOn, forKey: "identifyAI"); if aiOn { askAI() } } }
    @Published var sources: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "identifySources") ?? ["lib", "sys", "gf"]) {
        didSet { UserDefaults.standard.set(Array(sources), forKey: "identifySources"); rerank() }
    }
    enum AIState: Equatable { case idle, loading, done, failed(String) }

    /// Couleurs de l'image (fond et encre), pour redessiner le texte dans la contre-épreuve.
    @Published var bgColor = Color.black
    @Published var inkColor = Color.white
    private var job = 0 { didSet { gate.set(job) } }
    /// Travail lourd sur une file série (jamais le pool de Swift, que des lectures Vision bloquées épuiseraient), en ignorant les tâches périmées.
    private let gate = JobGate()
    private static let workQueue = DispatchQueue(label: "mfonts.identify.work", qos: .userInitiated)
    /// Côté maximal d'une image analysée : au-delà, la lecture coûte du temps et de la mémoire sans rien apporter de plus.
    nonisolated static let maxSide = 3000

    var line: FMLine? { lines.indices.contains(lineIndex) ? lines[lineIndex] : nil }
    var elapsedText: String { elapsed < 1 ? "\(max(1, Int(elapsed * 1000))) ms" : String(format: "%.1f s", locale: L.locale, elapsed) }
    var current: FMHit? { hits.first { $0.id == selected } ?? hits.first }
    /// Police suivante ou précédente de la liste affichée (flèches).
    func step(_ d: Int) {
        let l = Array(shown.prefix(30))
        guard !l.isEmpty else { return }
        let i = l.firstIndex { $0.id == current?.id } ?? 0
        pick(l[max(0, min(l.count - 1, i + d))].id)
    }
    /// Entrée : active ou installe la police choisie.
    @MainActor func activateCurrent() { if let h = current { HitAction.perform(h.face) } }
    var shown: [FMHit] {
        switch filter {
        case 1: return hits.filter { $0.face.src != "gf" }
        case 2: return hits.filter { $0.face.src == "gf" }
        default: return hits
        }
    }

    init() { loadRecents() }

    // MARK: entrées

    func load(_ source: CGImage, remember: Bool = true) {
        job += 1
        let my = job
        let gate = self.gate
        let img = Self.capped(source)
        image = img; lines = []; hits = []; excluded = []; ai = []; aiState = .idle; selected = nil; userPicked = false; lineIndex = 0; view = .list; web = []; webState = .idle
        readTexts = []; memFixed = []; rawLines = []; memUsed = [:]
        phase = .reading
        FMIndex.shared.prepare()
        Self.workQueue.async {
            guard gate.value == my else { return }
            let t0 = Date()
            let raw = FMReader.read(img).sorted { Self.top($0) < Self.top($1) }
            let rec = raw.map { FMMemory.shared.recall($0) }
            let ls = rec.map(\.line)
            let colors = Self.colors(img, ls.first)
            malloc_zone_pressure_relief(nil, 0)      // rend au système la mémoire de travail de Vision et des tampons d'analyse
            guard gate.value == my else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard my == self.job else { return }
                self.readTexts = raw.map(\.text); self.rawLines = raw
                self.memUsed = Dictionary(uniqueKeysWithValues: rec.indices.filter { rec[$0].changed }.map { ($0, rec[$0].used) })
                self.memFixed = Set(rec.indices.filter { rec[$0].changed })
                self.lines = ls
                if let c = colors { self.bgColor = c.0; self.inkColor = c.1 }
                guard let first = ls.first else { self.phase = .noText; return }
                self.preview = first.text
                self.phase = .ranking
                self.rerank(started: t0)
                if remember { self.remember(img, title: first.text) }
                if self.aiOn { self.askAI() }
            } }
        }
    }

    /// Réduit une image trop grande (plus de `maxSide` pixels de côté).
    nonisolated static func capped(_ img: CGImage) -> CGImage {
        let m = max(img.width, img.height)
        guard m > maxSide else { return img }
        let w = max(1, img.width * maxSide / m), h = max(1, img.height * maxSide / m)
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return img }
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage() ?? img
    }

    /// Ordre de lecture : de haut en bas, d'après le cadre de Vision (les boîtes de lettres se chevauchent quand deux lignes se touchent).
    nonisolated static func top(_ l: FMLine) -> CGFloat { l.band.isNull ? l.box.midY : l.band.midY }

    func reset() { page = nil; webShown = nil; webShownFont = nil; job += 1; phase = .empty; image = nil; lines = []; hits = []; ai = []; aiState = .idle; web = []; webState = .idle }

    func paste() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], let u = urls.first, let img = Self.image(at: u) { load(img); return }
        if let im = pb.readObjects(forClasses: [NSImage.self])?.first as? NSImage, let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil) { load(cg) }
    }

    func choose() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.image, .pdf]
        if p.runModal() == .OK, let u = p.url, let img = Self.image(at: u) { load(img) }
    }

    /// Capture d'une zone de l'écran (outil de macOS), puis analyse.
    func capture() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("mfonts-capture-\(UUID().uuidString).png")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-i", "-x", file.path]
        p.terminationHandler = { _ in
            Task { @MainActor in
                if let img = Self.image(at: file) { self.load(img) }
                try? FileManager.default.removeItem(at: file)
            }
        }
        try? p.run()
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        guard let pr = providers.first else { return false }
        if pr.canLoadObject(ofClass: URL.self) {
            _ = pr.loadObject(ofClass: URL.self) { u, _ in
                guard let u else { return }
                if u.isFileURL { if let img = Self.image(at: u) { Task { @MainActor in self.load(img) } } }
                else { Task { if let (d, _) = try? await URLSession.shared.data(from: u), let img = Self.image(data: d) { await MainActor.run { self.load(img) } } } }
            }
            return true
        }
        pr.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { d, _ in
            if let d, let img = Self.image(data: d) { Task { @MainActor in self.load(img) } }
        }
        return true
    }

    nonisolated static func image(at u: URL) -> CGImage? {
        if u.pathExtension.lowercased() == "pdf", let doc = PDFDocument(url: u), let page = doc.page(at: 0) {
            let b = page.bounds(for: .mediaBox), sc = min(4, 3000 / max(b.width, b.height))
            let im = page.thumbnail(of: NSSize(width: b.width * sc, height: b.height * sc), for: .mediaBox)
            return im.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4000,
                                                            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }
    nonisolated static func image(data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4000,
                                                            kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary)
    }

    // MARK: recherche

    /// Ligne en cours avec les lettres corrigées et sans les lettres écartées.
    var effectiveLine: FMLine? {
        guard var l = line else { return nil }
        l.glyphs = l.glyphs.enumerated().filter { !excluded.contains($0.offset) }.map(\.element)
        return l.glyphs.isEmpty ? nil : l
    }

    func rerank(started: Date = Date()) {
        guard let l = effectiveLine else { hits = []; return }
        let src = sources
        let others = lines.indices.filter { $0 != lineIndex }.map { lines[$0] }
        let my = job
        phase = hits.isEmpty ? .ranking : phase
        let gate = self.gate
        Self.workQueue.async {
            guard gate.value == my else { return }
            let r = FMIndex.shared.rank(l, with: others, sources: src)
            guard gate.value == my else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard my == self.job else { return }
                self.rawHits = r.hits; self.hits = r.hits; self.compared = r.compared
                self.elapsed = Date().timeIntervalSince(started)
                if !self.userPicked || !r.hits.contains(where: { $0.id == self.selected }) { self.selected = r.hits.first?.id }
                self.phase = .done
                self.mergeAI()
                self.autoSearchWeb()
            } }
        }
    }

    /// Remplace le texte lu de la ligne (écriture mal lue). Refusé si le nombre de lettres change sur une ligne non liée.
    @discardableResult
    func setText(_ t: String) -> Bool {
        guard let l = line, let f = l.retexted(t, force: true) else { return false }
        guard f.text != l.text else { return true }
        lines[lineIndex] = f
        if preview == l.text { preview = f.text }
        if readTexts.indices.contains(lineIndex) { FMMemory.shared.learn(read: readTexts[lineIndex], fixed: f.text); memTick += 1 }
        memFixed.insert(lineIndex)
        rerank()
        return true
    }

    /// Annule ce que la mémoire a changé sur la ligne affichée, et lui fait oublier ces leçons.
    func undoMemory() {
        guard let used = memUsed[lineIndex], rawLines.indices.contains(lineIndex), lines.indices.contains(lineIndex) else { return }
        let old = lines[lineIndex].text
        lines[lineIndex] = rawLines[lineIndex]
        FMMemory.shared.forget(used)
        memUsed[lineIndex] = nil; memFixed.remove(lineIndex); memTick += 1
        if preview == old { preview = lines[lineIndex].text }
        rerank()
    }

    /// L'utilisateur a choisi cette police pour la ligne affichée : la mémoire la remontera pour une écriture proche.
    func confirmFont(_ face: FMFace) {
        guard let l = line else { return }
        FMMemory.shared.learn(pick: face.ps, line: l); memTick += 1
    }

    /// Corrige une lettre mal lue (même forme, autre caractère).
    func correct(_ i: Int, to ch: Character) {
        guard var l = line, l.glyphs.indices.contains(i), let slot = FM.slotOf[ch] else { return }
        let g = l.glyphs[i]
        if !l.connected { FMMemory.shared.learn(letter: ch, coefs: g.coefs); memTick += 1 }
        l.glyphs[i] = FMGlyph(char: ch, slot: slot, rect: g.rect, coefs: g.coefs, metrics: g.metrics, li: g.li)
        var letters = Array(l.text.filter { !$0.isWhitespace })
        if letters.indices.contains(g.li) { letters[g.li] = ch }
        var it = letters.makeIterator(), out = ""
        for c in l.text { out.append(c.isWhitespace ? c : (it.next() ?? c)) }
        let fixed = FMLine(text: out, glyphs: l.glyphs, unit: l.unit, capMode: l.capMode, baseStart: l.baseStart, baseDir: l.baseDir, darkOnLight: l.darkOnLight, box: l.box)
        var f2 = fixed; f2.connected = l.connected; f2.word = l.word; f2.wordCols = l.wordCols; f2.band = l.band
        lines[lineIndex] = f2
        if preview == l.text { preview = out }
        rerank()
    }

    func toggleExcluded(_ i: Int) { if excluded.contains(i) { excluded.remove(i) } else { excluded.insert(i) }; rerank() }

    // MARK: avis de l'IA

    func askAI() {
        guard aiOn, let img = image, aiState != .loading else { return }
        aiState = .loading
        let my = job
        Task {
            do {
                let a = try await FMAI.suggest(img)
                guard my == self.job else { return }
                self.ai = a.fonts; self.aiState = .done
                self.applyTranscription(a.lines)
                self.mergeAI()
                self.autoSearchWeb()
            } catch { self.aiState = .failed(error.localizedDescription); self.autoSearchWeb() }
        }
    }

    /// Une fois par image, quand la lecture et l'avis de l'IA sont finis et que rien de local ne ressemble assez.
    func autoSearchWeb() {
        guard aiOn, FMWeb.available, webState == .idle, aiState != .loading, phase == .done, let best = hits.map(\.similarity).max(),
              best < Self.webThreshold else { return }
        searchWeb()
    }

    func searchWeb() {
        guard let img = image, FMWeb.available, webState != .loading else { return }
        webState = .loading; web = []
        RemoteCatalog.shared.load()   // pour proposer « Installer » si la police trouvée est dans un catalogue gratuit
        let my = job, local = hits.prefix(4).map(\.face.name)
        Task {
            do {
                let r = try await FMWeb.search(img, local: local)
                guard my == self.job else { return }
                self.web = r; self.webState = .done
            } catch { if my == self.job { self.webState = .failed(error.localizedDescription) } }
        }
    }

    /// L'IA lit mieux les écritures que Vision : son texte remplace celui d'une ligne quand il en reste proche
    /// (une lecture sans rapport est ignorée) et que le nombre de lignes concorde.
    private func applyTranscription(_ t: [String]) {
        guard t.count == lines.count else { return }
        var changed = false
        for i in lines.indices {
            let old = lines[i].text, new = t[i]
            guard !memFixed.contains(i), !new.isEmpty, new != old, Self.edits(old, new) <= max(3, old.count / 3), let f = lines[i].retexted(new, force: true) else { continue }
            lines[i] = f; changed = true
            if i == lineIndex, preview == old { preview = new }
        }
        if changed { rerank() }
    }

    /// Distance d'édition (Levenshtein) entre deux textes.
    nonisolated static func edits(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + [Int](repeating: 0, count: y.count)
            for j in 1...y.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1)) }
            prev = cur
        }
        return prev[y.count]
    }

    /// Les polices proposées par l'IA que l'on possède sont vérifiées par le moteur et remontées si elles collent.
    private func mergeAI() {
        var w: [String: Int] = [:]
        for s in ai where !s.category.isEmpty { w[s.category, default: 0] += max(1, s.confidence) }
        let total = w.values.reduce(0, +)
        if let top = w.max(by: { $0.value < $1.value }), total > 0, Double(top.value) / Double(total) >= 0.6 { aiCategory = top.key } else { aiCategory = nil }
        hits = rawHits
        guard let l = effectiveLine else { return }
        var extra: [FMHit] = []
        for s in ai { for f in FMIndex.shared.faces(named: s.name).prefix(4) where sources.contains(f.src) && !hits.contains(where: { $0.face.ps == f.ps }) {
            if let h = FMIndex.shared.check(l, face: f) { extra.append(h) }
        } }
        if !extra.isEmpty { hits = (hits + extra).sorted { $0.distance < $1.distance } }
        // Écriture manuscrite : une police d'une autre classe connue est rétrogradée, une police sans classe l'est un peu.
        if catFilter, aiCategory == "script" {
            let tau = FMIndex.shared.tau(for: l)
            hits = hits.enumerated().map { i, h in
                guard i < 150 else { return h }
                let k = h.face.scriptKind
                let f: Float = k > 0 ? 1 : (k < 0 ? 1.6 : 1.25)
                return f == 1 ? h : FMHit(face: h.face, distance: h.distance * f, similarity: Int((100 * exp(-h.distance * f / tau)).rounded()), perGlyph: h.perGlyph)
            }.sorted { $0.distance < $1.distance }
        }
        let boost = FMMemory.shared.boosts(for: l)
        if !boost.isEmpty {
            let tau = FMIndex.shared.tau(for: l)
            hits = hits.map { h in
                guard let f = boost[h.face.ps] else { return h }
                return FMHit(face: h.face, distance: h.distance * f, similarity: Int((100 * exp(-h.distance * f / tau)).rounded()), perGlyph: h.perGlyph)
            }.sorted { $0.distance < $1.distance }
        }
        if !userPicked || !hits.contains(where: { $0.id == selected }) { selected = hits.first?.id }
    }

    func inLibrary(_ s: FMSuggestion) -> Bool { !FMIndex.shared.faces(named: s.name).isEmpty }

    nonisolated static func cropLine(_ img: CGImage, _ l: FMLine) -> CGImage? {
        let pad = l.unit * 1.2
        let r = l.box.insetBy(dx: -pad, dy: -pad).intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height))
        return r.isEmpty ? nil : img.cropping(to: r.integral)
    }

    nonisolated static func colors(_ img: CGImage, _ l: FMLine?) -> (Color, Color)? {
        guard let l, let c = cropLine(img, l), let ctx = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 256,
                                                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let b = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.draw(c, in: CGRect(x: 0, y: 0, width: 64, height: 32))
        var px: [(Double, Double, Double, Double)] = []
        for i in 0..<(64 * 32) { let r = Double(b[i * 4]), g = Double(b[i * 4 + 1]), bl = Double(b[i * 4 + 2]); px.append((0.3 * r + 0.59 * g + 0.11 * bl, r, g, bl)) }
        px.sort { $0.0 < $1.0 }
        func col(_ s: ArraySlice<(Double, Double, Double, Double)>) -> Color {
            let n = Double(s.count); return Color(red: s.map(\.1).reduce(0, +) / n / 255, green: s.map(\.2).reduce(0, +) / n / 255, blue: s.map(\.3).reduce(0, +) / n / 255)
        }
        let n = px.count
        let dark = col(px[0..<max(1, n / 25)]), light = col(px[(n - max(1, n / 25))..<n]), mid = col(px[(n / 3)..<(2 * n / 3)])
        return l.darkOnLight ? (light == mid ? light : mid, dark) : (mid, light)
    }

    // MARK: récentes

    private var histDir: URL { let u = FMIndex.dir.appendingPathComponent("Récentes"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    private func loadRecents() {
        if let d = try? Data(contentsOf: histDir.appendingPathComponent("list.json")), let r = try? JSONDecoder().decode([Recent].self, from: d) { recents = r }
    }
    private func remember(_ img: CGImage, title: String) {
        let id = UUID().uuidString
        guard let png = FMAI.pngData(img, maxSide: 1600) else { return }
        try? png.write(to: histDir.appendingPathComponent(id + ".png"))
        recents.insert(Recent(id: id, title: String(title.prefix(28))), at: 0)
        for old in recents.dropFirst(8) { try? FileManager.default.removeItem(at: histDir.appendingPathComponent(old.id + ".png")) }
        recents = Array(recents.prefix(8))
        try? JSONEncoder().encode(recents).write(to: histDir.appendingPathComponent("list.json"))
    }
    func open(_ r: Recent) { if let img = Self.image(at: histDir.appendingPathComponent(r.id + ".png")) { load(img, remember: false) } }

    // MARK: actions

    func openSite(_ p: Portal) {
        if let img = image, let png = FMAI.pngData(img, maxSide: 2400) {
            let f = FileManager.default.temporaryDirectory.appendingPathComponent("mfonts-identifier.png")
            try? png.write(to: f); IdentifyBridge.pendingUpload = f
        }
        page = p
    }
}

// MARK: - Dessin des polices (sans les activer)

enum FMDraw {
    /// Une ligne de texte, noire sur transparent (image modèle, colorée par SwiftUI).
    static func text(_ s: String, font: CTFont, height: CGFloat) -> NSImage? {
        let scale: CGFloat = 2
        let f = CTFontCreateCopyWithAttributes(font, height * 0.72 * scale, nil, nil)
        let ln = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [kCTFontAttributeName as NSAttributedString.Key: f,
                                                                                            kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: 0, alpha: 1)]))
        var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
        let w = min(2400, CTLineGetTypographicBounds(ln, &asc, &desc, &lead))
        let H = height * scale
        guard w > 0, let ctx = CGContext(data: nil, width: Int(w.rounded(.up)) + 4, height: Int(H), bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.textPosition = CGPoint(x: 2, y: (H - asc - desc) / 2 + desc)
        CTLineDraw(ln, ctx)
        guard let cg = ctx.makeImage() else { return nil }
        let im = NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: height)); im.isTemplate = true
        return im
    }

    /// Une lettre centrée dans un carré, à la taille de la police (hauteur de x = 0,42 du carré).
    static func glyph(_ ch: Character, font: CTFont, side: CGFloat, capMode: Bool) -> NSImage? {
        guard let p = FMFine2.prepare(font, capMode: capMode) else { return nil }
        let scale: CGFloat = 2, S = side * scale
        var u = Array(String(ch).utf16), g = [CGGlyph](repeating: 0, count: u.count)
        guard CTFontGetGlyphsForCharacters(font, &u, &g, u.count), g[0] != 0, let path = CTFontCreatePathForGlyph(font, g[0], nil),
              let ctx = CGContext(data: nil, width: Int(S), height: Int(S), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let k = S * (capMode ? 0.5 : 0.36) / p
        let b = path.boundingBoxOfPath
        ctx.translateBy(x: S / 2 - b.midX * k, y: S * 0.3); ctx.scaleBy(x: k, y: k)
        ctx.addPath(path); ctx.setFillColor(gray: 0, alpha: 1); ctx.fillPath()
        guard let cg = ctx.makeImage() else { return nil }
        let im = NSImage(cgImage: cg, size: NSSize(width: side, height: side)); im.isTemplate = true
        return im
    }

    /// Les lettres de la police posées sur celles de l'image (même ligne de base, même taille, même centre).
    static func overlay(_ l: FMLine, font: CTFont, size: CGSize) -> NSImage? {
        guard let unit = FMFine2.prepare(font, capMode: l.capMode),
              let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(gray: 0, alpha: 1)
        // Écriture liée : la découpe en lettres est fausse, le mot entier est posé dans la zone lue (même largeur, proportions de la police).
        if l.connected {
            let r = l.band.isNull ? l.box : l.band
            let ln = CTLineCreateWithAttributedString(NSAttributedString(string: l.text, attributes: [kCTFontAttributeName as NSAttributedString.Key: font]))
            let ib = CTLineGetImageBounds(ln, ctx)
            if ib.width > 1, ib.height > 1, r.width > 1, r.height > 1 {
                let k = min(r.width / ib.width, r.height * 1.15 / ib.height)
                ctx.translateBy(x: r.midX, y: size.height - r.midY); ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -ib.midX, y: -ib.midY)
                ctx.textPosition = .zero; CTLineDraw(ln, ctx)
                guard let cg = ctx.makeImage() else { return nil }
                let im = NSImage(cgImage: cg, size: size); im.isTemplate = true
                return im
            }
            ctx.setFillColor(gray: 0, alpha: 1)
        }
        let k = l.unit / unit
        let ang = atan2(-l.baseDir.dy, l.baseDir.dx)
        for gl in l.glyphs {
            var u = Array(String(gl.char).utf16), g = [CGGlyph](repeating: 0, count: u.count)
            guard CTFontGetGlyphsForCharacters(font, &u, &g, u.count), g[0] != 0, let path = CTFontCreatePathForGlyph(font, g[0], nil) else { continue }
            let b = path.boundingBoxOfPath
            // Position le long de la ligne de base (repère image, y vers le bas) du centre de la lettre.
            let c = CGPoint(x: gl.rect.midX, y: gl.rect.midY)
            let t = (c.x - l.baseStart.x) * l.baseDir.dx + (c.y - l.baseStart.y) * l.baseDir.dy
            let o = CGPoint(x: l.baseStart.x + t * l.baseDir.dx, y: size.height - (l.baseStart.y + t * l.baseDir.dy))
            ctx.saveGState()
            ctx.translateBy(x: o.x, y: o.y); ctx.rotate(by: ang); ctx.scaleBy(x: k, y: k); ctx.translateBy(x: -b.midX, y: 0)
            ctx.addPath(path); ctx.fillPath()
            ctx.restoreGState()
        }
        guard let cg = ctx.makeImage() else { return nil }
        let im = NSImage(cgImage: cg, size: size); im.isTemplate = true
        return im
    }

    static func crop(_ img: CGImage, _ r: CGRect, pad: CGFloat = 2) -> NSImage? {
        let rr = r.insetBy(dx: -pad, dy: -pad).intersection(CGRect(x: 0, y: 0, width: img.width, height: img.height)).integral
        guard !rr.isEmpty, let c = img.cropping(to: rr) else { return nil }
        return NSImage(cgImage: c, size: NSSize(width: c.width, height: c.height))
    }
}

/// Unité de la police (médiane des hauteurs de x ou de capitale), comme dans l'index.
enum FMFine2 {
    static func prepare(_ font: CTFont, capMode: Bool) -> CGFloat? {
        let set = capMode ? FM.capSet : FM.xhSet
        var hs: [CGFloat] = []
        for ch in set {
            var u = Array(String(ch).utf16), g = [CGGlyph](repeating: 0, count: u.count)
            guard CTFontGetGlyphsForCharacters(font, &u, &g, u.count), g[0] != 0 else { continue }
            var r = CGRect.zero; CTFontGetBoundingRectsForGlyphs(font, .horizontal, &g, &r, 1)
            if r.height > 0 { hs.append(r.height) }
        }
        hs.sort()
        return hs.isEmpty ? nil : hs[hs.count / 2]
    }
}

/// Aperçu d'une police chargé à la demande (Google Fonts : fichier téléchargé une fois).
struct FontSample: View {
    let face: FMFace
    let text: String
    let height: CGFloat
    @State private var img: NSImage?
    var body: some View {
        Group {
            if let img { Image(nsImage: img).renderingMode(.template).foregroundStyle(Theme.text) }
            else { Rectangle().fill(Theme.ctl).frame(width: 120, height: height * 0.4).clipShape(Capsule()) }
        }
        .frame(height: height, alignment: .leading)
        .task(id: face.key + text) {
            guard let f = await FMIndex.shared.font(face, size: 100) else { return }
            img = FMDraw.text(text, font: f, height: height)
        }
    }
}

struct GlyphCell: View {
    let face: FMFace
    let ch: Character
    let side: CGFloat
    let capMode: Bool
    @State private var img: NSImage?
    var body: some View {
        Group { if let img { Image(nsImage: img).renderingMode(.template).foregroundStyle(Theme.text) } else { Color.clear } }
            .frame(width: side, height: side)
            .task(id: face.key + String(ch)) {
                guard let f = await FMIndex.shared.font(face, size: 100) else { return }
                img = FMDraw.glyph(ch, font: f, side: side, capMode: capMode)
            }
    }
}

// MARK: - Panneau

struct IdentifyDrawer: View {
    @Binding var isPresented: Bool
    @ObservedObject var m = IdentifyModel.shared
    @ObservedObject var idx = FMIndex.shared
    @State var hover = false
    @State var settings = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "text.viewfinder").font(.system(size: 16)).foregroundStyle(Theme.acc)
                Text(L.t("idf.title")).font(.system(size: 18, weight: .bold))
                Spacer()
                Button { settings.toggle() } label: { HStack(spacing: 6) { Image(systemName: "gearshape"); Text(L.t("idf.settings")) } }.buttonStyle(IdfButton())
                    .popover(isPresented: $settings, arrowEdge: .bottom) { SettingsPopover() }
                if m.image != nil { Button(L.t("idf.new")) { m.reset() }.buttonStyle(IdfButton(primary: true)) }
                Button { withAnimation(.easeOut(duration: 0.25)) { isPresented = false } } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(IdfColors.sub).frame(width: 36, height: 36)
                        .background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                }.buttonStyle(.plain).keyboardShortcut(.escape, modifiers: []).disabled(m.page != nil)   // Échap ferme d'abord la page
            }.padding(.horizontal, 20).frame(height: 58)
            IndexBanner().padding(.horizontal, 20)
            Group {
                switch m.phase {
                case .empty: DropZone(hover: $hover)
                case .reading: Progressing(text: L.t("idf.reading"))
                case .noText: NoText()
                case .ranking, .done: Results()
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.bg)
        .onDrop(of: [.image, .fileURL, .url], isTargeted: $hover) { m.drop($0) }
        .overlay {
            GeometryReader { g in
                ZStack(alignment: .trailing) {
                    if let p = m.page {
                        // Un clic à côté referme la page.
                        Color.black.opacity(0.35).contentShape(Rectangle()).onTapGesture { m.page = nil }.transition(.opacity)
                        WebPanel(portal: p).frame(width: min(g.size.width - 60, max(560, g.size.width * 0.66))).id(p.url).transition(.move(edge: .trailing))
                    }
                }.frame(width: g.size.width, height: g.size.height, alignment: .trailing)
            }.animation(.easeOut(duration: 0.25), value: m.page)
        }
        .onAppear {
            FMIndex.shared.prepare()
            if m.sources.contains("gf") { if RemoteCatalog.shared.families.isEmpty { RemoteCatalog.shared.load() }; FMIndex.shared.syncCloud() }
        }
        .onReceive(RemoteCatalog.shared.$families) { f in if !f.isEmpty && m.sources.contains("gf") { FMIndex.shared.syncCloud() } }
    }
}

/// Panneau web minimal : la page, précédent, fermer. La recherche reste dessous, intacte.
private struct WebPanel: View {
    let portal: Portal
    @StateObject var web = WebHandle()
    @ObservedObject var dl = Downloads.shared
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button { web.web?.goBack() } label: { Image(systemName: "chevron.left") }.buttonStyle(IdfButton()).disabled(!web.canBack).opacity(web.canBack ? 1 : 0.4)
                VStack(alignment: .leading, spacing: 1) {
                    Text(portal.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    Text(web.address.isEmpty ? portal.host : web.address).font(.system(size: 13)).foregroundStyle(IdfColors.sub).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 8)
                Button { IdentifyModel.shared.page = nil } label: {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).frame(width: 36, height: 36).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                }.buttonStyle(.plain).keyboardShortcut(.escape, modifiers: [])
            }.padding(.horizontal, 14).frame(height: 58)
            if let u = URL(string: portal.url) {
                PortalWebView(url: u, portalID: portal.id, handle: web) { file, host in dl.caught = (file, host) }
            }
            if let c = dl.caught {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L.t("find.web.detected", c.file.lastPathComponent)).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                        Text(L.t("find.web.license")).font(.system(size: 13)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button(L.t("find.web.ignore")) { dl.caught = nil }.buttonStyle(IdfButton()).fixedSize()
                    Button(L.t("find.web.install")) { dl.installCaught(c.file, host: c.host) }.buttonStyle(IdfButton(primary: true)).fixedSize()
                }.padding(14)
            }
        }
        .background(Theme.card)
    }
}

struct IdfButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(primary ? IdfColors.onAccent : Theme.text)
            .background(primary ? Theme.acc : Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct IndexBanner: View {
    @ObservedObject var idx = FMIndex.shared
    var body: some View {
        if let p = idx.localProgress { bar(L.t("idf.index.local", p.done, p.total), p.done, p.total, note: nil) }
        else if let p = idx.cloudProgress { bar(L.t("idf.index.cloud", p.done, p.total), p.done, p.total, note: L.t("idf.index.cloud.note")) }
    }
    func bar(_ t: String, _ d: Int, _ n: Int, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(t).font(.system(size: 12, weight: .semibold)).monospacedDigit()
            GeometryReader { g in ZStack(alignment: .leading) {
                Capsule().fill(Theme.ctl)
                Capsule().fill(Theme.acc).frame(width: g.size.width * CGFloat(d) / CGFloat(max(n, 1)))
            } }.frame(height: 5)
            if let note { Text(note).font(.system(size: 11.5)).foregroundStyle(Theme.t2) }
        }.padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 10)
    }
}

private struct DropZone: View {
    @Binding var hover: Bool
    @ObservedObject var m = IdentifyModel.shared
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "text.viewfinder").font(.system(size: 40, weight: .light)).foregroundStyle(hover ? Theme.acc : Theme.t2)
            Text(L.t("idf.drop")).font(.system(size: 15, weight: .bold))
            Text(L.t("idf.drop.note")).font(.system(size: 12.5)).foregroundStyle(Theme.t2)
            HStack(spacing: 8) {
                Button(L.t("idf.capture")) { m.capture() }.buttonStyle(IdfButton(primary: true))
                Button(L.t("idf.paste") + " ⌘V") { m.paste() }.buttonStyle(IdfButton()).keyboardShortcut("v", modifiers: .command)
                Button(L.t("idf.choose")) { m.choose() }.buttonStyle(IdfButton())
            }.padding(.top, 4)
            if !m.recents.isEmpty {
                Text(L.t("idf.recent")).font(.system(size: 12)).foregroundStyle(Theme.t2).padding(.top, 10)
                FlowLayout(spacing: 6) {
                    ForEach(m.recents) { r in
                        Button { m.open(r) } label: { Text(r.title).font(.system(size: 12)).foregroundStyle(Theme.t2).padding(.horizontal, 10).padding(.vertical, 4).background(Theme.ctl, in: Capsule()) }.buttonStyle(.plain)
                    }
                }.frame(maxWidth: 520)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(hover ? Theme.onFill : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(hover ? Theme.acc : Theme.line, style: StrokeStyle(lineWidth: 2, dash: [7, 5])))
        .padding([.horizontal, .bottom], 16)
    }
}

private struct Progressing: View {
    let text: String
    var body: some View { VStack(spacing: 10) { ProgressView().controlSize(.small); Text(text).foregroundStyle(Theme.t2) }.frame(maxWidth: .infinity, maxHeight: .infinity) }
}

private struct NoText: View {
    @ObservedObject var m = IdentifyModel.shared
    var body: some View {
        VStack(spacing: 12) {
            if let img = m.image { Image(nsImage: NSImage(cgImage: img, size: .zero)).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: 420, maxHeight: 220).clipShape(RoundedRectangle(cornerRadius: 10)) }
            Text(L.t("idf.notext")).font(.system(size: 15, weight: .bold))
            Text(L.t("idf.notext.note")).foregroundStyle(Theme.t2)
            HStack { Button(L.t("idf.capture")) { m.capture() }.buttonStyle(IdfButton(primary: true)); Button(L.t("idf.choose")) { m.choose() }.buttonStyle(IdfButton()) }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: vue unique : l'image avec la police choisie posée dessus, les polices proches à côté

private struct Results: View {
    @ObservedObject var m = IdentifyModel.shared
    @FocusState private var focused: Bool
    @State var original = false
    var body: some View {
        HStack(alignment: .top, spacing: 20) {
            Hero(original: $original)
            ListColumn().frame(width: 420)
        }
        .padding([.horizontal, .bottom], 20)
        .contentShape(Rectangle()).onTapGesture { focused = true }
        .focusable().focused($focused).focusEffectDisabled()
        .onAppear { focused = true }
        .onChange(of: m.selected) { _, _ in focused = true }
        .onKeyPress(.downArrow) { m.step(1); return .handled }
        .onKeyPress(.upArrow) { m.step(-1); return .handled }
        .onKeyPress(.return) { m.activateCurrent(); return .handled }
        .onKeyPress(.space, phases: [.down, .up]) { p in original = p.phase == .down; return .handled }
    }
}

private struct Label11: View {
    let t: String
    var body: some View { Text(t).font(.system(size: 14, weight: .semibold)).padding(.top, 16).padding(.bottom, 6) }
}

private struct ReadTextField: View {
    @ObservedObject var m = IdentifyModel.shared
    let text: String
    @State var draft = ""
    var body: some View {
        TextField("", text: $draft).textFieldStyle(.plain).font(.system(size: 16)).padding(.horizontal, 12).padding(.vertical, 9)
            .background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
            .onSubmit { if !m.setText(draft) { draft = text } }
            .onAppear { draft = text }
    }
}

/// L'image, la police choisie posée dessus, le texte lu et ses corrections.
private struct Hero: View {
    @Binding var original: Bool
    @ObservedObject var m = IdentifyModel.shared
    @State var over: NSImage?
    @State var showLetters = false
    var body: some View {
        GeometryReader { g in content(width: g.size.width).frame(width: g.size.width, height: g.size.height, alignment: .topLeading) }
    }

    func content(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if m.lines.count > 1 {
                FlowLayout(spacing: 6) {
                    ForEach(m.lines.indices, id: \.self) { i in
                        Button { m.lineIndex = i } label: { chipLabel(L.t("idf.line", i + 1) + " · " + String(m.lines[i].text.prefix(18)), on: m.lineIndex == i) }.buttonStyle(.plain)
                    }
                }
            }
            Stage(original: original, over: over, width: width)
            if let l = m.line {
                Text(L.t("idf.text")).font(.system(size: 14, weight: .semibold))
                HStack(spacing: 10) {
                    ReadTextField(text: l.text).id(String(m.lineIndex) + l.text)
                    Seg(items: [(false, L.t("idf.mode.over")), (true, L.t("idf.mode.orig"))], sel: $original)
                }
                if m.memoryApplied {
                    HStack(spacing: 10) {
                        Text(L.t("idf.mem.applied")).font(.system(size: 14)).foregroundStyle(IdfColors.sub)
                        Button(L.t("idf.mem.undo")) { m.undoMemory() }.buttonStyle(IdfButton())
                    }
                }
                if l.connected {
                    Text(L.t("idf.connected")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true)
                } else {
                    Button { showLetters.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: showLetters ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold))
                            Text(L.t("idf.letters", l.glyphs.count)).font(.system(size: 14, weight: .semibold))
                        }.foregroundStyle(IdfColors.sub)
                    }.buttonStyle(.plain)
                    if showLetters { LettersStrip(line: l) }
                }
            }
            Spacer(minLength: 0)
        }
        .task(id: (m.current?.id ?? "") + (m.line?.text ?? "") + "\(m.excluded.count)" + (m.webShownFont == nil ? "" : m.webShown ?? "")) { await draw() }
    }

    func draw() async {
        if let f = m.webShownFont, let img = m.image, let l = m.effectiveLine {
            over = FMDraw.overlay(l, font: f, size: CGSize(width: img.width, height: img.height)); return
        }
        guard let h = m.current, let img = m.image, let l = m.effectiveLine, let f = await FMIndex.shared.font(h.face, size: 100) else { over = nil; return }
        over = FMDraw.overlay(l, font: f, size: CGSize(width: img.width, height: img.height))
    }
}

private struct Stage: View {
    let original: Bool
    let over: NSImage?
    let width: CGFloat
    @ObservedObject var m = IdentifyModel.shared
    var body: some View {
        if let img = m.image {
            // Taille calculée d'avance (largeur disponible, 520 px de haut au plus) : l'image garde ses proportions quelle que soit la fenêtre.
            let ar = CGFloat(img.width) / CGFloat(max(img.height, 1))
            let w = max(1, min(width, 520 * ar)), h = w / ar
            // L'image elle-même donne la taille (ajustée, sans déformation) ; l'incrustation se superpose à ce rectangle exact.
            Image(nsImage: NSImage(cgImage: img, size: NSSize(width: img.width, height: img.height))).resizable()
                .frame(width: w, height: h)
                .overlay { GeometryReader { g in
                    let k = g.size.width / CGFloat(max(img.width, 1))
                    ZStack(alignment: .topLeading) {
                        if !original, let over {
                            Image(nsImage: over).resizable().renderingMode(.template).foregroundStyle(Color(red: 0.05, green: 0.42, blue: 0.7).opacity(0.7)).frame(width: g.size.width, height: g.size.height)
                        }
                        if original || over == nil, let l = m.line {
                            let r = (l.connected && !l.band.isNull) ? l.band : l.box
                            Rectangle().strokeBorder(Color(red: 0.36, green: 0.75, blue: 0.94), lineWidth: 1.5)
                                .frame(width: r.width * k, height: r.height * k).position(x: r.midX * k, y: r.midY * k)
                        }
                    }
                } }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: .infinity)
        }
    }
}

/// Les polices proches : on en choisit une (clic ou ↑↓), elle se pose sur l'image ; l'action n'apparaît que sur la ligne choisie.
private struct ListColumn: View {
    @ObservedObject var m = IdentifyModel.shared
    @State var detail = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L.t("idf.near")).font(.system(size: 16, weight: .bold)).lineLimit(1)
                Spacer(minLength: 0)
                Seg(items: [(0, L.t("idf.filter.all")), (1, L.t("idf.filter.installed")), (2, L.t("idf.filter.toinstall"))], sel: $m.filter)
            }
            if m.phase == .done {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L.t("idf.stats", m.compared, m.elapsedText)).font(.system(size: 14)).foregroundStyle(IdfColors.sub).lineLimit(1)
                    if let best = m.shown.first, best.similarity < 70 { Text(L.t("idf.lowscore.note")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true) }
                }
            }
            AIStrip()
            WebStrip()
            if m.phase == .ranking && m.hits.isEmpty { Progressing(text: L.t("idf.comparing")) }
            else if m.shown.isEmpty { Text(L.t("idf.empty.filter")).foregroundStyle(IdfColors.sub).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(m.shown.prefix(30).enumerated()), id: \.element.id) { i, h in
                                HitRow(rank: i + 1, hit: h, chosen: m.webShown == nil && m.current?.id == h.id, onDetail: { detail = true }).id(h.id)
                            }
                        }
                    }
                    .onChange(of: m.selected) { _, s in if let s { proxy.scrollTo(s) } }
                }
            }
            Text(L.t("idf.keys")).font(.system(size: 13)).foregroundStyle(IdfColors.sub).lineLimit(1).minimumScaleFactor(0.8)
        }
        .sheet(isPresented: $detail) { DetailSheet(isPresented: $detail) }
    }
}

private struct HitRow: View {
    let rank: Int
    let hit: FMHit
    let chosen: Bool
    let onDetail: () -> Void
    @ObservedObject var m = IdentifyModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(rank)").font(.system(size: 13)).foregroundStyle(chosen ? IdfColors.chosenText : IdfColors.sub).frame(width: 20)
                Text(hit.face.name).font(.system(size: 14, weight: .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                ScoreBar(value: hit.similarity)
            }
            FontSample(face: hit.face, text: m.preview.isEmpty ? (m.line?.text ?? "") : m.preview, height: 30).padding(.leading, 28)
            if chosen {
                HStack(spacing: 8) {
                    SrcBadge(face: hit.face)
                    Spacer(minLength: 0)
                    Button(L.t("idf.detail")) { onDetail() }.buttonStyle(IdfButton()).lineLimit(1).fixedSize()
                    HitAction(face: hit.face).lineLimit(1).fixedSize()
                }.padding(.leading, 28).padding(.top, 4)
            }
        }
        .foregroundStyle(chosen ? IdfColors.chosenText : Theme.text)
        .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
        .background(chosen ? IdfColors.chosen : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .bottom) { if !chosen { Theme.line.frame(height: 1).padding(.leading, 38) } }
        .contentShape(Rectangle()).onTapGesture { m.pick(hit.id) }
    }
}

/// Avancement estimé d'une analyse dont la durée réelle est inconnue : la barre ralentit et s'arrête avant la fin.
/// Deux images par seconde suffisent, sans animation continue.
private struct WaitBar: View {
    let seconds: Double
    @State private var start = Date()
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { t in
            let done = min(0.95, 1 - exp(-max(0, t.date.timeIntervalSince(start)) / seconds))
            GeometryReader { g in
                Capsule().fill(Theme.ctl).overlay(alignment: .leading) { Capsule().fill(Theme.acc).frame(width: max(8, g.size.width * done)) }
            }
        }.frame(height: 6)
    }
}

/// Recherche sur le web : bouton (ou lancement automatique), puis une ligne par police trouvée.
private struct WebStrip: View {
    @ObservedObject var m = IdentifyModel.shared
    @ObservedObject var cloud = RemoteCatalog.shared
    @State var open = true
    var body: some View {
        if m.aiOn && FMWeb.available && m.phase == .done {
            VStack(alignment: .leading, spacing: 8) {
                switch m.webState {
                case .idle:
                    Button(L.t("idf.web.search")) { m.searchWeb() }.buttonStyle(IdfButton())
                case .loading:
                    Text(L.t("idf.web.searching")).font(.system(size: 14, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    WaitBar(seconds: 45)
                case .failed(let e):
                    Text(e).font(.system(size: 14)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    Button(L.t("idf.web.search")) { m.searchWeb() }.buttonStyle(IdfButton())
                case .done:
                    Button { open.toggle() } label: {
                        HStack(spacing: 8) {
                            Text(L.t("idf.web.title")).font(.system(size: 15, weight: .semibold))
                            Text(m.web.first?.name ?? L.t("idf.web.none")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(IdfColors.sub)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    if open && !m.web.isEmpty {
                        ScrollView { VStack(spacing: 8) { ForEach(m.web) { WebRow(font: $0) } } }.frame(maxHeight: 250)
                    }
                }
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(m.webState == .loading ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 10))
        }
    }
}

private struct WebRow: View {
    let font: FMWebFont
    @ObservedObject var m = IdentifyModel.shared
    @ObservedObject var cloud = RemoteCatalog.shared
    @ObservedObject var dl = Downloads.shared
    var body: some View {
        let free = cloud.families.first { $0.name.caseInsensitiveCompare(font.name) == .orderedSame }
        // Police déjà dans un catalogue gratuit de mFONTS : installable d'ici.
        let face = FMIndex.shared.faces(named: font.name).first { $0.src == "gf" } ?? FMIndex.shared.faces(named: font.name).first { $0.src == "lib" }
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(font.name).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Text(font.similarity, format: .number).font(.system(size: 14, weight: .semibold)).monospacedDigit().foregroundStyle(IdfColors.sub)
            }
            Text([font.foundry, L.t(font.free ? "idf.web.free" : "idf.web.paid")].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.system(size: 13)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true)
            if !font.why.isEmpty { Text(font.why).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true) }
            if free != nil || face != nil { Text(L.t("idf.web.preview")).font(.system(size: 13)).foregroundStyle(m.webShown == font.name ? IdfColors.chosenText : IdfColors.sub) }
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let u = font.url { Button(L.t("idf.web.open")) {
                    IdentifyModel.shared.page = Portal(id: "web", name: font.name, url: u.absoluteString, kind: "web", license: "mixed")
                }.buttonStyle(IdfButton()).help(u.absoluteString).fixedSize() }
                if let face { HitAction(face: face).fixedSize() }
                else if let free {
                    if dl.isBusy(free.name) { Text(L.t("idf.installing")).font(.system(size: 14)).foregroundStyle(IdfColors.sub) }
                    else { Button(L.t("idf.install")) { Downloads.shared.install(free) }.buttonStyle(IdfButton(primary: true)).fixedSize() }
                }
            }
        }
        .padding(10).background(m.webShown == font.name ? IdfColors.chosen : Theme.ctl, in: RoundedRectangle(cornerRadius: 8))
        .foregroundStyle(m.webShown == font.name ? IdfColors.chosenText : Theme.text)
        .contentShape(Rectangle()).onTapGesture { if free != nil || face != nil { m.showWeb(font.name) } }
    }
}

/// L'avis de l'IA : une ligne qui se déplie, au même rang que les résultats.
private struct AIStrip: View {
    @ObservedObject var m = IdentifyModel.shared
    @State var open = false
    var body: some View {
        if m.aiOn {
            VStack(alignment: .leading, spacing: 8) {
                Button { open.toggle() } label: {
                    HStack(spacing: 8) {
                        Text(L.t("idf.ai.title")).font(.system(size: 15, weight: .semibold))
                        if !m.ai.isEmpty {
                            Text(m.ai.prefix(3).map(\.name).joined(separator: " · ")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if m.ai.count > 3 { Text("+\(m.ai.count - 3)").font(.system(size: 14)).foregroundStyle(IdfColors.sub) }
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(IdfColors.sub)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if m.aiState == .loading { WaitBar(seconds: 8) }
                if case .failed(let e) = m.aiState { Text(e).font(.system(size: 14)).foregroundStyle(Theme.warn) }
                if open && !m.ai.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(m.ai) { s in
                            let mine = m.inLibrary(s)
                            Button { if !mine { m.openSite(IdentifyBridge.myFonts(s.name)) } } label: {
                                HStack(spacing: 5) {
                                    Text(s.name).font(.system(size: 14, weight: .semibold))
                                    Text(mine ? L.t("idf.ai.inlib") : "\(s.confidence) %").font(.system(size: 13)).foregroundStyle(mine ? Theme.ok : IdfColors.sub)
                                }.padding(.horizontal, 12).padding(.vertical, 5).background(Theme.ctl, in: Capsule())
                            }.buttonStyle(.plain).help(s.note + (mine ? "" : " · " + L.t("idf.ai.search")))
                        }
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(m.aiState == .loading ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// Détail d'une police : écart lettre à lettre et planche.
private struct DetailSheet: View {
    @Binding var isPresented: Bool
    @ObservedObject var m = IdentifyModel.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(m.current?.face.name ?? "").font(.system(size: 18, weight: .bold))
                Spacer()
                Button(L.t("idf.close")) { isPresented = false }.buttonStyle(IdfButton(primary: true)).keyboardShortcut(.escape, modifiers: [])
            }
            if let h = m.current, let l = m.line, !h.perGlyph.isEmpty { PerLetter(line: l, hit: h) }
            SheetView()
        }.padding(20).frame(width: 860, height: 600).background(Theme.bg)
    }
}

/// Réglages rarement touchés : sources, aperçu, avis de l'IA, mémoire, autres sites.
private struct SettingsPopover: View {
    @ObservedObject var m = IdentifyModel.shared
    @State var keyDraft = ""
    @State var provider = FMAI.provider
    @State var memOn = FMMemory.enabled
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Label11(t: L.t("idf.sources")).padding(.top, 0)
                FlowLayout(spacing: 6) { src("lib", L.t("idf.src.lib")); src("sys", L.t("idf.src.sys")); src("gf", L.t("idf.src.gf")) }
                Label11(t: L.t("idf.preview"))
                TextField("", text: $m.preview).textFieldStyle(.plain).font(.system(size: 15)).padding(.horizontal, 12).padding(.vertical, 8).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                Label11(t: L.t("idf.ai"))
                HStack(spacing: 10) { IdfSwitch(on: $m.aiOn); Text(L.t("idf.ai.note")).font(.system(size: 14)).foregroundStyle(IdfColors.sub) }
                if m.aiOn {
                    FlowLayout(spacing: 6) {
                        ForEach(FMProvider.allCases, id: \.self) { p in
                            Button { FMAI.provider = p; provider = p; m.ai = []; m.aiState = .idle; keyDraft = ""; if FMAI.ready { m.askAI() } }
                                label: { chipLabel(L.t("idf.ai.p." + p.rawValue), on: provider == p) }.buttonStyle(.plain)
                        }
                    }.padding(.top, 10)
                    if m.aiCategory == "script" {
                        Button { m.catFilter.toggle() } label: { chipLabel(L.t("idf.ai.filter"), on: m.catFilter) }.buttonStyle(.plain).padding(.top, 8)
                    }
                    if !FMAI.ready {
                        HStack(spacing: 6) {
                            SecureField(L.t(provider == .gemini ? "idf.ai.gemkey" : "idf.ai.key"), text: $keyDraft).textFieldStyle(.plain).font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 8).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                            Button(L.t("idf.ai.save")) { if FMAI.setKey(keyDraft, account: provider.account) { keyDraft = ""; m.aiState = .idle; m.askAI() } }.buttonStyle(IdfButton(primary: true)).disabled(keyDraft.count < 20)
                        }.padding(.top, 10)
                        if provider == .gemini { Text(L.t("idf.ai.gemhint")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).padding(.top, 6).fixedSize(horizontal: false, vertical: true) }
                    } else if provider == .claude && !FMAI.hasKey {
                        Text(L.t("idf.ai.viacli")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).padding(.top, 8).fixedSize(horizontal: false, vertical: true)
                    } else if provider != .ollama {
                        Button(L.t("idf.ai.forget")) { FMAI.setKey(nil, account: provider.account); m.objectWillChange.send() }.buttonStyle(.plain).font(.system(size: 14)).foregroundStyle(IdfColors.sub).padding(.top, 8)
                    }
                }
                Label11(t: L.t("idf.mem"))
                HStack(spacing: 10) {
                    IdfSwitch(on: Binding(get: { memOn }, set: { memOn = $0; FMMemory.enabled = $0 }))
                    Text(L.t("idf.mem.note")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    let c = { _ = m.memTick; return FMMemory.shared.counts }()
                    Text(L.t("idf.mem.count", c.letters, c.words, FMMemory.shared.pickCount)).font(.system(size: 14)).foregroundStyle(IdfColors.sub)
                    if c.letters + c.words + FMMemory.shared.pickCount > 0 {
                        Button(L.t("idf.mem.clear")) { FMMemory.shared.clear(); m.memTick += 1 }.buttonStyle(.plain).font(.system(size: 14, weight: .semibold))
                    }
                }.padding(.top, 6)
                Label11(t: L.t("idf.else"))
                Text(L.t("idf.more.note")).font(.system(size: 14)).foregroundStyle(IdfColors.sub).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                FlowLayout(spacing: 6) { ForEach(IdentifyBridge.sites) { p in Button(p.name) { m.openSite(p) }.buttonStyle(IdfButton()) } }
            }.padding(20)
        }.frame(width: 470).frame(maxHeight: 600).background(IdfColors.raised)
    }
    func src(_ k: String, _ t: String) -> some View {
        Button { if m.sources.contains(k) { m.sources.remove(k) } else { m.sources.insert(k); if k == "gf" { FMIndex.shared.syncCloud() } } } label: {
            chipLabel((m.sources.contains(k) ? "✓ " : "") + t, on: m.sources.contains(k))
        }.buttonStyle(.plain)
    }
}

/// Interrupteur du Socle : gris éteint, accent allumé (le blanc du système crie sur le sombre).
struct IdfSwitch: View {
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            ZStack(alignment: on ? .trailing : .leading) {
                Capsule().fill(on ? Theme.acc : Theme.ctl).frame(width: 40, height: 24)
                Circle().fill(on ? IdfColors.onAccent : IdfColors.sub).frame(width: 16, height: 16).padding(4)
            }.animation(.easeOut(duration: 0.12), value: on)
        }.buttonStyle(.plain).accessibilityAddTraits(.isToggle).accessibilityValue(on ? "1" : "0")
    }
}

private func idfDyn(_ dark: UInt32, _ light: UInt32) -> Color {
    Color(nsColor: NSColor(name: nil) { a in
        let v = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    })
}

enum IdfColors {
    /// Lettre qui diffère nettement : orange pâle, distinct de la sélection.
    static let mismatch = Color(nsColor: NSColor(name: nil) { a in a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.62, blue: 0.04, alpha: 0.24) : NSColor(srgbRed: 0.98, green: 0.8, blue: 0.55, alpha: 1) })
    /// Texte secondaire du panneau : plus clair que Theme.t2 (7:1 sur la carte en sombre).
    static let sub = idfDyn(0xbdbdc5, 0x4a4230)
    /// Ligne ou puce choisie : bleu foncé sous texte blanc (8:1), sable foncé en clair.
    static let chosen = idfDyn(0x2f4a5b, 0xdbcdae)
    static let chosenText = idfDyn(0xffffff, 0x2b2619)
    /// Texte sur l'accent : presque noir en sombre (6,2:1), le blanc n'y fait que 3:1.
    static let onAccent = idfDyn(0x06131c, 0xffffff)
    /// Ce qui flotte (fenêtre de réglages).
    static let raised = idfDyn(0x232327, 0xf7f1e3)
}

func chipLabel(_ t: String, on: Bool) -> some View {
    Text(t).font(.system(size: 14, weight: on ? .semibold : .regular)).lineLimit(1).foregroundStyle(on ? IdfColors.chosenText : IdfColors.sub)
        .padding(.horizontal, 14).padding(.vertical, 6).background(on ? IdfColors.chosen : Theme.ctl, in: Capsule())
}

private struct LettersStrip: View {
    let line: FMLine
    @ObservedObject var m = IdentifyModel.shared
    @State var editing: Int?
    @State var draft = ""
    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(Array(line.glyphs.enumerated()), id: \.offset) { i, g in
                VStack(spacing: 2) {
                    if let img = m.image, let c = FMDraw.crop(img, line.displayRect(g)) { Image(nsImage: c).resizable().aspectRatio(contentMode: .fit).frame(width: 29, height: 44).clipShape(RoundedRectangle(cornerRadius: 4)) }
                    Text(String(g.char)).font(.system(size: 12, weight: .semibold)).foregroundStyle(m.excluded.contains(i) ? Theme.t2 : Theme.text).strikethrough(m.excluded.contains(i))
                }
                .frame(width: 33).padding(.vertical, 4)
                .background(editing == i ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 7))
                .opacity(m.excluded.contains(i) ? 0.5 : 1)
                .contentShape(Rectangle())
                .onTapGesture { draft = String(g.char); editing = i }
                .popover(isPresented: Binding(get: { editing == i }, set: { if !$0 { editing = nil } }), arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.t("idf.letter.help")).font(.system(size: 12)).foregroundStyle(Theme.t2)
                        HStack(spacing: 6) {
                            TextField("", text: $draft).textFieldStyle(.roundedBorder).frame(width: 44)
                                .onSubmit { apply(i) }
                            Button("OK") { apply(i) }.buttonStyle(IdfButton(primary: true))
                        }
                        Button(m.excluded.contains(i) ? L.t("idf.letter.restore") : L.t("idf.letter.exclude")) { m.toggleExcluded(i); editing = nil }.buttonStyle(IdfButton())
                    }.padding(12).frame(width: 230)
                }
            }
        }
    }
    func apply(_ i: Int) {
        if let c = draft.trimmingCharacters(in: .whitespaces).last, FM.slotOf[c] != nil, c != line.glyphs[i].char { m.correct(i, to: c) }
        editing = nil
    }
}

struct Seg<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var sel: T
    var body: some View {
        HStack(spacing: 3) {
            ForEach(items.indices, id: \.self) { i in
                Text(items[i].1).font(.system(size: 14, weight: sel == items[i].0 ? .semibold : .regular)).lineLimit(1)
                    .padding(.horizontal, 13).padding(.vertical, 6)
                    .foregroundStyle(sel == items[i].0 ? IdfColors.chosenText : IdfColors.sub)
                    .background(sel == items[i].0 ? IdfColors.chosen : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .contentShape(Rectangle()).onTapGesture { sel = items[i].0 }
            }
        }.padding(3).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r)).fixedSize()
    }
}

private struct SrcBadge: View {
    let face: FMFace
    @ObservedObject var cat = Catalog.shared
    var body: some View {
        let t = face.src == "lib" ? (cat.fonts.first { $0.id == face.ref }.map { cat.libName($0.lib) } ?? L.t("idf.src.lib")) : face.src == "sys" ? L.t("idf.src.sys") : L.t("idf.src.gf")
        Text(t.isEmpty ? L.t("idf.src.lib") : t).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            .padding(.horizontal, 9).padding(.vertical, 2)
            .foregroundStyle(IdfColors.sub)
            .background(Theme.ctl, in: Capsule())
    }
}

struct ScoreBar: View {
    let value: Int
    var body: some View {
        HStack(spacing: 6) {
            Text("\(value) %").font(.system(size: 14, weight: .semibold)).monospacedDigit().lineLimit(1).fixedSize()
            ZStack(alignment: .leading) { Capsule().fill(Theme.ctl); Capsule().fill(Theme.acc).frame(width: 64 * CGFloat(value) / 100) }.frame(width: 64, height: 5)
        }.fixedSize()
    }
}

/// Bouton d'action selon l'origine de la police.
struct HitAction: View {
    /// Active (bibliothèque) ou installe (Google Fonts) la police, et mémorise ce choix.
    @MainActor static func perform(_ face: FMFace) {
        switch face.src {
        case "lib":
            if let r = Catalog.shared.fonts.first(where: { $0.id == face.ref }), !r.enabled { IdentifyModel.shared.confirmFont(face); Catalog.shared.setActive([r], on: true) }
        case "gf":
            if !Downloads.shared.isBusy(face.family), let f = RemoteCatalog.shared.families.first(where: { $0.id == face.ref }) { IdentifyModel.shared.confirmFont(face); Downloads.shared.install(f) }
        default: break
        }
    }
    let face: FMFace
    @ObservedObject var cat = Catalog.shared
    @ObservedObject var dl = Downloads.shared
    var body: some View {
        switch face.src {
        case "lib":
            if let r = cat.fonts.first(where: { $0.id == face.ref }) {
                if r.enabled { Text(L.t("idf.active") + " ✓").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.ok) }
                else { Button(L.t("idf.activate")) { HitAction.perform(face) }.buttonStyle(IdfButton(primary: true)) }
            }
        case "gf":
            if dl.isBusy(face.family) { Text(L.t("idf.installing")).font(.system(size: 14)).foregroundStyle(IdfColors.sub) }
            else if RemoteCatalog.shared.families.contains(where: { $0.id == face.ref }) { Button(L.t("idf.install")) { HitAction.perform(face) }.buttonStyle(IdfButton(primary: true)) }
        default:
            EmptyView()
        }
    }
}

func AVMakeRectFit(_ s: CGSize, in box: CGSize) -> CGSize {
    guard s.width > 0, s.height > 0 else { return box }
    let k = min(box.width / s.width, box.height / s.height)
    return CGSize(width: s.width * k, height: s.height * k)
}

private struct PerLetter: View {
    let line: FMLine
    let hit: FMHit
    var body: some View {
        let vals = hit.perGlyph.filter { $0.isFinite }.sorted()
        let med = vals.isEmpty ? 0 : vals[vals.count / 2]
        HStack(spacing: 4) {
            Text(L.t("idf.byletter")).font(.system(size: 12)).foregroundStyle(Theme.t2).padding(.trailing, 6)
            ForEach(Array(line.glyphs.enumerated()), id: \.offset) { i, g in
                let d = hit.perGlyph.indices.contains(i) ? hit.perGlyph[i] : .nan
                VStack(spacing: 3) {
                    Text(String(g.char)).font(.system(size: 12, weight: .semibold))
                    Capsule().fill(!d.isFinite ? Theme.ctl : d > max(med * 3, 0.012) ? Theme.warn : Theme.ok).frame(width: 16, height: 4)
                }.frame(width: 22)
            }
        }
    }
}

// MARK: C · Planche

private struct SheetView: View {
    @ObservedObject var m = IdentifyModel.shared
    /// Une colonne par lettre distincte, 7 au plus (la planche tient dans la largeur).
    static func unique(_ g: [FMGlyph]) -> [(Int, FMGlyph)] {
        var seen = Set<Character>(), out: [(Int, FMGlyph)] = []
        for (i, x) in g.enumerated() where seen.insert(x.char).inserted { out.append((i, x)); if out.count == 7 { break } }
        return out
    }
    var body: some View {
        if let l = m.line, let img = m.image {
            let gl = Self.unique(l.glyphs)
            ScrollView([.vertical, .horizontal]) {
                Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                    GridRow {
                        Text(L.t("idf.sheet.font")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t2).gridColumnAlignment(.leading)
                        ForEach(gl.indices, id: \.self) { i in Text(String(gl[i].1.char)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t2) }
                        Text(L.t("idf.score")).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t2)
                    }
                    GridRow {
                        VStack(alignment: .leading, spacing: 1) { Text(L.t("idf.sheet.image")).font(.system(size: 13, weight: .semibold)); Text(L.t("idf.sheet.cut")).font(.system(size: 11)).foregroundStyle(Theme.t2) }
                            .frame(width: 120, alignment: .leading).padding(.horizontal, 8).frame(height: 46).background(Theme.card, in: RoundedRectangle(cornerRadius: 6))
                        ForEach(gl.indices, id: \.self) { i in
                            Group { if let c = FMDraw.crop(img, gl[i].1.rect, pad: 2) { Image(nsImage: c).resizable().aspectRatio(contentMode: .fit).padding(3) } else { Color.clear } }
                                .frame(width: 38, height: 46).background(Theme.card, in: RoundedRectangle(cornerRadius: 6))
                        }
                        Color.clear.frame(width: 52, height: 46)
                    }
                    ForEach(m.hits.prefix(8)) { h in
                        let vals = h.perGlyph.filter { $0.isFinite }.sorted()
                        let med = vals.isEmpty ? 0 : vals[vals.count / 2]
                        GridRow {
                            VStack(alignment: .leading, spacing: 2) { Text(h.face.name).font(.system(size: 13, weight: .semibold)).lineLimit(1); SrcBadge(face: h.face) }
                                .frame(width: 120, alignment: .leading).padding(.horizontal, 8).frame(height: 46)
                                .background(m.selected == h.id ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 6))
                            ForEach(gl.indices, id: \.self) { i in
                                let d = h.perGlyph.indices.contains(gl[i].0) ? h.perGlyph[gl[i].0] : .nan
                                GlyphCell(face: h.face, ch: gl[i].1.char, side: 36, capMode: l.capMode)
                                    .frame(width: 38, height: 46)
                                    .background(d.isFinite && d > max(med * 3, 0.012) ? IdfColors.mismatch : (m.selected == h.id ? Theme.onFill : Theme.card), in: RoundedRectangle(cornerRadius: 6))
                            }
                            Text("\(h.similarity) %").lineLimit(1).font(.system(size: 13)).monospacedDigit().frame(width: 52, height: 46)
                                .background(m.selected == h.id ? Theme.onFill : Theme.card, in: RoundedRectangle(cornerRadius: 6))
                        }
                        .contentShape(Rectangle()).onTapGesture { m.pick(h.id) }
                    }
                }
            }
        }
    }
}

/// Pour les essais : les fenêtres que SwiftUI ne montre pas dans la capture du panneau.
enum IdfPreview {
    @MainActor static func settings() -> AnyView { AnyView(SettingsPopover()) }
    @MainActor static func detail() -> AnyView { AnyView(DetailSheet(isPresented: .constant(true))) }
}

/// Numéro de la tâche en cours, lisible depuis n'importe quel fil.
final class JobGate: @unchecked Sendable {
    private var v = 0
    private let lock = NSLock()
    func set(_ x: Int) { lock.lock(); v = x; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return v }
}
