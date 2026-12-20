// mFONTS — haut de fenêtre Socle « Mix 2 » (modèle Socle swift/TitleBand.swift) : bandeau de 52 px sur toute la
// largeur, boutons de fenêtre à x = 20, 43 et 66, nom de l'appli à 104 px, sur un seul axe ; filet en bas.
import AppKit
import SwiftUI

@MainActor
enum WindowChrome {
    static let barHeight: CGFloat = 52
    static let nameX: CGFloat = 104
    private static var delegates: [ObjectIdentifier: Delegate] = [:]

    static func apply(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        let d = Delegate(); delegates[ObjectIdentifier(window)] = d; window.delegate = d
        watch(window)
    }

    /// Un changement de thème ou de titre remet la barre à 32 px sans prévenir le délégué : on surveille son cadre.
    private static func watch(_ window: NSWindow) {
        guard let container = window.standardWindowButton(.closeButton)?.superview?.superview else { return }
        container.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: container, queue: nil) { [weak window, weak container] _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let window, let container, abs(container.frame.height - barHeight) > 0.5 { placeButtons(window) }
                }
            }
        }
    }

    /// macOS replace les boutons à chaque redimensionnement ou changement de focus : à rappeler après chacun.
    static func placeButtons(_ window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen), let close = window.standardWindowButton(.closeButton),
              let container = close.superview?.superview else { return }
        container.frame = NSRect(x: 0, y: window.frame.height - barHeight, width: window.frame.width, height: barHeight)
        close.superview?.frame = container.bounds
        for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
            guard let button = window.standardWindowButton(kind) else { continue }
            button.setFrameOrigin(NSPoint(x: 20 + CGFloat(i) * 23, y: (barHeight - button.frame.height) / 2))
        }
    }

    final class Delegate: NSObject, NSWindowDelegate {
        private func again(_ n: Notification) {
            guard let w = n.object as? NSWindow else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { WindowChrome.placeButtons(w) } }
        }
        func windowDidResize(_ n: Notification) { again(n) }
        func windowDidBecomeKey(_ n: Notification) { again(n) }
        func windowDidResignKey(_ n: Notification) { again(n) }
        func windowDidExitFullScreen(_ n: Notification) { again(n) }
    }
}

/// Zones vides du bandeau : elles déplacent la fenêtre (double-clic : agrandir).
struct WindowDragArea: NSViewRepresentable {
    final class Handle: NSView {
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Bandeau du haut : nom de l'appli (première lettre en couleur) à droite des boutons de fenêtre.
struct TitleBand: View {
    let name: String
    var body: some View {
        (Text(String(name.prefix(1))).foregroundColor(Color(red: 0x2C / 255, green: 0x9E / 255, blue: 0xD6 / 255))
         + Text(String(name.dropFirst())).foregroundColor(Theme.text))
            .font(.system(size: 15, weight: .bold))
            .allowsHitTesting(false)
            .padding(.leading, WindowChrome.nameX)
            .frame(maxWidth: .infinity, minHeight: WindowChrome.barHeight, maxHeight: WindowChrome.barHeight, alignment: .leading)
            .background(WindowDragArea())
            .background(Theme.side)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1).allowsHitTesting(false) }
    }
}
