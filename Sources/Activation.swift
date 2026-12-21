// mFONTS — activation des polices (CoreText) et création des polices d'aperçu sans les activer.
import Foundation
import CoreText
import SwiftUI

enum Activation {
    enum Outcome { case ok, failed, protected }

    /// Seul endroit qui active ou désactive. Un doublon d'une police critique de macOS est refusé
    /// tant que `allowCritical` n'est pas donné par une confirmation explicite.
    static func set(_ f: FontRec, on: Bool, persistent: Bool, allowCritical: Bool = false) -> Outcome {
        if !on {
            if case .failed = FontRelease.unregister(f.url) { return .failed }
            return .ok
        }
        if !allowCritical && FontGuard.isProtected(f.url) { return .protected }
        var err: Unmanaged<CFError>?
        if CTFontManagerRegisterFontsForURL(f.url as CFURL, persistent ? .persistent : .session, &err) { return .ok }
        let code = (err?.takeRetainedValue() as Error? as NSError?)?.code ?? 0
        return code == CTFontManagerError.alreadyRegistered.rawValue ? .ok : .failed
    }
}

/// Polices d'aperçu créées depuis le fichier, sans activation.
@MainActor
enum FontCache {
    private static var cache: [String: CTFontDescriptor] = [:]
    private static var order: [String] = []
    private static var missing: Set<String> = []
    /// Au-delà, les plus anciens aperçus sont oubliés : chaque police chargée garde ses données en mémoire (plusieurs Mo pour 100 polices).
    private static let limit = 700

    static func exists(_ f: FontRec) -> Bool { descriptor(f) != nil }

    private static func descriptor(_ f: FontRec) -> CTFontDescriptor? {
        if let d = cache[f.id] { return d }
        if missing.contains(f.id) { return nil }
        guard let ds = CTFontManagerCreateFontDescriptorsFromURL(f.url as CFURL) as? [CTFontDescriptor], !ds.isEmpty else { missing.insert(f.id); return nil }
        let d = ds.first { (CTFontDescriptorCopyAttribute($0, kCTFontNameAttribute) as? String) == f.ps } ?? ds[0]
        cache[f.id] = d
        order.append(f.id)
        if order.count > limit { for k in order.prefix(limit / 3) { cache[k] = nil }; order.removeFirst(limit / 3) }
        return d
    }

    static func font(_ f: FontRec, size: CGFloat) -> Font {
        guard let d = descriptor(f) else { return .system(size: size) }
        return Font(CTFontCreateWithFontDescriptor(d, size, nil))
    }

    static func nsFont(_ f: FontRec, size: CGFloat) -> NSFont {
        guard let d = descriptor(f) else { return .systemFont(ofSize: size) }
        return unsafeBitCast(CTFontCreateWithFontDescriptor(d, size, nil), to: NSFont.self)
    }

    static func reset() { cache = [:]; order = []; missing = [] }
}
