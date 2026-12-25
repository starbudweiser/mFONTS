// mFONTS — moteur de liaisons en solo : lie une police manuscrite déjà faite (TTF ou OTF de mPLUME ou de mFONTS), sans les tracés.
// L'original n'est jamais modifié : la police liée est un nouveau fichier, rangé dans « Mes écritures ».
import SwiftUI
import CoreText
import UniformTypeIdentifiers

enum LiaisonFont {
    enum Bad: Error { case linked, apart, unread
        var key: String { self == .linked ? "lia.already" : self == .apart ? "lia.apart" : "lia.unread" }
    }

    /// Police lue dans `data`, liée et renommée par `rename`.
    static func link(_ data: Data, rename: (String) -> String) throws -> FontSpec {
        var (spec, letters) = try read(data)
        let hand = Liaison.style(Dictionary(letters.filter { l in spec.glyphs.contains { $0.name == l.name && !$0.unicodes.isEmpty } }
            .compactMap { l in spec.glyphs.first { $0.name == l.name }.map { (l.char, $0.path) } }, uniquingKeysWith: { a, _ in a }))
        guard let hand, hand.cursive else { throw Bad.apart }
        let r = Liaison.link(&spec.glyphs, &spec.gsub, letters: letters, hand)
        guard !r.letters.isEmpty else { throw Bad.apart }
        // Crénage d'origine : il ne vaut plus qu'entre une lettre et ce qui n'est pas lié à elle.
        let kern = spec.kern; spec.kern = []
        for (a, b, v) in kern {
            let la = r.letters.contains(a), lb = r.letters.contains(b)
            if la && lb || r.caps.contains(a) && lb { continue }
            let left = la ? [".isol", ".fina", ".finh"].map { a + $0 } : [a], right = lb ? [".isol", ".init"].map { b + $0 } : [b]
            for x in left { for y in right { spec.kern.append((x, y, v)) } }
        }
        spec.family = rename(spec.family); spec.linked = true
        return spec
    }

    /// Glyphes ramenés à 1000 unités, alternance des tracés et crénage ; `letters` : chaque caractère et ses autres tracés.
    static func read(_ data: Data) throws -> (FontSpec, letters: [(name: String, char: String)]) {
        guard data.count > 12, data.count <= 24 << 20, let desc = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { throw Bad.unread }
        let f = CTFontCreateWithFontDescriptor(desc, 1000, nil), n = CTFontGetGlyphCount(f)
        guard (2...8000).contains(n) else { throw Bad.unread }
        if (CTFontCopyName(f, kCTFontVersionNameKey) as String?)?.contains(FontWriter.linkedMark) == true { throw Bad.linked }
        var codes: [CGGlyph: [UInt32]] = [:]
        for u in UInt16(0x20)...0xFFFD where !(0xD800...0xDFFF).contains(u) {
            var c = u, g = CGGlyph(0)
            if CTFontGetGlyphsForCharacters(f, &c, &g, 1), g > 0, Int(g) < n { codes[g, default: []].append(UInt32(u)) }
        }
        let name = { (g: Int) in String(format: "g%05d", g) }
        var glyphs: [FontGlyph] = []
        for i in 1..<n {
            var g = CGGlyph(i), adv = CGSize.zero
            CTFontGetAdvancesForGlyphs(f, .horizontal, &g, &adv, 1)
            glyphs.append(FontGlyph(name: name(i), unicodes: codes[g] ?? [], advance: Int(adv.width.rounded()), path: CTFontCreatePathForGlyph(f, g, nil) ?? CGMutablePath()))
        }
        var spec = FontSpec(family: CTFontCopyFamilyName(f) as String, ascender: Int(CTFontGetAscent(f).rounded()), descender: -Int(CTFontGetDescent(f).rounded()),
                            lineGap: Int(CTFontGetLeading(f).rounded()), xHeight: Int(CTFontGetXHeight(f).rounded()), capHeight: Int(CTFontGetCapHeight(f).rounded()), glyphs: glyphs)
        let table = { (t: String) -> Data? in CTFontCopyTable(f, t.utf8.reduce(0) { $0 << 8 | CTFontTableTag($1) }, []) as Data? }
        if let d = table("GSUB") { spec.gsub = (try? gsub(Table(d), n, name)) ?? GSUBSpec() }
        if let d = table("kern") { spec.kern = ((try? kern(Table(d), n, name)) ?? []).map { ($0.0, $0.1, Int((Double($0.2) * 1000 / Double(CTFontGetUnitsPerEm(f))).rounded())) } }
        var letters: [(name: String, char: String)] = []
        for g in glyphs { if let u = g.unicodes.first, let s = Unicode.Scalar(u) { letters.append((g.name, String(s))) } }
        let main = Dictionary(letters.map { ($0.name, $0.char) }, uniquingKeysWith: { a, _ in a }); var seen = Set(main.keys)
        for m in spec.gsub.singles { for (a, b) in m.sorted(by: { $0.key < $1.key }) { if let c = main[a], seen.insert(b).inserted { letters.append((b, c)) } } }
        return (spec, letters)
    }

    /// Table lue avec contrôle des bornes.
    struct Table {
        let b: [UInt8]
        init(_ d: Data) { b = [UInt8](d) }
        func u16(_ o: Int) throws -> Int { guard o >= 0, o + 1 < b.count else { throw Bad.unread }; return Int(b[o]) << 8 | Int(b[o + 1]) }
        func i16(_ o: Int) throws -> Int { Int(Int16(truncatingIfNeeded: try u16(o))) }
    }

    /// Substitutions simples et contextuelles (type 1, type 6 format 3), les seules qu'écrivent les deux applis.
    private static func gsub(_ t: Table, _ n: Int, _ name: (Int) -> String) throws -> GSUBSpec {
        func cover(_ o: Int) throws -> [Int] {
            let k = try t.u16(o + 2); guard k <= n else { throw Bad.unread }
            if try t.u16(o) == 1 { return try (0..<k).map { try t.u16(o + 4 + 2 * $0) } }
            return try (0..<k).flatMap { i -> [Int] in let a = try t.u16(o + 4 + 6 * i), b = try t.u16(o + 6 + 6 * i); guard a <= b, b < n else { throw Bad.unread }; return Array(a...b) }
        }
        var out = GSUBSpec(), index: [Int: Int] = [:], chains: [[(ChainRule, Int?)]] = [], old = false
        let ll = try t.u16(8), count = try t.u16(ll); guard count <= 200 else { throw Bad.unread }
        for i in 0..<count {
            let l = try ll + t.u16(ll + 2 + 2 * i), type = try t.u16(l), subs = try t.u16(l + 4); guard subs <= 2000 else { throw Bad.unread }
            var map: [String: String] = [:], rules: [(ChainRule, Int?)] = []
            for k in 0..<subs {
                let s = try l + t.u16(l + 6 + 2 * k), fmt = try t.u16(s)
                if type == 1 {
                    for (j, g) in try cover(s + t.u16(s + 2)).enumerated() {
                        let to = try fmt == 1 ? (g + t.u16(s + 4)) & 0xFFFF : t.u16(s + 6 + 2 * j)
                        if g > 0, g < n, to > 0, to < n { map[name(g)] = name(to) }
                    }
                } else if type == 6, fmt == 3 {
                    var o = s + 2, sets: [[Set<String>]] = []
                    for _ in 0..<3 {
                        let c = try t.u16(o); guard c <= 8 else { throw Bad.unread }
                        sets.append(try (0..<c).map { Set(try cover(s + t.u16(o + 2 + 2 * $0)).map(name)) }); o += 2 + 2 * c
                    }
                    if !sets[2].isEmpty { old = true }
                    guard sets[1].count == 1 else { continue }
                    rules.append((ChainRule(backtrack: sets[0], input: sets[1][0], lookahead: sets[2], lookup: nil), try t.u16(o) > 0 ? t.u16(o + 4) : nil))
                }
            }
            if !map.isEmpty { index[i] = out.singles.count; out.singles.append(map) }
            if !rules.isEmpty { chains.append(rules) }
        }
        // Règles qui regardent la lettre d'après : anciennes liaisons de mFONTS (trois formes ajoutées en dernier), refaites ici.
        if old { chains.removeAll { $0.contains { !$0.0.lookahead.isEmpty } }; out.singles.removeLast(min(3, out.singles.count)) }
        out.chains = chains.map { $0.compactMap { r, l in
            guard let l else { return r }
            guard let k = index[l], k < out.singles.count else { return nil }
            var r = r; r.lookup = k; return r
        } }.filter { !$0.isEmpty }
        return out
    }

    private static func kern(_ t: Table, _ n: Int, _ name: (Int) -> String) throws -> [(String, String, Int)] {
        guard try t.u16(0) == 0, try t.u16(2) > 0, try t.u16(8) == 1 else { return [] }
        return try (0..<t.u16(10)).compactMap { i in
            let o = 18 + 6 * i, a = try t.u16(o), b = try t.u16(o + 2)
            return a < n && b < n ? (name(a), name(b), try t.i16(o + 4)) : nil
        }
    }
}

extension Atelier {
    /// Lie la police choisie et ajoute la nouvelle à « Mes écritures », dans le même format que l'original.
    /// `folder` : dossier d'export choisi (à défaut, le dossier de l'Atelier). Un fichier existant n'est jamais remplacé.
    func linkFont(_ url: URL, to folder: URL? = nil) async {
        let title = { (n: String) in L.t("lia.name", n) }
        let r = await Task.detached(priority: .userInitiated) { () -> Result<(String, Data, String), Error> in
            Result {
                guard let d = try? Data(contentsOf: url) else { throw LiaisonFont.Bad.unread }
                let s = try LiaisonFont.link(d, rename: title), otf = d.prefix(4) == Data("OTTO".utf8)
                return (s.family, otf ? FontWriter.otf(s) : FontWriter.ttf(s), otf ? "otf" : "ttf")
            }
        }.value
        switch r {
        case .failure(let e): message = L.t((e as? LiaisonFont.Bad ?? .unread).key)
        case .success(let (family, data, ext)):
            let dir = folder ?? Self.folder, base = Self.fileBase(family)
            var u = dir.appendingPathComponent(base + "." + ext), n = 1
            while folder != nil && FileManager.default.fileExists(atPath: u.path) { n += 1; u = dir.appendingPathComponent("\(base) \(n).\(ext)") }
            guard u.standardizedFileURL != url.standardizedFileURL, (try? data.write(to: u, options: .atomic)) != nil,
                  Catalog.shared.addFiles([u], library: LibRec(id: "ecritures", name: L.t("ate.lib"), color: "#2C9ED6")) > 0 else { message = L.t("ate.fail"); return }
            message = L.t("ate.done", family)
            if folder != nil { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }
}

/// Carte de l'Atelier : « Lier une police… ».
struct LiaisonCard: View {
    @ObservedObject var a: Atelier
    @State private var busy = false
    @State private var source: URL?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label { Text(L.t("lia.title")).font(.system(size: 14, weight: .bold)) } icon: { Image(systemName: "link").foregroundStyle(Theme.t2) }
            Text(L.t("lia.text")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(L.t("lia.open")) {
                    let p = NSOpenPanel(); p.allowedContentTypes = ["ttf", "otf"].compactMap { UTType(filenameExtension: $0) }
                    if p.runModal() == .OK { source = p.url }
                }.buttonStyle(ABtn(kind: 1)).disabled(busy)
            }
        }
        .sheet(isPresented: Binding(get: { source != nil }, set: { if !$0 { source = nil } })) {
            if let u = source {
                LiaisonSaveSheet(source: u, cancel: { source = nil }) { folder in
                    source = nil; busy = true
                    Task { await a.linkFont(u, to: folder); busy = false }
                }.presentationBackground(Theme.bg)
            }
        }
    }
}

/// Où exporter la police liée.
struct LiaisonSaveSheet: View {
    let source: URL
    let cancel: () -> Void
    let save: (URL) -> Void
    @State private var folder: URL = LiaisonSaveSheet.last
    static var last: URL {
        get {
            var dir: ObjCBool = false
            if let p = UserDefaults.standard.string(forKey: "liaisonFolder"), FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue { return URL(fileURLWithPath: p, isDirectory: true) }
            return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        }
        set { UserDefaults.standard.set(newValue.path, forKey: "liaisonFolder") }
    }
    private var places: [URL] {
        [FileManager.SearchPathDirectory.desktopDirectory, .documentDirectory, .downloadsDirectory].compactMap { FileManager.default.urls(for: $0, in: .userDomainMask).first }
    }
    private func name(_ u: URL) -> String { FileManager.default.displayName(atPath: u.path) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.t("lia.save.title")).font(.system(size: 15, weight: .bold))
            Text(source.lastPathComponent).foregroundStyle(Theme.t2).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 12) {
                Text(L.t("ate.pdf.where")).foregroundStyle(Theme.t2)
                Menu {
                    ForEach(places, id: \.self) { u in Button(name(u)) { folder = u } }
                    Button(L.t("lia.save.origin")) { folder = source.deletingLastPathComponent() }
                    Divider()
                    Button(L.t("ate.pdf.other")) { other() }
                } label: {
                    Label(name(folder), systemImage: "folder")
                }.menuStyle(.borderlessButton).fixedSize()
                .padding(.horizontal, 10).frame(height: 26).background(Theme.ctl, in: RoundedRectangle(cornerRadius: Theme.r))
                .help(folder.path)
            }
            HStack(spacing: 8) {
                Spacer()
                Button(L.t("btn.cancel"), action: cancel).buttonStyle(ABtn()).keyboardShortcut(.cancelAction)
                Button(L.t("lia.save.go")) { Self.last = folder; save(folder) }.buttonStyle(ABtn(kind: 1)).keyboardShortcut(.defaultAction)
            }
        }
        .font(.system(size: 13)).padding(20).frame(width: 440).background(Theme.bg)
    }

    private func other() {
        let p = NSOpenPanel(); p.canChooseFiles = false; p.canChooseDirectories = true; p.canCreateDirectories = true
        p.directoryURL = folder; p.prompt = L.t("ate.pdf.choose")
        if p.runModal() == .OK, let u = p.url { folder = u }
    }
}
