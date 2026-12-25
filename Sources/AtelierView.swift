// mFONTS — Atelier « Créer une typo » : importer les feuilles remplies, vérifier les glyphes, générer et installer.
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class Atelier: ObservableObject {
    static let shared = Atelier()

    struct Source: Identifiable { let id = UUID(); let file: String; let face: Int?; let read: Int; let total: Int; let error: String? }

    @Published var step = 0
    @Published private(set) var faces: [Int: TypoBuilder.FaceGlyphs] = [:]
    @Published private(set) var sources: [Source] = []
    @Published private(set) var glyphs: [String: FontGlyph] = [:]
    @Published private(set) var order: [String] = []
    @Published private(set) var composed: Set<String> = []
    @Published private(set) var empty: [String] = []
    @Published private(set) var preview: CTFont?
    @Published private(set) var report: TypoBuilder.Report?
    @Published var selected: String?
    @Published var name = L.t("ate.default.name") { didSet { schedulePreview() } }
    @Published var options = TypoOptions() { didSet { if options != oldValue { rebuild() } } }
    @Published var formats: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "atelier.formats") ?? ["ttf"]) {
        didSet { UserDefaults.standard.set(Array(formats).sorted(), forKey: "atelier.formats") }
    }
    @Published private(set) var busy = false
    @Published private(set) var building = false
    @Published var message: String?
    @Published var lang = L.lang
    private var spec: FontSpec?
    private var ttf = Data()
    private var previewTask: Task<Void, Never>?
    private var generation = 0
    private var buildTask: Task<Void, Never>?
    private var pending: [URL] = []
    private var advance = false

    private init() {
        // Fichiers envoyés par mPLUME : lus comme un dépôt.
        PlumeLink.shared.onReceive = { [weak self] url in self?.add([url]) }
    }

    nonisolated static let maxPages = 12
    nonisolated static let maxPixels = 7000
    nonisolated static let fileTypes: [UTType] = [.pdf, .png, .jpeg, .heic, .tiff, UTType(filenameExtension: "mplume") ?? .json]

    // MARK: import

    /// Ajout depuis l'extérieur (mPLUME par le réseau, glisser-déposer).
    func add(_ urls: [URL]) { importFiles(urls) }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if busy { pending += urls; return }       // déposés pendant une lecture : lus juste après
        busy = true; message = nil
        let hint = lang
        Task.detached(priority: .userInitiated) {
            // Lecture et contours hors du fil principal ; l'encre des cases est libérée page par page.
            var found: [(String, Result<TypoBuilder.FaceGlyphs, Error>)] = []
            for u in urls {
                if u.pathExtension.lowercased() == "mplume" {
                    let sig = SignArt.fromPlume(u)
                    if let sig { await MainActor.run { SignStore.shared.receive(sig); self.message = L.t("sig.received") } }
                    let read = Result { try PlumeImport.read(u) }
                    // Un envoi qui ne porte qu'une signature n'est pas une erreur.
                    if sig != nil, case .failure(let e) = read, case PlumeError.empty = e { continue }
                    found.append((u.lastPathComponent, read))
                    continue
                }
                // Une page à la fois : rendue, lue, puis libérée.
                let pages = Self.pageSource(u)
                if pages.count == 0 { found.append((u.lastPathComponent, .failure(SheetError.unreadable))); continue }
                for n in 0..<pages.count {
                    autoreleasepool {
                        guard let img = pages.image(n) else { found.append((u.lastPathComponent, .failure(SheetError.unreadable))); return }
                        found.append((u.lastPathComponent, Result { TypoBuilder.glyphs(try SheetReader.read(img, langHint: hint)) }))
                    }
                }
            }
            let done = found
            await MainActor.run { self.finishImport(done) }
        }
    }

    /// Pages d'un fichier, produites une à une : PDF rendu à 300 ppp, ou image (TIFF multipage compris) réduite à 7000 px au plus.
    struct Pages { let count: Int; let image: (Int) -> CGImage? }
    nonisolated static func pageSource(_ u: URL) -> Pages {
        if u.pathExtension.lowercased() == "pdf" {
            guard let doc = CGPDFDocument(u as CFURL) else { return Pages(count: 0) { _ in nil } }
            return Pages(count: min(doc.numberOfPages, maxPages)) { SheetReader.renderPage(doc, $0 + 1) }
        }
        guard let src = CGImageSourceCreateWithURL(u as CFURL, nil) else { return Pages(count: 0) { _ in nil } }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                     kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true]
        return Pages(count: min(CGImageSourceGetCount(src), maxPages)) { CGImageSourceCreateThumbnailAtIndex(src, $0, opts as CFDictionary) }
    }
    nonisolated static func load(_ u: URL) -> [CGImage] { let p = pageSource(u); return (0..<p.count).compactMap(p.image) }

    private func finishImport(_ found: [(String, Result<TypoBuilder.FaceGlyphs, Error>)]) {
        for (file, r) in found {
            switch r {
            case .success(let s):
                faces[s.face] = s
                sources.removeAll { $0.face == s.face }
                sources.append(Source(file: file, face: s.face, read: s.read, total: s.total, error: nil))
                if lang != s.lang && s.face < 3 { lang = s.lang }
            case .failure(let e):
                let msg = (e as? SheetError)?.description ?? (e as? PlumeError)?.description ?? e.localizedDescription
                sources.append(Source(file: file, face: nil, read: 0, total: 0, error: msg))
            }
        }
        sources.sort { ($0.face ?? 9) < ($1.face ?? 9) }
        busy = false
        advance = true
        rebuild()
        if !pending.isEmpty { let next = pending; pending = []; importFiles(next) }
    }

    func removeSource(_ s: Source) {
        sources.removeAll { $0.id == s.id }
        if let f = s.face { faces[f] = nil; rebuild() }
    }

    // MARK: police

    /// Recalcule la police hors du fil principal (accents composés, liaisons, crénage) ; seule la dernière demande compte.
    func rebuild() {
        generation += 1
        let gen = generation, all = Array(faces.values), opts = options, fam = familyName
        let sorted = all.sorted { $0.face < $1.face }
        var g: [String: FontGlyph] = [:], o: [String] = []
        for f in sorted { for (k, gl) in f.glyphs where g[k] == nil { g[k] = gl; o.append(k) } }
        for f in sorted { for (k, gl) in f.alts where g[k] != nil && g[k + " · 2"] == nil && opts.alternates { g[k + " · 2"] = gl; o.append(k + " · 2") } }
        glyphs = g; order = o; composed = []
        empty = sorted.flatMap(\.empty).filter { g[$0] == nil }
        if selected == nil || g[selected!] == nil { selected = o.first }
        guard !all.isEmpty else { spec = nil; report = nil; preview = nil; ttf = Data(); building = false; return }
        building = true
        buildTask?.cancel()
        buildTask = Task.detached(priority: .userInitiated) {
            let (sp, rep) = TypoBuilder.spec(family: fam, faces: all, options: opts)
            if Task.isCancelled { return }
            await MainActor.run {
                guard gen == self.generation else { return }
                self.spec = sp; self.report = rep; self.building = false
                for (k, gl) in rep.composed where self.glyphs[k] == nil { self.glyphs[k] = gl; self.order.append(k); self.composed.insert(k) }
                self.empty = rep.empty
                self.makePreview()
                if self.advance && !self.glyphs.isEmpty && self.step == 0 { self.step = 1 }
                self.advance = false
            }
        }
    }

    var familyName: String {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines).filter { !$0.isNewline }
        var f = String((n.isEmpty ? L.t("ate.default.name") : n).prefix(48))
        while f.utf16.count > 63 { f.removeLast() }       // accents empilés : le nom reste court en octets
        return f.isEmpty ? L.t("ate.default.name") : f
    }

    /// Le nom change : seule la police est réécrite (les contours sont déjà calculés).
    private func schedulePreview() {
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.makePreview()
        }
    }

    private func current() -> FontSpec? {
        guard var s = spec, s.glyphs.count > 1 else { return nil }
        s.family = familyName
        return s
    }

    private func makePreview() {
        guard let s = current() else { preview = nil; ttf = Data(); return }
        ttf = FontWriter.ttf(s)
        if let d = (CTFontManagerCreateFontDescriptorsFromData(ttf as CFData) as? [CTFontDescriptor])?.first { preview = CTFontCreateWithFontDescriptor(d, 24, nil) }
        else { preview = nil }
    }

    var fileBase: String { Self.fileBase(familyName) }
    static func fileBase(_ family: String) -> String {
        let safe = String(family.map { "/:\\?%*|\"<>".contains($0) ? "-" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return (safe.isEmpty ? "-" : safe) + " " + FontWriter.fingerprint(family)
    }
    var installURL: URL { Self.folder.appendingPathComponent(fileBase + ".ttf") }
    /// Dossier de la bibliothèque « Mes écritures » (les essais automatiques gardent l'ancien dossier).
    static var folder: URL {
        guard Catalog.storeEnabled else {
            let u = Catalog.dataDir.appendingPathComponent("Mes écritures", isDirectory: true)
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }
        return Catalog.shared.folder(for: LibRec(id: "ecritures", name: L.t("ate.lib"), color: "#2C9ED6"))
    }

    func install() {
        // Toujours la police du nom affiché, même si l'aperçu n'a pas encore suivi la dernière frappe.
        previewTask?.cancel()
        makePreview()
        guard !ttf.isEmpty, !building else { return }
        do {
            try ttf.write(to: installURL, options: .atomic)
            let n = Catalog.shared.addFiles([installURL], library: LibRec(id: "ecritures", name: L.t("ate.lib"), color: "#2C9ED6"))
            message = n > 0 ? L.t("ate.done", familyName) : L.t("ate.fail")
        } catch { message = L.t("ate.fail") }
    }

    /// Fichiers des formats cochés, prêts à écrire.
    func files() -> [(String, Data)] {
        guard let s = current() else { return [] }
        var out: [(String, Data)] = []
        if formats.contains("ttf") { out.append(("ttf", FontWriter.ttf(s))) }
        let otf = formats.contains("otf") || formats.contains("woff2") ? FontWriter.otf(s) : Data()
        if formats.contains("otf") { out.append(("otf", otf)) }
        if formats.contains("woff2"), let w = FontWriter.woff2(otf) { out.append(("woff2", w)) }
        return out
    }

    func export() {
        previewTask?.cancel()
        guard !building, !formats.isEmpty else { return }
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.prompt = L.t("ate.export.here")
        guard p.runModal() == .OK, let dir = p.url else { return }
        let out = files()
        var urls: [URL] = []
        for (ext, d) in out {
            let u = dir.appendingPathComponent(fileBase + "." + ext)
            if (try? d.write(to: u, options: .atomic)) != nil { urls.append(u) }
        }
        message = urls.count == out.count && !out.isEmpty ? L.t("ate.exported", urls.count) : L.t("ate.fail")
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    /// Dossier proposé pour la feuille : le dernier utilisé s'il existe encore, sinon le Bureau.
    static var pdfFolder: URL {
        get {
            var dir: ObjCBool = false
            if let p = UserDefaults.standard.string(forKey: "atelier.pdfFolder"), FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue { return URL(fileURLWithPath: p) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        set { UserDefaults.standard.set(newValue.path, forKey: "atelier.pdfFolder") }
    }

    func savePDF(to u: URL) {
        Self.pdfFolder = u.deletingLastPathComponent()
        let ok = TemplatePDF.write(to: u, lang: lang)
        message = ok ? L.t("ate.saved") : L.t("ate.fail")
        if ok { NSWorkspace.shared.activateFileViewerSelecting([u]) }
    }

    func chooseFiles() {
        let p = NSOpenPanel(); p.allowsMultipleSelection = true
        p.allowedContentTypes = Self.fileTypes
        if p.runModal() == .OK { importFiles(p.urls) }
    }
}

// MARK: vue

private enum A {
    static let action = Color(red: 0xfb / 255, green: 0xbf / 255, blue: 0x24 / 255)
    static let actionText = Color(red: 0x2b / 255, green: 0x26 / 255, blue: 0x19 / 255)
    static let ink = Color(nsColor: NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? NSColor(srgbRed: 0xe4 / 255, green: 0xdc / 255, blue: 0xcb / 255, alpha: 1)
            : NSColor(srgbRed: 0x1d / 255, green: 0x2b / 255, blue: 0x4f / 255, alpha: 1) })
}

struct ABtn: ButtonStyle {
    var kind = 0   // 0 neutre, 1 bleu, 2 ambre
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: 13, weight: .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(!enabled ? Theme.t2 : kind == 1 ? Theme.onAcc : kind == 2 ? A.actionText : Theme.text)
            .padding(.horizontal, 14).frame(height: 28)
            // Désactivé : surface neutre plutôt qu'une couleur éteinte (l'ambre atténué vire au brun sur le fond sombre).
            .background(!enabled || kind == 0 ? Theme.ctl : kind == 1 ? Theme.acc : A.action, in: RoundedRectangle(cornerRadius: Theme.r))
            .opacity(!enabled ? 0.7 : c.isPressed ? 0.75 : 1)
    }
}

/// Dessin d'un glyphe (unités de police, y vers le haut) centré dans son cadre.
struct GlyphShape: View {
    let glyph: FontGlyph?
    var guides = false
    var outline = false
    var body: some View {
        Canvas { ctx, size in
            let top = (TypoCell.capHeight + TypoCell.accentZone) * TypoBuilder.unitsPerMM, bottom = -TypoCell.descender * TypoBuilder.unitsPerMM
            let s = size.height / (top - bottom)
            func y(_ u: Double) -> Double { (top - u) * s }
            if guides {
                for (u, w) in [(0.0, 1.5), (TypoCell.xHeight * TypoBuilder.unitsPerMM, 1.0), (TypoCell.capHeight * TypoBuilder.unitsPerMM, 0.8), (bottom + 2, 0.8)] {
                    var p = Path(); p.move(to: CGPoint(x: 0, y: y(u))); p.addLine(to: CGPoint(x: size.width, y: y(u)))
                    ctx.stroke(p, with: .color(Theme.acc.opacity(0.35)), style: StrokeStyle(lineWidth: w, dash: u == 0 ? [] : [4, 4]))
                }
            }
            guard let g = glyph else { return }
            let fit = min(s, size.width * 0.9 / max(1, Double(g.advance)))
            var t = CGAffineTransform(translationX: (size.width - Double(g.advance) * fit) / 2, y: y(0) + (s - fit) * 0)
            t = t.scaledBy(x: fit, y: -fit)
            let p = Path(g.path).applying(t)
            if outline { ctx.stroke(p, with: .color(Theme.acc), lineWidth: 1.5) } else { ctx.fill(p, with: .color(A.ink)) }
        }
    }
}

struct AtelierView: View {
    @ObservedObject var a = Atelier.shared
    @State private var reviewOnly = false
    @State private var outline = false
    @State private var sample = L.t("ate.preview")
    @State private var dropping = false
    @State private var savingPDF = false
    @State var writing = false
    @State var signing = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L.t("ate.title") + " · " + a.familyName).font(.system(size: 16, weight: .bold)).lineLimit(1)
                Spacer()
                if a.busy || a.building { ProgressView().controlSize(.small); Text(L.t(a.busy ? "ate.reading" : "ate.building")).font(.system(size: 12)).foregroundStyle(Theme.t2) }
                HStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { i in
                        Text(L.t("ate.step\(i + 1)")).font(.system(size: 12.5, weight: a.step == i ? .semibold : .regular))
                            .foregroundStyle(a.step == i ? Theme.selText : Theme.t2)
                            .padding(.horizontal, 14).padding(.vertical, 5)
                            .background(a.step == i ? Theme.selFill : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                            .contentShape(Rectangle()).onTapGesture { a.step = i }
                    }
                }.padding(3).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
            }.padding(.horizontal, 16).frame(height: 52).background(Theme.chrome)
            Divider().opacity(0.5)
            Group {
                switch a.step {
                case 0: importStep
                case 1: verifyStep
                default: generateStep
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let m = a.message {
                HStack { Text(m).font(.system(size: 12)); Spacer(); Button { a.message = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain) }
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.onFill)
            }
            bottomBar
        }
        .background(Theme.bg)
        .sheet(isPresented: $writing) { InkCaptureView(shown: $writing) }
        .sheet(isPresented: $signing) { SignatureView(shown: $signing) }
        .sheet(isPresented: $savingPDF) { SavePDFSheet(shown: $savingPDF).presentationBackground(Theme.bg) }
        .onAppear {
            // La liaison ne démarre qu'à l'ouverture de l'Atelier : pas de demande d'autorisation réseau ou Bluetooth sans raison.
            if !CommandLine.arguments.contains(where: { $0.hasPrefix("--selftest") }) { PlumeLink.shared.start() }
        }
    }

    // MARK: 1 · importer

    private var sheetLanguageLabel: some View { Text(L.t("ate.sheet.lang")).foregroundStyle(Theme.t2).lineLimit(1).fixedSize() }
    private var sheetLanguagePicker: some View {
        Picker("", selection: $a.lang) { Text("Français").tag("fr"); Text("English").tag("en"); Text("Español").tag("es"); Text("Italiano").tag("it") }
            .labelsHidden().fixedSize()
    }
    private var sheetSaveButton: some View { Button(L.t("ate.sheet.save")) { savingPDF = true }.buttonStyle(ABtn(kind: 1)).fixedSize() }

    var importStep: some View {
        ScrollView {
            VStack(spacing: 12) {
                // Deux façons d'écrire, côte à côte et de même hauteur.
                HStack(alignment: .top, spacing: 12) {
                    card(fill: true) {
                        title("doc.text", L.t("ate.sheet.title"))
                        Text(L.t("ate.sheet.text")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        // Libellé trop long pour la carte (français) : il passe au-dessus au lieu d'être coupé lettre par lettre.
                        ViewThatFits(in: .horizontal) {
                            HStack { sheetLanguageLabel; sheetLanguagePicker; Spacer(); sheetSaveButton }
                            VStack(alignment: .leading, spacing: 6) {
                                sheetLanguageLabel
                                HStack { sheetLanguagePicker; Spacer(); sheetSaveButton }
                            }
                        }
                    }
                    card(fill: true) {
                        title("applepencil.and.scribble", L.t("ate.tablet.title"))
                        Text(L.t("ate.tablet.text")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        PlumeLinkCard().padding(10).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
                    }
                    card(fill: true) {
                        title("scribble.variable", L.t("ink.card.title"))
                        Text(L.t("ink.card.text")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        HStack { Spacer(); Button(L.t("ink.card.open")) { writing = true }.buttonStyle(ABtn(kind: 1)) }
                    }
                }.fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .top, spacing: 12) {
                    card(fill: true) { SignatureCard(open: $signing) }
                    card(fill: true) { LiaisonCard(a: a) }
                }.fixedSize(horizontal: false, vertical: true)
                // Ce qui est arrivé : une place par page, et la zone de dépôt.
                card {
                    HStack {
                        title("tray.and.arrow.down", L.t("ate.drop.title"))
                        Spacer()
                        Button(L.t("ate.drop.choose")) { a.chooseFiles() }.buttonStyle(ABtn()).disabled(a.busy)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 8)], spacing: 8) {
                        ForEach([0, 1, 2, PlumeImport.face], id: \.self) { f in slot(f) }
                    }
                    ForEach(a.sources.filter { s in s.face.map { ![0, 1, 2, PlumeImport.face].contains($0) } ?? true }) { s in sourceRow(s) }
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc").foregroundStyle(dropping ? Theme.acc : Theme.t2)
                        Text(L.t("ate.drop.text")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }.font(.system(size: 12)).padding(.horizontal, 12).padding(.vertical, 10)
                    .background(dropping ? Theme.onFill : Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
                }
                .dropDestination(for: URL.self) { urls, _ in a.importFiles(urls); return true } isTargeted: { dropping = $0 }
            }.padding(14)
        }
    }

    func title(_ icon: String, _ t: String) -> some View {
        Label { Text(t).font(.system(size: 14, weight: .bold)) } icon: { Image(systemName: icon).foregroundStyle(Theme.t2) }
    }

    /// Une page attendue : reçue (avec ce qui a été lu) ou en attente.
    func slot(_ f: Int) -> some View {
        let s = a.sources.last { $0.face == f }
        let blank = s.map { $0.error == nil && $0.read == 0 } ?? false   // feuille de texte sans phrase comprise
        let bad = s?.error != nil || blank
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: s == nil ? "circle.dashed" : bad ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.system(size: 15)).foregroundStyle(s == nil ? Theme.t2 : bad ? Theme.warn : Theme.ok).frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(L.t("ate.face\(f)")).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(L.t("ate.slot\(f)")).font(.system(size: 11.5)).foregroundStyle(Theme.t2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Group {
                    if let s {
                        Text(s.error ?? (f == 2 ? textSummary : blank ? L.t("ate.blank") : L.t(f == PlumeImport.face ? "ate.read.plume" : "ate.read", s.read, s.total)))
                            .foregroundStyle(bad ? Theme.warn : Theme.text)
                    } else {
                        Text(L.t("ate.slot.wait")).foregroundStyle(Theme.t2)
                    }
                }.font(.system(size: 11.5)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let s {
                Button { a.removeSource(s) } label: { Image(systemName: "xmark").foregroundStyle(Theme.t2) }.buttonStyle(.plain).help(L.t("ate.remove"))
            }
        }.padding(10).frame(maxWidth: .infinity, minHeight: 74, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
    }

    func sourceRow(_ s: Atelier.Source) -> some View {
        HStack(spacing: 8) {
            let blank = s.error == nil && s.face != 2 && s.read == 0
            let bad = s.error != nil || blank
            Image(systemName: bad ? "exclamationmark.triangle.fill" : s.face == 2 ? "text.alignleft" : s.face == PlumeImport.face ? "applepencil.and.scribble" : "checkmark.circle.fill")
                .foregroundStyle(bad ? Theme.warn : Theme.ok)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.face.map { L.t("ate.face\($0)") } ?? s.file).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                Text(s.error ?? (s.face == 2 ? textSummary : blank ? L.t("ate.blank") : L.t(s.face == PlumeImport.face ? "ate.read.plume" : "ate.read", s.read, s.total)))
                    .font(.system(size: 11.5)).foregroundStyle(bad ? Theme.warn : Theme.t2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button { a.removeSource(s) } label: { Image(systemName: "xmark").foregroundStyle(Theme.t2) }.buttonStyle(.plain).help(L.t("ate.remove"))
        }.padding(8).background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
    }

    /// Ce que la feuille de texte a appris.
    var textSummary: String {
        guard let t = a.report?.text ?? a.faces[2]?.text, t.lines > 0 else { return L.t("ate.text.none") }
        guard t.joinRatio != nil else { return L.t("ate.text.lines", t.lines) }
        return L.t("ate.text.lines", t.lines) + " · " + L.t(t.joined ? "ate.text.joined" : "ate.text.apart")
    }

    // MARK: 2 · vérifier

    var verifyStep: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    chip(L.t("ate.all", a.order.count), on: !reviewOnly) { reviewOnly = false }
                    chip(L.t("ate.review", a.empty.count), on: reviewOnly) { reviewOnly = true }
                    Spacer()
                }
                if a.order.isEmpty && a.empty.isEmpty {
                    Text(L.t("ate.none")).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 6)], spacing: 6) {
                            if !reviewOnly { ForEach(a.order, id: \.self) { k in tile(k, a.glyphs[k], warn: false) } }
                            ForEach(a.empty, id: \.self) { k in tile(k, nil, warn: true) }
                        }
                    }
                }
            }.padding(10).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            inspector.frame(width: 290)
        }.padding(12)
    }

    func tile(_ k: String, _ g: FontGlyph?, warn: Bool) -> some View {
        let on = a.selected == k
        return ZStack(alignment: .topLeading) {
            GlyphShape(glyph: g).padding(.top, 12).padding(.bottom, 4)
            Text(k).font(.system(size: 10.5)).foregroundStyle(Theme.t2).padding(.leading, 6).padding(.top, 3)
            if warn { Circle().fill(Theme.warn).frame(width: 7, height: 7).frame(maxWidth: .infinity, alignment: .trailing).padding(6) }
            else if a.composed.contains(k) { Image(systemName: "plus").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.acc).frame(maxWidth: .infinity, alignment: .trailing).padding(5) }
        }
        .frame(height: 64)
        .background(on ? Theme.selFill.opacity(0.55) : Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
        .contentShape(Rectangle()).onTapGesture { a.selected = k }
        .help(warn ? L.t("ate.empty.case") : a.composed.contains(k) ? L.t("ate.composed") : k)
    }

    var inspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let k = a.selected {
                Text(k).font(.system(size: 15, weight: .bold)) + Text("  " + (a.glyphs[k] == nil ? L.t("ate.empty.case") : "")).foregroundStyle(Theme.warn)
                GlyphShape(glyph: a.glyphs[k], guides: true, outline: outline).frame(height: 220)
                    .background(Theme.bg, in: RoundedRectangle(cornerRadius: Theme.r))
                HStack(spacing: 3) {
                    seg(L.t("ate.ink"), !outline) { outline = false }
                    seg(L.t("ate.outline"), outline) { outline = true }
                }.padding(3).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                if let g = a.glyphs[k] {
                    let b = g.path.boundingBoxOfPath
                    Text(L.t("ate.glyph.meta", g.advance, Int(b.height))).font(.system(size: 12)).foregroundStyle(Theme.t2)
                    if a.composed.contains(k) { Text(L.t("ate.composed")).font(.system(size: 12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }
                    else if k.hasSuffix(" · 2") { Text(L.t("ate.alt.help")).font(.system(size: 12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }
                } else {
                    Text(L.t("ate.empty.help")).font(.system(size: 12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L.t("ate.none")).foregroundStyle(Theme.t2)
            }
            Spacer()
        }.padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: 3 · générer

    var generateStep: some View {
        ScrollView {
            card {
                Text(L.t("ate.name")).font(.system(size: 14, weight: .bold))
                TextField(L.t("ate.default.name"), text: $a.name).textFieldStyle(.roundedBorder).frame(maxWidth: 360)
                Text(L.t("ate.options")).font(.system(size: 14, weight: .bold)).padding(.top, 6)
                Toggle(L.t("ate.opt.alt"), isOn: $a.options.alternates)
                Toggle(L.t("ate.opt.compose"), isOn: $a.options.compose)
                Toggle(L.t("ate.opt.kern"), isOn: $a.options.kerning)
                if a.faces[PlumeImport.face]?.harmonized != nil {
                    HStack {
                        Text(L.t("ate.opt.size"))
                        Picker("", selection: $a.options.harmonize) {
                            Text(L.t("ate.opt.size.on")).tag(true)
                            Text(L.t("ate.opt.size.off")).tag(false)
                        }.labelsHidden().fixedSize()
                    }.help(L.t("ate.opt.size.help"))
                }
                HStack {
                    Text(L.t("ate.opt.joins"))
                    Picker("", selection: $a.options.joins) {
                        Text(L.t("ate.opt.joins.auto", L.t(a.report?.cursive == true ? "ate.text.joined" : "ate.text.apart").lowercased())).tag(Bool?.none)
                        Text(L.t("ate.opt.joins.on")).tag(Bool?.some(true))
                        Text(L.t("ate.opt.joins.off")).tag(Bool?.some(false))
                    }.labelsHidden().fixedSize()
                }.help(L.t("ate.opt.joins.help"))
                if let r = a.report {
                    Text(L.t("ate.stats", r.glyphs, r.alternates, r.composed.count, r.kerning)).font(.system(size: 12)).foregroundStyle(Theme.t2)
                }
                Text(L.t("ate.formats")).font(.system(size: 14, weight: .bold)).padding(.top, 6)
                HStack(spacing: 6) {
                    ForEach(["ttf", "otf", "woff2"], id: \.self) { f in
                        chip(f.uppercased(), on: a.formats.contains(f)) { if a.formats.contains(f) { a.formats.remove(f) } else { a.formats.insert(f) } }
                    }
                    Spacer().frame(width: 8)
                    Button(L.t("ate.export")) { a.export() }.buttonStyle(ABtn()).disabled(a.preview == nil || a.building || a.formats.isEmpty)
                }
                Text(L.t("ate.formats.help")).font(.system(size: 12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                if !a.empty.isEmpty {
                    Text(L.t("ate.missing", a.empty.joined(separator: " "))).font(.system(size: 12)).foregroundStyle(Theme.warn).padding(.top, 6).fixedSize(horizontal: false, vertical: true)
                }
                Text(L.t("ate.where")).font(.system(size: 12)).foregroundStyle(Theme.t2).padding(.top, 6)
            }.padding(14)
            card {
                Text(L.t("ate.preview.label")).font(.system(size: 14, weight: .bold))
                TextField("", text: $sample).textFieldStyle(.roundedBorder)
                if let f = a.preview {
                    Text(sample).font(Font(CTFontCreateCopyWithAttributes(f, 40, nil, nil))).foregroundStyle(A.ink).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
            }.padding(.horizontal, 14)
        }
    }

    // MARK: barre du bas

    var bottomBar: some View {
        HStack(spacing: 12) {
            if let f = a.preview {
                Text(sample).font(Font(f)).foregroundStyle(A.ink).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(L.t("ate.none")).font(.system(size: 12)).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button(L.t("ate.generate")) { a.install() }.buttonStyle(ABtn(kind: 2)).disabled(a.preview == nil || a.busy || a.building)
        }.padding(.horizontal, 16).padding(.vertical, 10).background(Theme.chrome)
    }

    // MARK: petites pièces

    func card<C: View>(fill: Bool = false, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: c).font(.system(size: 13)).padding(14)
            .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
    }
    func chip(_ t: String, on: Bool, _ act: @escaping () -> Void) -> some View {
        Text(t).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.text : Theme.t2)
            .padding(.horizontal, 10).padding(.vertical, 4).background(on ? Theme.onFill : Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
            .contentShape(Rectangle()).onTapGesture(perform: act)
    }
    func seg(_ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View {
        Text(t).font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.selText : Theme.t2)
            .frame(maxWidth: .infinity).padding(.vertical, 5).background(on ? Theme.selFill : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle()).onTapGesture(perform: act)
    }
}


/// Enregistrement de la feuille, aux couleurs de l'appli (la boîte macOS est dessinée par le système, hors de portée du thème).
struct SavePDFSheet: View {
    @ObservedObject var a = Atelier.shared
    @Binding var shown: Bool
    @State private var name = TypoText.table(Atelier.shared.lang)["title"] ?? "mFONTS"
    @State private var folder = Atelier.pdfFolder

    /// Nom sans « / » ni « : », sans l'extension tapée en double.
    private var clean: String {
        var n = name.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if n.lowercased().hasSuffix(".pdf") { n = String(n.dropLast(4)).trimmingCharacters(in: .whitespaces) }
        while n.hasPrefix(".") { n.removeFirst() }
        return String(n.prefix(120))
    }
    private var file: URL { folder.appendingPathComponent(clean + ".pdf") }
    private var places: [URL] {
        let fm = FileManager.default
        return [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory].compactMap { fm.urls(for: $0, in: .userDomainMask).first }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.t("ate.pdf.title")).font(.system(size: 15, weight: .bold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    Text(L.t("ate.pdf.name")).foregroundStyle(Theme.t2).gridColumnAlignment(.trailing)
                    TextField("", text: $name).textFieldStyle(.roundedBorder).onSubmit(save)
                }
                GridRow {
                    Text(L.t("ate.pdf.where")).foregroundStyle(Theme.t2)
                    Menu {
                        ForEach(places, id: \.self) { u in Button(FileManager.default.displayName(atPath: u.path)) { folder = u } }
                        Divider()
                        Button(L.t("ate.pdf.other")) { other() }
                    } label: {
                        Label(FileManager.default.displayName(atPath: folder.path), systemImage: "folder")
                    }.menuStyle(.borderlessButton).fixedSize()
                    .padding(.horizontal, 10).frame(height: 26).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                    .help(folder.path)
                }
            }
            Text(L.t("ate.pdf.exists")).font(.system(size: 12)).foregroundStyle(Theme.warn)
                .opacity(FileManager.default.fileExists(atPath: file.path) ? 1 : 0)
            HStack(spacing: 8) {
                Spacer()
                Button(L.t("btn.cancel")) { shown = false }.buttonStyle(ABtn()).keyboardShortcut(.cancelAction)
                Button(L.t("ate.pdf.save"), action: save).buttonStyle(ABtn(kind: 1)).keyboardShortcut(.defaultAction).disabled(clean.isEmpty)
            }
        }
        .font(.system(size: 13)).padding(20).frame(width: 460).background(Theme.bg)
    }

    private func save() {
        guard !clean.isEmpty else { return }
        let u = file
        shown = false
        a.savePDF(to: u)
    }

    /// Autre dossier : la boîte macOS, qui sait parcourir le disque.
    private func other() {
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.directoryURL = folder; p.prompt = L.t("ate.pdf.choose")
        if p.runModal() == .OK, let u = p.url { folder = u }
    }
}
