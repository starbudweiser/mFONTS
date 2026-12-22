// Simulateur de stylet pour `--selftest-ink` : des évènements « tablette » (pression, inclinaison) tels que macOS les livre
// à partir d'une Wacom/Huion ou d'un Pencil en Sidecar, remis directement à la zone d'écriture, sans toucher au curseur.
import SwiftUI
import AppKit

enum InkStylusSim {
    struct Pen { let name: String; let hz: Double; let force: (Double) -> Double; let tilt: (Double, Double) }
    static let pens = [
        Pen(name: "tablette graphique", hz: 200, force: { 0.05 + 0.9 * sin($0 * .pi) }, tilt: (0.35, -0.2)),
        Pen(name: "Pencil (iPad Sidecar)", hz: 240, force: { 0.3 + 0.4 * $0 }, tilt: (-0.5, 0.4)),
        Pen(name: "appui très léger", hz: 133, force: { _ in 0.02 }, tilt: (0, 0))]

    /// Un évènement stylet à la position `p` (coordonnées de fenêtre).
    static func event(_ type: CGEventType, _ p: CGPoint, _ force: Double, _ tilt: (Double, Double)) -> NSEvent {
        let h = NSScreen.screens.first?.frame.height ?? 0       // évènement sans fenêtre : NSEvent rend les coordonnées d'écran Cocoa
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: p.x, y: h - p.y), mouseButton: .left)!
        e.setIntegerValueField(.mouseEventSubtype, value: 1)     // 1 = point de tablette
        e.setDoubleValueField(.mouseEventPressure, value: force)
        e.setDoubleValueField(.tabletEventTiltX, value: tilt.0)
        e.setDoubleValueField(.tabletEventTiltY, value: tilt.1)
        return NSEvent(cgEvent: e)!
    }

    /// Le stylet approche de la tablette, pointe ou gomme (`eraser`), ou s'en éloigne (`enter` faux).
    static func proximity(eraser: Bool, enter: Bool = true) -> NSEvent {
        let e = CGEvent(source: nil)!
        e.type = .tabletProximity
        e.setIntegerValueField(.tabletProximityEventPointerType, value: eraser ? 3 : 1)   // 1 = pointe, 3 = gomme
        e.setIntegerValueField(.tabletProximityEventEnterProximity, value: enter ? 1 : 0)
        return NSEvent(cgEvent: e)!
    }

    /// Trace un trait de `n` points le long de `path` (0…1 → coordonnées de la vue).
    @MainActor static func stroke(_ v: InkPadView, _ pen: Pen, n: Int, spin: Bool = false, path: (Double) -> CGPoint) {
        func ev(_ t: CGEventType, _ u: Double) -> NSEvent { event(t, v.convert(path(u), to: nil), t == .leftMouseUp ? 0 : pen.force(u), pen.tilt) }
        v.mouseDown(with: ev(.leftMouseDown, 0))
        for i in 1..<max(1, n) {
            v.mouseDragged(with: ev(.leftMouseDragged, Double(i) / Double(n - 1)))
            if spin { v.displayIfNeeded(); RunLoop.main.run(until: Date()) }
        }
        v.mouseUp(with: ev(.leftMouseUp, 1))
    }

    @MainActor static func run(_ check: (String, Bool) -> Void) {
        let v = InkPadView(frame: NSRect(x: 0, y: 0, width: 300, height: 300))
        let win = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = v
        var got: [InkStroke] = []
        v.onChange = { got = $0 }
        let probe = event(.leftMouseDown, CGPoint(x: 40, y: 50), 0.5, (0.35, -0.2))
        check("évènement simulé reconnu comme stylet (pression \(probe.pressure), position \(Int(probe.locationInWindow.x)),\(Int(probe.locationInWindow.y)))",
              probe.subtype == .tabletPoint && abs(probe.pressure - 0.5) < 0.01 && abs(probe.locationInWindow.x - 40) < 1 && abs(probe.locationInWindow.y - 50) < 1)
        for pen in pens {
            v.strokes = []; got = []; InkStore.shared.stylus = false
            stroke(v, pen, n: 60) { CGPoint(x: 40 + 200 * $0, y: 210 - 100 * $0) }
            let s = got.first ?? []
            let forces = s.map { $0[3] }, want = (0..<60).map { pen.force(Double($0) / 59) }
            check("\(pen.name) : 60 points gardés (\(s.count))", got.count == 1 && s.count == 60)
            check("\(pen.name) : pression fidèle (\(forces.min() ?? -1) à \(forces.max() ?? -1))", forces.count == want.count && zip(forces, want).allSatisfy { abs($0 - $1) < 0.02 })
            check("\(pen.name) : inclinaison \(s.first?[4] ?? -1)°, stylet détecté", InkStore.shared.stylus && (pen.tilt.0 == 0 ? (s.first?[4] ?? -1) == 0 : (s.first?[4] ?? 0) > 5))
        }
        v.strokes = []; got = []
        stroke(v, pens[0], n: 1) { _ in CGPoint(x: 150, y: 100) }
        check("point (i, ponctuation) gardé", got.count == 1 && got[0].count == 1)
        v.strokes = []; got = []
        stroke(v, pens[1], n: 6000) { CGPoint(x: 20 + 260 * $0, y: 150 + 60 * sin($0 * 40)) }
        check("trait interminable borné à 4000 points (\(got.first?.count ?? 0))", got.first?.count == 4000)

        v.strokes = []; got = []
        stroke(v, pens[0], n: 30) { CGPoint(x: 40 + 200 * $0, y: 80) }
        stroke(v, pens[0], n: 30) { CGPoint(x: 40 + 200 * $0, y: 220) }
        InkPadView.proximity(proximity(eraser: true))
        stroke(v, pens[0], n: 30) { CGPoint(x: 140, y: 40 + 80 * $0) }        // croise le premier trait seulement
        check("gomme : le trait touché disparaît, l'autre reste (\(got.count))", got.count == 1 && (got.first?.first?[1] ?? -1) > 0)
        stroke(v, pens[0], n: 30) { CGPoint(x: 20 + 30 * $0, y: 20) }
        check("gomme dans le vide : rien ne change, rien n'est écrit", got.count == 1 && v.strokes.count == 1)
        InkPadView.proximity(proximity(eraser: true, enter: false))
        InkPadView.proximity(proximity(eraser: false))
        stroke(v, pens[0], n: 30) { CGPoint(x: 40 + 200 * $0, y: 150) }
        check("stylet remis à l'endroit : il écrit de nouveau (\(got.count))", got.count == 2)

        // Fluidité dans la feuille complète : un stylet envoie un point toutes les 4 à 8 ms.
        UserDefaults.standard.set(0, forKey: "inkLayout")
        for n in 0..<3 { InkStore.shared.set("a", slot: n, []) }
        let host = NSHostingView(rootView: InkCaptureView(shown: .constant(true)))
        host.frame = NSRect(x: 0, y: 0, width: 1120, height: 700)
        let w = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
        w.contentView = host; w.setFrameOrigin(NSPoint(x: -3000, y: -3000)); w.orderBack(nil); w.layoutIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(1))
        func pads(_ v: NSView) -> [InkPadView] { (v as? InkPadView).map { [$0] } ?? v.subviews.flatMap(pads) }
        guard let pv = pads(host).first else { check("zone d'écriture dans la feuille", false); return }
        let t0 = Date()
        for k in 0..<3 { stroke(pv, pens[0], n: 200, spin: true) { CGPoint(x: 30 + 200 * $0, y: 80 + Double(k) * 50 + 30 * sin($0 * 12)) } }
        let ms = Date().timeIntervalSince(t0) * 1000 / 600
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        check(String(format: "fluidité : %.1f ms par point (moins de 4 attendu)", ms), ms < 4)
        check("3 traits au stylet arrivés dans le brouillon (\(InkStore.shared.traces("a")[0].count))", InkStore.shared.traces("a")[0].count == 3)
        for n in 0..<3 { InkStore.shared.set("a", slot: n, []) }
        InkStore.shared.flush()
        w.orderOut(nil)
    }
}
