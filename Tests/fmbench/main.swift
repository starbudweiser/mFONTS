// Banc d'essai du moteur d'identification (hors appli).
import Foundation
import CoreText
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreImage

struct Face { let ps: String; let fam: String; let path: String; var sig: FMFaceSig? = nil }

func loadFaces() -> [Face] {
    let db = try! DB(path: NSHomeDirectory() + "/Library/Application Support/mFONTS/mfonts.db", readOnly: true)
    var out: [Face] = [], seen = Set<String>()
    try! db.query("SELECT ps, family, path FROM font WHERE missing=0") { r in
        let ps = r.text(0); if seen.insert(ps).inserted { out.append(Face(ps: ps, fam: r.text(1), path: r.text(2))) }
    }
    return out
}

func ctFont(_ f: Face, size: CGFloat) -> CTFont? {
    guard let ds = CTFontManagerCreateFontDescriptorsFromURL(URL(fileURLWithPath: f.path) as CFURL) as? [CTFontDescriptor], !ds.isEmpty else { return nil }
    let d = ds.first { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == f.ps } ?? ds[0]
    return CTFontCreateWithFontDescriptor(d, size, nil)
}

let args = CommandLine.arguments
if let v = ProcessInfo.processInfo.environment["FM_LAMBDA"], let f = Float(v) { FMMatch.lambda = f }
if let v = ProcessInfo.processInfo.environment["FM_TRIM"], let f = Float(v) { FMMatch.trim = f }
if let v = ProcessInfo.processInfo.environment["FM_WDC"], let f = Float(v) { FMMatch.wDC = f }
if ProcessInfo.processInfo.environment["FM_NOMULTI"] != nil { FMReader.multiThreshold = false }
if let v = ProcessInfo.processInfo.environment["FM_BINS"], let k = Int(v) { FMWord.bins = k }
if ProcessInfo.processInfo.environment["FM_NORETRY"] != nil { FMReader.contrastRetry = false }
if let v = ProcessInfo.processInfo.environment["FM_STEP"], let f = Float(v) { FMWord.stepPenalty = f }
if let v = ProcessInfo.processInfo.environment["FM_INKPCT"], let f = Double(v) { FMReader.inkPct = f }
if let v = ProcessInfo.processInfo.environment["FM_BAND"], let f = Float(v) { FMWord.bandFrac = f }
if let v = ProcessInfo.processInfo.environment["FM_WPEN"], let f = Float(v) { FMWord.widthPenalty = f }
if let v = ProcessInfo.processInfo.environment["FM_THR"] { FMReader.thresholds = v.split(separator: ",").compactMap { Float($0) } }
if let v = ProcessInfo.processInfo.environment["FM_DENOISE"], let f = Double(v) { FMReader.denoise = CGFloat(f) }
let N = Int(args.dropFirst().first { Int($0) != nil } ?? "100")!
let photo = args.contains("--photo")
let degrade = args.contains("--degrade") || photo
var faces = loadFaces()
if let lim = args.firstIndex(of: "--limit").map({ Int(args[$0 + 1])! }) { faces = Array(faces.prefix(lim)) }
print("polices :", faces.count)
var t0 = Date()
let lock = NSLock()
DispatchQueue.concurrentPerform(iterations: faces.count) { i in
    guard let f = ctFont(faces[i], size: 100), let s = FMFaceSig.make(f) else { return }
    lock.lock(); faces[i].sig = s; lock.unlock()
}
faces = faces.filter { $0.sig != nil }
print(String(format: "index : %d signatures en %.1f s", faces.count, Date().timeIntervalSince(t0)))

if ProcessInfo.processInfo.environment["FM_PRIORS"] != nil {
    var out: [String] = []
    for sl in 0..<FM.nSlots {
        var v: [Float] = []
        for f in faces where f.sig!.has(sl) { v.append(Float(f.sig!.data[sl * FM.glyphBytes + 64]) / FM.metScale) }
        v.sort(); out.append(String(format: "%.2f", v.isEmpty ? 0.6 : v[v.count / 2]))
    }
    print(out.joined(separator: ", ")); exit(0)
}
let words = ["Boulangerie", "Typographie", "garden", "Morning", "WEEKEND", "Quartz", "jazz festival", "Hamburgefonstiv", "Le Monde", "voyage",
             "CAFÉ", "Brasserie", "maison", "PARIS", "Studio", "kingdom", "pixel", "Opéra", "Summer Sale", "photographie", "Bienvenue",
             "Coffee", "MARKET", "wonderful", "Zebra", "Galerie", "Quick brown fox", "Bakery 1921", "Hotel", "lumière", "Restaurant", "JOURNAL",
             "Vintage", "Design", "harmony", "Fabrique", "Mozart", "Bodega", "cinema", "Wolf"]

var rng = SystemRandomNumberGenerator()
struct LCG: RandomNumberGenerator { var s: UInt64; mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s } }
var g = LCG(s: UInt64(ProcessInfo.processInfo.environment["FM_SEED"] ?? "42")!)

func render(_ f: CTFont, _ text: String, dark: Bool, angle: CGFloat) -> CGImage? {
    let attr = NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f,
                                                             kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(gray: dark ? 0.08 : 0.95, alpha: 1)])
    let line = CTLineCreateWithAttributedString(attr)
    var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
    let tw = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, &lead))
    guard tw > 2 else { return nil }
    let b = CGRect(x: 0, y: -desc, width: tw, height: asc + desc)
    let pad = CTFontGetSize(f) * 0.8
    let W = Int(b.width + 2 * pad), H = Int(b.height + 2 * pad)
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(dark ? CGColor(red: 0.93, green: 0.9, blue: 0.84, alpha: 1) : CGColor(red: 0.12, green: 0.23, blue: 0.18, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2); ctx.rotate(by: angle); ctx.translateBy(x: -b.midX, y: -b.midY)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    return ctx.makeImage()
}

func degradeImg(_ img: CGImage, _ g: inout LCG) -> CGImage {
    // Réduction (flou) puis bruit puis JPEG fort.
    let f = CGFloat.random(in: 0.45...0.8, using: &g)
    let w = max(8, Int(CGFloat(img.width) * f)), h = max(8, Int(CGFloat(img.height) * f))
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.interpolationQuality = .low
    c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    let p = c.data!.assumingMemoryBound(to: UInt8.self)
    for i in 0..<(c.bytesPerRow * h) where i % 4 != 3 { p[i] = UInt8(max(0, min(255, Int(p[i]) + Int.random(in: -22...22, using: &g)))) }
    let small = c.makeImage()!
    let d = NSMutableData()
    let dst = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, small, [kCGImageDestinationLossyCompressionQuality: 0.35] as CFDictionary)
    CGImageDestinationFinalize(dst)
    let src = CGImageSourceCreateWithData(d, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)!
}

var segGood = 0, segBad = 0, wordLines = 0
var truth1: [Float] = [], truthW: [Float] = []
var biasRatios: [Float] = []
var wordRatios: [Float] = []

/// Photo réaliste : couleurs d'encre et de papier variées, perspective légère, éclairage inégal, flou d'objectif,
/// réduction avec lissage (comme un capteur), bruit, JPEG courant. Hauteur de x finale entre 8 et 26 pixels.
let ciCtx = CIContext(options: [.useSoftwareRenderer: false])
func photoShot(_ face: Face, _ text: String, _ g: inout LCG) -> CGImage? {
    guard let f100 = ctFont(face, size: 100) else { return nil }
    let xr = max(0.3, min(0.8, CTFontGetXHeight(f100) / 100))
    let xhF = CGFloat.random(in: 8...26, using: &g), k = CGFloat.random(in: 0.3...0.7, using: &g)
    let size = max(16, min(300, xhF / k / xr))
    guard let f = ctFont(face, size: size) else { return nil }
    // Couleurs : encre sombre sur papier clair, claire sur fond sombre, ou deux couleurs contrastées.
    let mode = Int.random(in: 0..<3, using: &g)
    func rnd(_ r: ClosedRange<CGFloat>) -> CGFloat { CGFloat.random(in: r, using: &g) }
    var ink: [CGFloat], paper: [CGFloat]
    switch mode {
    case 0: let p = rnd(0.82...0.97); paper = [p, p * rnd(0.94...1), p * rnd(0.85...0.98)]; let i = rnd(0.05...0.25); ink = [i, i, i * rnd(0.9...1.2)]
    case 1: let p = rnd(0.08...0.25); paper = [p * rnd(0.7...1.2), p * rnd(0.8...1.3), p]; let i = rnd(0.85...0.97); ink = [i, i * rnd(0.92...1), i * rnd(0.8...0.95)]
    default: paper = [rnd(0.4...0.95), rnd(0.3...0.9), rnd(0.2...0.85)]; let l = (paper[0] + paper[1] + paper[2]) / 3
             ink = l > 0.55 ? [rnd(0...0.3), rnd(0...0.3), rnd(0...0.35)] : [rnd(0.85...1), rnd(0.8...1), rnd(0.75...1)]
    }
    let ln = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [kCTFontAttributeName as NSAttributedString.Key: f,
        kCTForegroundColorAttributeName as NSAttributedString.Key: CGColor(red: ink[0], green: ink[1], blue: ink[2], alpha: 1)]))
    var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
    let tw = CGFloat(CTLineGetTypographicBounds(ln, &asc, &desc, &lead))
    guard tw > 2 else { return nil }
    let pad = size * 0.9
    let W = Int(tw + 2 * pad), H = Int(asc + desc + 2 * pad)
    guard W < 9000, let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(red: paper[0], green: paper[1], blue: paper[2], alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
    ctx.saveGState()
    ctx.translateBy(x: CGFloat(W) / 2, y: CGFloat(H) / 2); ctx.rotate(by: rnd(-0.05...0.05)); ctx.translateBy(x: -tw / 2, y: -(asc - desc) / 2)
    ctx.textPosition = .zero; CTLineDraw(ln, ctx)
    ctx.restoreGState()
    // Éclairage inégal : dégradé multiplié, de 0,7 à 1,05.
    let ang = rnd(0...(2 * .pi)), lo = rnd(0.7...0.92)
    if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(gray: lo, alpha: 1), CGColor(gray: 1, alpha: 1)] as CFArray, locations: [0, 1]) {
        ctx.setBlendMode(.multiply)
        let c = CGPoint(x: CGFloat(W) / 2, y: CGFloat(H) / 2), r = CGFloat(max(W, H)) / 2
        ctx.drawLinearGradient(grad, start: CGPoint(x: c.x - cos(ang) * r, y: c.y - sin(ang) * r), end: CGPoint(x: c.x + cos(ang) * r, y: c.y + sin(ang) * r), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }
    guard let sharp = ctx.makeImage() else { return nil }
    var ci = CIImage(cgImage: sharp)
    // Perspective légère.
    let ex = CGFloat(W) * 0.03, ey = CGFloat(H) * 0.06
    ci = ci.applyingFilter("CIPerspectiveTransform", parameters: [
        "inputTopLeft": CIVector(x: rnd(-ex...ex), y: CGFloat(H) + rnd(-ey...ey)), "inputTopRight": CIVector(x: CGFloat(W) + rnd(-ex...ex), y: CGFloat(H) + rnd(-ey...ey)),
        "inputBottomLeft": CIVector(x: rnd(-ex...ex), y: rnd(-ey...ey)), "inputBottomRight": CIVector(x: CGFloat(W) + rnd(-ex...ex), y: rnd(-ey...ey))])
    // Flou d'objectif (σ final entre 0,5 et 1,3 pixel), puis réduction lissée.
    let sigmaF = rnd(0.5...1.3)
    ci = ci.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: sigmaF / k]).cropped(to: ci.extent)
    ci = ci.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
    let ext = ci.extent.integral
    guard let small = ciCtx.createCGImage(ci, from: ext),
          let c2 = CGContext(data: nil, width: small.width, height: small.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    c2.setFillColor(CGColor(red: paper[0] * lo, green: paper[1] * lo, blue: paper[2] * lo, alpha: 1)); c2.fill(CGRect(x: 0, y: 0, width: small.width, height: small.height))
    c2.draw(small, in: CGRect(x: 0, y: 0, width: small.width, height: small.height))
    // Bruit de capteur gaussien.
    let p = c2.data!.assumingMemoryBound(to: UInt8.self), sn = Double(rnd(2...7))
    for i in 0..<(c2.bytesPerRow * small.height) where i % 4 != 3 {
        let u1 = max(1e-9, Double(g.next() % 1_000_000) / 1_000_000), u2 = Double(g.next() % 1_000_000) / 1_000_000
        let z = (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
        p[i] = UInt8(max(0, min(255, Double(p[i]) + z * sn)))
    }
    guard let noisy = c2.makeImage() else { return nil }
    let d = NSMutableData()
    let dst = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dst, noisy, [kCGImageDestinationLossyCompressionQuality: Double(rnd(0.5...0.85))] as CFDictionary)
    CGImageDestinationFinalize(dst)
    let src = CGImageSourceCreateWithData(d, nil)!
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}
var wN = 0, w1 = 0, w5 = 0, lN = 0, l1 = 0, l5 = 0
var top1 = 0, top5 = 0, fam1 = 0, fam5 = 0, nores = 0, tested = 0
var tRead = 0.0, tMatch = 0.0
var fails: [String] = []
for _ in 0..<N {
    let ti = Int.random(in: 0..<faces.count, using: &g)
    let truth = faces[ti]
    let word = words.randomElement(using: &g)!
    let size = CGFloat.random(in: degrade ? 28...70 : 36...110, using: &g)
    guard let f = ctFont(truth, size: size) else { continue }
    let dark = Bool.random(using: &g)
    let ang = degrade ? CGFloat.random(in: -0.08...0.08, using: &g) : 0
    var img: CGImage
    if photo { guard let p = photoShot(truth, word, &g) else { continue }; img = p }
    else {
        guard let r = render(f, word, dark: dark, angle: ang) else { continue }
        img = degrade ? degradeImg(r, &g) : r
    }
    if let dir = ProcessInfo.processInfo.environment["FM_SAVE"], tested < 12 {
        let u = URL(fileURLWithPath: dir).appendingPathComponent("essai\(tested).jpg")
        if let dd = CGImageDestinationCreateWithURL(u as CFURL, UTType.jpeg.identifier as CFString, 1, nil) { CGImageDestinationAddImage(dd, img, nil); CGImageDestinationFinalize(dd) }
    }
    tested += 1
    var t = Date()
    let lines = FMReader.read(img)
    tRead += Date().timeIntervalSince(t)
    guard let line = lines.max(by: { $0.glyphs.count < $1.glyphs.count }) else { nores += 1; fails.append("\(truth.ps) « \(word) » : rien lu"); continue }
    t = Date()
    let q = FMMatch.slots(line)
    var scores = [Float](repeating: .infinity, count: faces.count)
    if line.connected && ProcessInfo.processInfo.environment["FM_NOWORD"] == nil {
        wordLines += 1
        let qf = FMWord.features(line.word, line.wordCols)
        DispatchQueue.concurrentPerform(iterations: faces.count) { i in
            if let f = ctFont(faces[i], size: 100), let d = FMWord.score(line, qFeatures: qf, font: f) { scores[i] = d }
        }
        if ProcessInfo.processInfo.environment["FM_WRATIO"] != nil, let f = ctFont(truth, size: 100), let (_, tc) = FMWord.render(line, font: f) { wordRatios.append(Float(line.wordCols) / Float(tc)) }
        if let dir = ProcessInfo.processInfo.environment["FM_WSAVE"], wordLines <= 10, let f = ctFont(truth, size: 100), let (ti2, tc) = FMWord.render(line, font: f) {
            func savePGM(_ img: [Float], _ cols: Int, _ name: String) {
                var b = [UInt8](repeating: 0, count: cols * FMWord.H)
                for c in 0..<cols { for r in 0..<FMWord.H { b[r * cols + c] = UInt8(min(255, img[c * FMWord.H + r] * 255)) } }
                let ctx = CGContext(data: &b, width: cols, height: FMWord.H, bitsPerComponent: 8, bytesPerRow: cols, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
                let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: dir + "/" + name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
                CGImageDestinationAddImage(d, ctx.makeImage()!, nil); CGImageDestinationFinalize(d)
            }
            savePGM(line.word, line.wordCols, "w\(wordLines)_q.png"); savePGM(ti2, tc, "w\(wordLines)_t.png")
            let order0 = scores.indices.sorted { scores[$0] < scores[$1] }
            if let bf = ctFont(faces[order0[0]], size: 100), let (bi, bc) = FMWord.render(line, font: bf) { savePGM(bi, bc, "w\(wordLines)_b.png") }
            print("  mot \(wordLines) : « \(line.text) » vrai \(truth.ps) d=\(scores[ti]) · 1re \(faces[order0[0]].ps) d=\(scores[order0[0]])")
        }
    } else {
    DispatchQueue.concurrentPerform(iterations: 16) { c in
        var i = c
        while i < faces.count { if let s = FMMatch.score(q, faces[i].sig!, capMode: line.capMode) { scores[i] = s.0 }; i += 16 }
    }
    }
    // Fusion avec la comparaison par mot entier sur les 300 meilleures (lignes découpées).
    let beta = Float(ProcessInfo.processInfo.environment["FM_BETA"] ?? "0")!
    if beta > 0 && !line.connected && line.wordCols > 0 {
        let cand = Array(scores.indices.sorted { scores[$0] < scores[$1] }.prefix(300))
        let qf = FMWord.features(line.word, line.wordCols)
        var wd = [Float](repeating: .infinity, count: cand.count)
        DispatchQueue.concurrentPerform(iterations: cand.count) { j in
            if let f = ctFont(faces[cand[j]], size: 100), let d = FMWord.score(line, qFeatures: qf, font: f) { wd[j] = d }
        }
        let m1 = cand.map { scores[$0] }.sorted()[cand.count / 2], m2 = wd.filter { $0.isFinite }.sorted().dropFirst(0).first.map { _ in wd.filter { $0.isFinite }.sorted()[wd.filter { $0.isFinite }.count / 2] } ?? 1
        var sc = [Float](repeating: .infinity, count: faces.count)
        for (j, i) in cand.enumerated() where wd[j].isFinite { sc[i] = scores[i] / max(m1, 1e-6) + beta * wd[j] / max(m2, 1e-6) }
        scores = sc
    }
    tMatch += Date().timeIntervalSince(t)
    let mine = scores[ti]
    if mine.isFinite { if line.connected { truthW.append(mine) } else { truth1.append(mine) } }
    let truthBlob = truth.sig!.data
    var rank = 0
    for (i, s) in scores.enumerated() where s < mine && faces[i].sig!.data != truthBlob { rank += 1 }
    let order = scores.indices.sorted { scores[$0] < scores[$1] }
    let famRank = order.firstIndex { faces[$0].fam == truth.fam } ?? 999
    if ProcessInfo.processInfo.environment["FM_BIAS"] != nil {
        for sl in q where truth.sig!.has(sl.slot) {
            let i0 = Float(truth.sig!.data[sl.slot * FM.glyphBytes]) / FM.coefScale + FM.dcShift
            if i0 > 0.02 { biasRatios.append(sl.coefs[0] / i0) }
        }
    }
    if line.connected { wN += 1; if rank == 0 { w1 += 1 }; if rank < 5 { w5 += 1 } } else { lN += 1; if rank == 0 { l1 += 1 }; if rank < 5 { l5 += 1 } }
    if rank == 0 { top1 += 1 }
    if rank >= 1 && rank < 5 && ProcessInfo.processInfo.environment["FM_TOP1"] != nil { print("  rang \(rank + 1) : \(truth.ps) ← 1re \(faces[order[0]].ps) · lu « \(line.text) » unité \(Int(line.unit)) px") }
    if rank >= 5 {
        var worst: Float = 0
        for gl in line.glyphs { let o = gl.slot * FM.glyphBytes; let div: Float = line.capMode ? truth.sig!.capRatio : 1
            for k in 0..<2 { worst = max(worst, abs(Float(truth.sig!.data[o + 64 + k]) / FM.metScale / div - gl.metrics[k])) } }
        let segOK = worst < 0.2
        if !segOK { FMReader.stats["échec " + FMReader.lastBranch, default: 0] += 1 }
        if segOK { segGood += 1 } else { segBad += 1 }
        if ProcessInfo.processInfo.environment["FM_SEG"] != nil && segOK { print(String(format: "  segOK %@ « %@ » rang %d vrai %.4f 1er %.4f %@", truth.ps, word, rank + 1, mine, scores[order[0]], faces[order[0]].ps)) }
    }
    if rank >= Int(ProcessInfo.processInfo.environment["FM_DBGMIN"] ?? "5")!, ProcessInfo.processInfo.environment["FM_DBG"] != nil {
        print("— [\(FMReader.lastBranch)] \(truth.ps) « \(word) » lu « \(line.text) » taille \(Int(size)) sombre=\(dark) unité \(line.unit) cap \(line.capMode)")
        for gl in line.glyphs { let o = gl.slot * FM.glyphBytes; print("  ", gl.char, gl.metrics.map { String(format: "%.2f", $0) }.joined(separator: " "), "| vrai", (0..<4).map { String(format: "%.2f", Float(truth.sig!.data[o + 64 + $0]) / FM.metScale) }.joined(separator: " ")) }
    }
    if rank < 5 { top5 += 1 } else { fails.append("[\(FMReader.lastBranch)] \(truth.ps) « \(word) » lu « \(line.text) » \(line.glyphs.count) l. rang \(rank + 1), 1er \(faces[order[0]].ps)") }
    if famRank == 0 { fam1 += 1 }
    if famRank < 5 { fam5 += 1 }
}
print(String(format: "essais %d · top1 %.1f %% · top5 %.1f %% · famille top1 %.1f %% top5 %.1f %% · rien lu %d", tested,
             100 * Double(top1) / Double(tested), 100 * Double(top5) / Double(tested), 100 * Double(fam1) / Double(tested), 100 * Double(fam5) / Double(tested), nores))
print(String(format: "temps moyen : lecture %.0f ms, comparaison %.0f ms", 1000 * tRead / Double(tested), 1000 * tMatch / Double(tested)))
print(FMReader.stats, "mots entiers :", wordLines)
if !biasRatios.isEmpty { let b = biasRatios.sorted(); print("encre image / police : p10 \(b[b.count / 10]) médiane \(b[b.count / 2]) p90 \(b[b.count * 9 / 10])") }
func q(_ v: [Float], _ p: Double) -> Float { v.isEmpty ? .nan : v.sorted()[min(v.count - 1, Int(Double(v.count) * p))] }
print("distance vraie, lettres : médiane \(q(truth1, 0.5)) p80 \(q(truth1, 0.8)) ; mot : médiane \(q(truthW, 0.5)) p80 \(q(truthW, 0.8))")
if !wordRatios.isEmpty { let r = wordRatios.sorted(); print("largeur mot image / police : p10 \(r[r.count / 10]) médiane \(r[r.count / 2]) p90 \(r[r.count * 9 / 10])") }
print("lignes par lettres : \(lN) · 1re \(l1) · top5 \(l5) ; mots entiers : \(wN) · 1re \(w1) · top5 \(w5)")
print("échecs : découpe juste \(segGood), découpe fausse \(segBad)")
if ProcessInfo.processInfo.environment["FM_FAILS"] != nil { for f in fails.prefix(80) { print(" ✗", f) } }
