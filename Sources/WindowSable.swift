// Clair sable (Socle) jusque dans la barre de titre ; le sombre garde les couleurs du système.
import AppKit

extension NSWindow {
    @MainActor func sable() {
        titlebarAppearsTransparent = true
        backgroundColor = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .windowBackgroundColor : NSColor(srgbRed: 0xec / 255, green: 0xe3 / 255, blue: 0xd0 / 255, alpha: 1)
        }
    }
}
