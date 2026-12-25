// mFONTS — écrire sa typo à l'écran, au stylet (tablette graphique, iPad en Sidecar) ou à défaut au trackpad.
// Produit le même fichier .mplume que l'appli Android mPLUME : la suite (import, vérification, génération) est commune.
import SwiftUI
import AppKit

typealias InkStroke = [[Double]]                 // points [x, y, t, pression, inclinaison], en mm, y = 0 sur la ligne de base

/// Ce qui a été écrit, gardé d'une fois sur l'autre.
struct InkDraft: Codable {
    var glyphs: [String: [[InkStroke]]] = [:]    // caractère → 3 tracés
    var text: [[InkStroke]] = [[], [], []]       // une ligne par phrase
}

/// Pression et inclinaison en direct : à part, pour que chaque point du stylet ne redessine pas toute la feuille.
@MainActor final class InkMeter: ObservableObject {
    static let shared = InkMeter()
    @Published var pressure = 0.0
    @Published var tilt = 0.0
}

private struct InkMeterView: View {
    @ObservedObject var m = InkMeter.shared
    var body: some View {
        HStack(spacing: 20) {
            Text(L.t("ink.pressure", Int(m.pressure * 100))).monospacedDigit()
            Text(L.t("ink.tilt", Int(m.tilt))).monospacedDigit()
        }
    }
}

@MainActor final class InkStore: ObservableObject {
    static let shared = InkStore()
    @Published var draft = InkDraft()
    @Published var stylus = false

    private var saveTask: Task<Void, Never>?
    static var folder: URL { Catalog.dataDir.appendingPathComponent("Écriture écran", isDirectory: true) }
    var draftURL: URL { Self.folder.appendingPathComponent("brouillon.json") }

    private init() {
        if let d = try? Data(contentsOf: draftURL), d.count < 30_000_000, let v = try? JSONDecoder().decode(InkDraft.self, from: d) { draft = v }
        while draft.text.count < 3 { draft.text.append([]) }
    }

    func traces(_ c: String) -> [[InkStroke]] { draft.glyphs[c] ?? [[], [], []] }
    func written(_ c: String) -> Bool { traces(c).contains { !$0.isEmpty } }

    func set(_ c: String, slot: Int, _ s: [InkStroke]) {
        var t = traces(c); while t.count < 3 { t.append([]) }
        t[slot] = s; draft.glyphs[c] = t; save()
    }
    func setLine(_ i: Int, _ s: [InkStroke]) { draft.text[i] = s; save() }

    private func save() {
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(nanoseconds: 700_000_000); if !Task.isCancelled { flush() } }
    }
    func flush() {
        try? FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(draft) { try? d.write(to: draftURL, options: .atomic) }
    }

    /// Le fichier que l'import de l'Atelier sait lire (format .mplume).
    func export(chars: [String], phrases: [String?], lang: String, name: String) throws -> URL {
        flush()
        let glyphs: [[String: Any]] = chars.compactMap { c in
            let t = traces(c).filter { !$0.isEmpty }
            return t.isEmpty ? nil : ["char": c, "traces": t.map { ["strokes": $0] }]
        }
        let text: [[String: Any]] = draft.text.enumerated().compactMap { i, s in
            s.isEmpty ? nil : ["model": phrases.indices.contains(i) ? (phrases[i] as Any? ?? NSNull()) : NSNull(), "strokes": s]
        }
        let all = draft.glyphs.values.flatMap { $0 }.flatMap { $0 }.flatMap { $0 }
        let p = all.isEmpty ? 0.5 : all.reduce(0) { $0 + $1[3] } / Double(all.count)
        let obj: [String: Any] = ["format": "mplume", "version": 1, "template": TypoTemplate.version, "lang": lang, "name": name,
                                  "device": ["model": "Mac"], "pen": ["widthMM": 0.9, "pressureMean": p, "xHeightMM": 6],
                                  "glyphs": glyphs, "text": text, "metrics": ["baselineMM": 0, "xHeightMM": 6, "capHeightMM": 9, "descenderMM": 4]]
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let url = Self.folder.appendingPathComponent("Écriture à l'écran.mplume")
        try JSONSerialization.data(withJSONObject: obj).write(to: url, options: .atomic)
        return url
    }
}

/// Surface d'écriture. `capMM` : hauteur d'x des guides ; la hauteur de la vue donne l'échelle mm → points.
final class InkPadView: NSView {
    var strokes: [InkStroke] = [] { didSet { needsDisplay = true } }
    var xHeightMM = 6.0 { didSet { needsDisplay = true } }
    var onChange: ([InkStroke]) -> Void = { _ in }
    /// Mode « signature » : papier clair, encre et épaisseur choisies, échelle fixe d'environ 110 mm de large.
    struct SignStyle { var weight: Int; var color: Int; var underlay: CGPath? }
    var sign: SignStyle? { didSet { needsDisplay = true } }
    private var originX: Double { sign == nil ? 12 : bounds.width * 0.09 }
    private var current: InkStroke = []
    private var start = Date()
    private var last: (CGPoint, Date)?
    private var erasing = false, erased = false

    /// Le stylet retourné s'annonce en approchant de la tablette, pas dans les évènements de tracé : on le retient.
    private static var eraserNear = false
    private static var monitor: Any?
    static func proximity(_ e: NSEvent) { eraserNear = e.isEnteringProximity && e.pointingDeviceType == .eraser }
    override func viewDidMoveToWindow() {
        guard Self.monitor == nil else { return }
        Self.monitor = NSEvent.addLocalMonitorForEvents(matching: .tabletProximity) { InkPadView.proximity($0); return $0 }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var baseY: Double { bounds.height * (sign == nil ? 0.70 : 0.64) }
    /// Points par millimètre : la hauteur d'x occupe 27 % de la zone.
    private var k: Double { sign == nil ? max(0.1, bounds.height * 0.27 / xHeightMM) : max(0.1, bounds.width / 110) }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        NSEvent.isMouseCoalescingEnabled = false
        start = Date(); last = nil; current = []
        erasing = Self.eraserNear && e.subtype == .tabletPoint; erased = false
        if erasing { erase(e) } else { add(e) }
    }
    override func mouseDragged(with e: NSEvent) { if erasing { erase(e) } else { add(e) } }
    override func mouseUp(with e: NSEvent) {
        NSEvent.isMouseCoalescingEnabled = true
        if erasing { erasing = false; if erased { onChange(strokes) }; return }
        guard !current.isEmpty else { return }
        strokes.append(current); current = []; onChange(strokes)
        InkMeter.shared.pressure = 0
    }

    private func add(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let pen = e.subtype == .tabletPoint
        var pr = Double(e.pressure), tilt = 0.0
        if pen {
            tilt = hypot(e.tilt.x, e.tilt.y) * 60
            if !InkStore.shared.stylus { InkStore.shared.stylus = true }
        } else {
            // Trackpad ou souris : pression simulée par la vitesse (lent = appuyé).
            let now = Date()
            if let (q, t) = last { pr = max(0.25, min(0.85, 0.85 - hypot(p.x - q.x, p.y - q.y) / max(0.001, now.timeIntervalSince(t)) / 2500)) } else { pr = 0.55 }
            last = (p, now)
        }
        let mm = [Double((p.x - originX) / k), Double((p.y - baseY) / k)]
        current.append([(mm[0] * 1000).rounded() / 1000, (mm[1] * 1000).rounded() / 1000, (Date().timeIntervalSince(start) * 1000).rounded(), (pr * 1000).rounded() / 1000, (tilt * 10).rounded() / 10])
        if current.count > 4000 { current.removeLast() }
        InkMeter.shared.pressure = pr; InkMeter.shared.tilt = tilt
        needsDisplay = true
    }

    /// Retire les traits touchés par la gomme (à moins de 1,2 mm).
    private func erase(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let x = Double((p.x - originX) / k), y = Double((p.y - baseY) / k), r = 1.2
        func near(_ a: [Double], _ b: [Double]) -> Bool {      // distance du point au segment
            let dx = b[0] - a[0], dy = b[1] - a[1], l = dx * dx + dy * dy
            let t = l > 0 ? max(0, min(1, ((x - a[0]) * dx + (y - a[1]) * dy) / l)) : 0
            return hypot(x - a[0] - t * dx, y - a[1] - t * dy) <= r
        }
        let kept = strokes.filter { s in !s.indices.contains { near(s[max(0, $0 - 1)], s[$0]) } }
        if kept.count != strokes.count { strokes = kept; erased = true }
    }

    func undo() { guard !strokes.isEmpty else { return }; strokes.removeLast(); onChange(strokes) }

    private func drawSign(_ st: SignStyle) {
        NSColor(srgbRed: 0.984, green: 0.969, blue: 0.933, alpha: 1).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let guide = NSBezierPath(); guide.move(to: NSPoint(x: 16, y: baseY)); guide.line(to: NSPoint(x: bounds.width - 16, y: baseY))
        guide.setLineDash([2, 4], count: 2, phase: 0)
        NSColor(srgbRed: 0.56, green: 0.72, blue: 0.82, alpha: 1).setStroke(); guide.stroke()
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        let ink = SignArt.color(st.color)
        if let p = st.underlay {                       // lue sur papier : en mm, y vers le haut
            var t = CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: originX, ty: baseY)
            if let q = p.copy(using: &t) { g.addPath(q); g.setFillColor(ink.cgColor); g.fillPath(using: .winding) }
        }
        ink.setStroke(); ink.setFill()
        for s in strokes + (current.isEmpty ? [] : [current]) {
            func pt(_ a: [Double]) -> NSPoint { NSPoint(x: originX + a[0] * k, y: baseY + a[1] * k) }
            func w(_ p: Double) -> CGFloat { CGFloat(SignArt.width(p, st.weight) * k) }
            if s.count == 1 { let r = w(s[0][3]) / 2; NSBezierPath(ovalIn: NSRect(x: pt(s[0]).x - r, y: pt(s[0]).y - r, width: 2 * r, height: 2 * r)).fill(); continue }
            for i in 1..<max(1, s.count) {
                let b = NSBezierPath(); b.lineCapStyle = .round; b.lineWidth = w((s[i - 1][3] + s[i][3]) / 2)
                b.move(to: pt(s[i - 1])); b.line(to: pt(s[i])); b.stroke()
            }
        }
    }

    override func draw(_ dirty: NSRect) {
        if let sign { drawSign(sign); return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        (dark ? NSColor(white: 0.11, alpha: 1) : NSColor(srgbRed: 0.97, green: 0.945, blue: 0.89, alpha: 1)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
        let line = dark ? NSColor(white: 0.28, alpha: 1) : NSColor(srgbRed: 0.79, green: 0.74, blue: 0.61, alpha: 1)
        for (mm, dash) in [(-9.0, [2.0, 4.0]), (-xHeightMM, [6.0, 6.0]), (0.0, []), (4.0, [2.0, 4.0])] {
            let y = baseY + (mm == -9.0 ? -xHeightMM * 1.5 : mm) * k
            guard y > 0, y < bounds.height else { continue }
            let b = NSBezierPath(); b.move(to: NSPoint(x: 8, y: y)); b.line(to: NSPoint(x: bounds.width - 8, y: y))
            if !dash.isEmpty { b.setLineDash(dash.map { CGFloat($0) }, count: dash.count, phase: 0) }
            line.setStroke(); b.stroke()
        }
        let ink = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(srgbRed: 0.17, green: 0.15, blue: 0.10, alpha: 1)
        ink.setStroke(); ink.setFill()
        for s in strokes + (current.isEmpty ? [] : [current]) {
            func pt(_ a: [Double]) -> NSPoint { NSPoint(x: 12 + a[0] * k, y: baseY + a[1] * k) }
            func w(_ p: Double) -> CGFloat { CGFloat(0.66 * (0.4 + 1.1 * p) * k) }      // même loi d'épaisseur que mPLUME
            if s.count == 1 { let r = w(s[0][3]) / 2; NSBezierPath(ovalIn: NSRect(x: pt(s[0]).x - r, y: pt(s[0]).y - r, width: 2 * r, height: 2 * r)).fill(); continue }
            for i in 1..<max(1, s.count) {
                let b = NSBezierPath(); b.lineCapStyle = .round; b.lineWidth = w((s[i - 1][3] + s[i][3]) / 2)
                b.move(to: pt(s[i - 1])); b.line(to: pt(s[i])); b.stroke()
            }
        }
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
}

struct InkPad: NSViewRepresentable {
    let strokes: [InkStroke]
    var xHeightMM = 6.0
    let onChange: ([InkStroke]) -> Void
    func makeNSView(context: Context) -> InkPadView { let v = InkPadView(); update(v); return v }
    func updateNSView(_ v: InkPadView, context: Context) { update(v) }
    private func update(_ v: InkPadView) { v.xHeightMM = xHeightMM; v.strokes = strokes; v.onChange = onChange }
}

/// Une phrase écrite avec les premiers tracés de l'utilisateur.
struct InkWitness: View {
    let text: String
    @ObservedObject var store = InkStore.shared
    var body: some View {
        Canvas { ctx, size in
            let k = size.height / 19.0
            var x = 6.0
            for ch in text {
                if ch == " " { x += 4 * k; continue }
                guard let s = store.traces(String(ch)).first(where: { !$0.isEmpty }) else { x += 3 * k; continue }
                let pts = s.flatMap { $0 }
                let minX = pts.map { $0[0] }.min() ?? 0, maxX = pts.map { $0[0] }.max() ?? 0
                if x + (maxX - minX) * k > size.width - 6 { break }
                for st in s {
                    var p = Path()
                    for (i, a) in st.enumerated() {
                        let q = CGPoint(x: x + (a[0] - minX) * k, y: size.height * 0.70 + a[1] * k)
                        if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                    }
                    ctx.stroke(p, with: .color(Theme.text), style: StrokeStyle(lineWidth: 0.9 * k, lineCap: .round, lineJoin: .round))
                }
                x += (maxX - minX + 1) * k
            }
        }
    }
}

/// Une feuille ouverte bloque « Quitter » par défaut : celle-ci est enregistrée au fur et à mesure, elle peut se fermer avec l'appli.
private struct QuitAllowed: NSViewRepresentable {
    final class V: NSView { override func viewDidMoveToWindow() { window?.preventsApplicationTerminationWhenModal = false } }
    func makeNSView(context: Context) -> V { V() }
    func updateNSView(_ v: V, context: Context) {}
}

struct InkCaptureView: View {
    @Binding var shown: Bool
    @ObservedObject var store = InkStore.shared
    @ObservedObject var a = Atelier.shared
    @AppStorage("inkLayout") private var layout = 0        // 0 cahier, 1 planche, 2 liaisons, 3 essai
    @State private var chapter = 0
    @State private var index = 0
    @State private var slot = 0
    @State private var error: String?
    @State private var trial: [InkStroke] = []

    private struct Chapter { let title: String; let chars: [String] }
    private var faces: [TypoFace] { TypoTemplate.faces(lang: a.lang) }
    private var chapters: [Chapter] {
        var seen = Set<String>()
        return faces.flatMap(\.sections).map { s in Chapter(title: s.title, chars: s.cells.map(\.char).filter { seen.insert($0).inserted }) }.filter { !$0.chars.isEmpty }
    }
    private var phrases: [String?] { faces.flatMap(\.lines).prefix(3).map(\.model) }
    private var chars: [String] { chapters.indices.contains(chapter) ? chapters[chapter].chars : [] }
    private var char: String { chars.indices.contains(index) ? chars[index] : "a" }
    private var total: Int { chapters.reduce(0) { $0 + $1.chars.count } }
    private var done: Int { chapters.reduce(0) { $0 + $1.chars.filter(store.written).count } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L.t("ink.title")).font(.system(size: 17, weight: .bold)).lineLimit(1)
                Spacer(minLength: 8)
                Text(store.stylus ? L.t("ink.stylus") : L.t("ink.nostylus")).font(.system(size: 13)).foregroundStyle(Theme.t2).lineLimit(1)
                Picker("", selection: $layout) {
                    Text(L.t("ink.cahier")).tag(0); Text(L.t("ink.planche")).tag(1); Text(L.t("ink.liaisons")).tag(2); Text(L.t("ink.essai")).tag(3)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Button(L.t("ink.later")) { store.flush(); shown = false }.buttonStyle(ABtn())
                Button(L.t("ink.check")) { finish() }.buttonStyle(ABtn(kind: 1)).disabled(done == 0 || a.busy)
            }.padding(14)
            Divider()
            Group {
                switch layout {
                case 1: planche
                case 2: liaisons
                case 3: essai
                default: cahier
                }
            }.padding(14).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if let error { Text(error).foregroundStyle(Theme.warn).font(.system(size: 13)).padding(10) }
        }
        .frame(width: 1120, height: 700)
        .background(Theme.bg)
        .background(QuitAllowed())
        .onDisappear { store.flush() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.flush() }
    }

    private func grid(_ cols: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 6) {
                ForEach(Array(chapters.enumerated()), id: \.offset) { i, c in
                    Button(c.title) { chapter = i; index = 0; slot = 0 }.buttonStyle(ABtn(kind: chapter == i ? 1 : 0)).fixedSize()
                }
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: cols), spacing: 6) {
                    ForEach(Array(chars.enumerated()), id: \.element) { i, c in
                        Button { index = i; slot = 0 } label: {
                            Text(c).font(.system(size: 19)).frame(maxWidth: .infinity).frame(height: 36)
                                .foregroundStyle(i == index ? Theme.selText : store.written(c) ? Theme.text : Theme.t2)
                                .background(i == index ? Theme.selFill : store.written(c) ? Theme.ctl : Theme.card, in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }
            ProgressView(value: Double(done), total: Double(max(1, total))).tint(Theme.acc)
            Text(L.t("ink.progress", done, total)).font(.system(size: 13)).foregroundStyle(Theme.t2)
        }.padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
    }

    private func pad(_ s: Int) -> some View {
        InkPad(strokes: store.traces(char)[s]) { store.set(char, slot: s, $0) }.id("\(char)-\(s)")
    }

    private func actions(_ slots: [Int]) -> some View {
        HStack(spacing: 8) {
            Spacer()
            Button(L.t("ink.clear")) { for s in slots { store.set(char, slot: s, []) } }.buttonStyle(ABtn())
            Button(L.t("ink.undo")) {
                if let s = slots.reversed().first(where: { !store.traces(char)[$0].isEmpty }) { store.set(char, slot: s, Array(store.traces(char)[s].dropLast())) }
            }.buttonStyle(ABtn()).keyboardShortcut("z", modifiers: .command)
            Button(L.t("ink.next")) { next() }.buttonStyle(ABtn(kind: 1)).keyboardShortcut(.return, modifiers: [])
        }
    }

    private var cahier: some View {
        HStack(alignment: .top, spacing: 14) {
            grid(6).frame(width: 300)
            VStack(spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(char).font(.system(size: 44, weight: .bold))
                    Text(L.t("ink.hint")).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                HStack(spacing: 10) { ForEach(0..<3, id: \.self) { s in pad(s).frame(height: 300) } }
                actions([0, 1, 2])
                VStack(alignment: .leading, spacing: 4) {
                    Text(L.t("ink.witness")).font(.system(size: 13)).foregroundStyle(Theme.t2)
                    InkWitness(text: phrases.compactMap { $0 }.first ?? "abcdefgh").frame(height: 60)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private var planche: some View {
        HStack(alignment: .top, spacing: 14) {
            grid(8).frame(width: 500)
            VStack(spacing: 10) {
                HStack {
                    Text(char).font(.system(size: 38, weight: .bold)); Spacer()
                    Picker("", selection: $slot) { Text("1").tag(0); Text("2").tag(1); Text("3").tag(2) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                }
                pad(slot).frame(height: 470)
                actions([slot])
            }.padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var liaisons: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L.t("ink.text.hint")).foregroundStyle(Theme.t2)
            ForEach(0..<3, id: \.self) { i in
                let model = phrases.indices.contains(i) ? phrases[i] : nil
                HStack {
                    Text(model ?? L.t("ink.text.free")).font(.system(size: 18)).lineLimit(1)
                    Spacer()
                    Button(L.t("ink.clear")) { store.setLine(i, []) }.buttonStyle(ABtn())
                }
                InkPad(strokes: store.draft.text[i], xHeightMM: 4) { store.setLine(i, $0) }.frame(height: 135)
            }
        }
    }

    private var essai: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L.t("ink.try.hint")).foregroundStyle(Theme.t2)
            InkPad(strokes: trial) { trial = $0 }.frame(height: 440)
            HStack(spacing: 20) {
                InkMeterView()
                Spacer()
                Button(L.t("ink.clear")) { trial = [] }.buttonStyle(ABtn())
                Button(L.t("ink.start")) { layout = 0 }.buttonStyle(ABtn(kind: 1))
            }
        }
    }

    private func next() {
        slot = 0
        if index + 1 < chars.count { index += 1 } else if chapter + 1 < chapters.count { chapter += 1; index = 0 }
    }

    private func finish() {
        do {
            let url = try store.export(chars: chapters.flatMap(\.chars), phrases: phrases, lang: a.lang, name: a.name)
            a.importFiles([url]); shown = false
        } catch { self.error = error.localizedDescription }
    }
}

/// Essai de bout en bout (`--selftest-ink <dossier>`, avec MFONTS_DATA_DIR) : des lettres tracées par le code, exportées puis relues
/// par l'import de l'Atelier, et une capture de chaque disposition.
enum InkSelfTest {
    @MainActor static func run(_ dir: URL) {
        guard ProcessInfo.processInfo.environment["MFONTS_DATA_DIR"] != nil else { print("ÉCHEC MFONTS_DATA_DIR manquant"); return }
        var ok = true
        func check(_ n: String, _ c: Bool) { print((c ? "OK   " : "ÉCHEC ") + n); if !c { ok = false } }
        let st = InkStore.shared
        func ring(_ cx: Double, _ cy: Double, _ r: Double) -> InkStroke { (0...40).map { i in let t = Double(i) / 40 * 2 * .pi; return [cx + r * cos(t), cy + r * sin(t), Double(i * 8), 0.6, 0] } }
        func bar(_ x: Double, _ y0: Double, _ y1: Double) -> InkStroke { (0...30).map { i in [x, y0 + (y1 - y0) * Double(i) / 30, Double(i * 8), 0.6, 0] } }
        for s in 0..<3 {
            st.set("o", slot: s, [ring(3.0 + Double(s) * 0.1, -3, 3)])
            st.set("a", slot: s, [ring(3, -3, 3), bar(6, -6, 0)])
            st.set("b", slot: s, [bar(0.5, -9, 0), ring(3.5, -3, 3)])
        }
        st.setLine(0, [ring(3, -2, 2), ring(8, -2, 2)])
        do {
            let url = try st.export(chars: ["a", "b", "o", "z"], phrases: ["ba", nil, nil], lang: "fr", name: "Essai")
            let r = try PlumeImport.read(url)
            check("import .mplume : \(r.read) caractères lus sur \(r.total)", r.read == 3 && r.glyphs.count == 3)
            check("tracés alternés gardés (\(r.alts.count))", r.alts.count == 3)
        } catch { check("export et import : \(error)", false) }
        // Surface d'écriture : de vrais évènements souris envoyés à la vue, comme au trackpad.
        let pad = InkPadView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let win = NSWindow(contentRect: pad.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = pad
        var got: [InkStroke] = []
        pad.onChange = { got = $0 }
        func ev(_ t: NSEvent.EventType, _ x: Double, _ y: Double) -> NSEvent {
            NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: win.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
        }
        func stroke(_ x: Double) { pad.mouseDown(with: ev(.leftMouseDown, x, 90)); for i in 1...10 { pad.mouseDragged(with: ev(.leftMouseDragged, x + Double(i) * 5, 90 + Double(i) * 8)) }; pad.mouseUp(with: ev(.leftMouseUp, x + 50, 170)) }
        stroke(40); stroke(120)
        check("zone d'écriture : 2 traits tracés (\(got.count))", got.count == 2 && (got.first?.count ?? 0) == 11)
        check("points en mm sous la ligne de base au départ, au-dessus à l'arrivée", (got.first?.first?[1] ?? -99) > (got.first?.last?[1] ?? 99))
        check("pression simulée entre 0 et 1", got.flatMap { $0 }.allSatisfy { $0[3] > 0 && $0[3] <= 1 })
        pad.undo()
        check("annuler retire le dernier trait", got.count == 1)
        // Brouillon relu à l'identique.
        st.flush()
        let back = (try? Data(contentsOf: st.draftURL)).flatMap { try? JSONDecoder().decode(InkDraft.self, from: $0) }
        check("brouillon enregistré et relu", back?.glyphs.count == st.draft.glyphs.count && back?.text.first?.count == 2)
        // Réponses de la recherche web : adresses et valeurs filtrées.
        check("adresse https acceptée", FMWeb.safeURL("https://fonts.google.com/specimen/Allison") != nil)
        check("adresses refusées (http, file, app, identifiants)", ["http://a.com", "file:///etc/passwd", "x-apple://a.b", "https://u@evil.com", "https://localhost/x", "", nil].allSatisfy { FMWeb.safeURL($0) == nil })
        let parsed = FMWeb.parse(["fonts": [["name": "Allison", "url": "https://a.com", "similarity": 500, "free": true], ["name": "allison"], ["name": ""], ["url": "https://b.com"]]
                                  + (0..<9).map { ["name": "F\($0)"] }])
        check("résultats web : doublons et vides écartés, 5 au plus, note bornée", parsed.count == 5 && parsed[0].similarity == 100)
        // Dans la feuille complète : un clic envoyé à la fenêtre doit atteindre la surface d'écriture (et pas une vue SwiftUI par-dessus).
        UserDefaults.standard.set(0, forKey: "inkLayout")
        for c in ["a"] { for n in 0..<3 { st.set(c, slot: n, []) } }
        let host = NSHostingView(rootView: InkCaptureView(shown: .constant(true)))
        host.frame = NSRect(x: 0, y: 0, width: 1120, height: 700)
        let w2 = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w2.contentView = host; w2.setFrameOrigin(NSPoint(x: -3000, y: -3000)); w2.orderBack(nil); w2.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(1))
        func pads(_ v: NSView) -> [InkPadView] { (v as? InkPadView).map { [$0] } ?? v.subviews.flatMap(pads) }
        let found = pads(host)
        check("trois zones d'écriture dans la feuille (\(found.count))", found.count == 3)
        if let pv = found.first {
            let c = pv.convert(NSPoint(x: pv.bounds.midX, y: pv.bounds.midY), to: nil)
            let hit = host.hitTest(host.superview?.convert(c, from: nil) ?? c)
            check("le clic touche la zone d'écriture (\(hit.map { String(describing: type(of: $0)) } ?? "rien"))", hit === pv)
            func e2(_ t: NSEvent.EventType, _ dx: Double) -> NSEvent {
                NSEvent.mouseEvent(with: t, location: NSPoint(x: c.x + dx, y: c.y + dx / 2), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: w2.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
            }
            w2.sendEvent(e2(.leftMouseDown, 0)); for i in 1...8 { w2.sendEvent(e2(.leftMouseDragged, Double(i) * 5)) }; w2.sendEvent(e2(.leftMouseUp, 40))
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            check("un trait tracé par la fenêtre arrive dans le brouillon (\(st.traces("a")[0].count))", st.traces("a")[0].count == 1 && pv.strokes.count == 1)
        }
        InkStylusSim.run(check)
        let trials: [(String, Int)] = [("cahier", 0), ("planche", 1), ("liaisons", 2), ("essai", 3)]
        for (name, layout) in trials {
            UserDefaults.standard.set(layout, forKey: "inkLayout")
            NSApp.appearance = NSAppearance(named: .darkAqua)
            IdentifySelfTest.shotView(AnyView(InkCaptureView(shown: .constant(true))), 1120, 700, dir.appendingPathComponent("ink_\(name).png"), .dark)
        }
        UserDefaults.standard.set(0, forKey: "inkLayout")
        print(ok ? "TOUT OK" : "DES ÉCHECS")
    }
}
