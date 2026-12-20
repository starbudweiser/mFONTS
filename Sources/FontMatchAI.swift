// mFONTS — second avis par Claude (facultatif, désactivé par défaut). Seule la zone de texte est envoyée.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Security

struct FMSuggestion: Identifiable, Sendable, Hashable {
    var id: String { name }
    let name: String
    let confidence: Int
    let category: String
    let note: String
}

enum FMAI {
    static let model = "claude-opus-5-5"
    private static let service = "fr.stephan.mfonts.anthropic"

    // MARK: clé API (trousseau)

    static var hasKey: Bool { key() != nil }

    static func key() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: "api", kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    @discardableResult
    static func setKey(_ k: String?) -> Bool {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "api"]
        SecItemDelete(base as CFDictionary)
        guard let k = k?.trimmingCharacters(in: .whitespacesAndNewlines), !k.isEmpty, let d = k.data(using: .utf8) else { return true }
        var add = base; add[kSecValueData as String] = d; add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    // MARK: requête

    enum Failure: LocalizedError {
        case noKey, http(Int, String), refused, unreadable
        var errorDescription: String? {
            switch self {
            case .noKey: return L.t("idf.ai.nokey")
            case .http(let c, let m): return c == 401 ? L.t("idf.ai.badkey") : "HTTP \(c) · \(m)"
            case .refused: return L.t("idf.ai.refused")
            case .unreadable: return L.t("idf.ai.unreadable")
            }
        }
    }

    /// Demande les polices les plus probables pour une image de texte (PNG, 1 600 px au plus).
    static func suggest(_ image: CGImage) async throws -> [FMSuggestion] {
        guard let key = key() else { throw Failure.noKey }
        guard let png = pngData(image, maxSide: 1600) else { throw Failure.unreadable }
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["fonts"],
            "properties": ["fonts": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["name", "confidence", "category", "note"],
                "properties": ["name": ["type": "string"], "confidence": ["type": "integer"],
                               "category": ["type": "string", "enum": ["serif", "sans", "script", "mono", "display"]],
                               "note": ["type": "string"]]]]]]
        let prompt = """
        Identify the typeface used for the text in this image. Give up to 6 candidate font families, most likely first, \
        commercial fonts included, using the family name exactly as foundries publish it (for example "ITC Avant Garde Gothic", "Futura PT"). \
        confidence is 0 to 100. note is one short phrase, in French, naming the visual clue (terminals, contrast, a distinctive letter).
        """
        let body: [String: Any] = [
            "model": model, "max_tokens": 16000,
            "fallbacks": "default",
            "output_config": ["effort": "low", "format": ["type": "json_schema", "schema": schema]],
            "messages": [["role": "user", "content": [
                ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]],
                ["type": "text", "text": prompt]]]]]
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard code == 200, let obj else {
            let msg = ((obj?["error"] as? [String: Any])?["message"] as? String) ?? ""
            throw Failure.http(code, String(msg.prefix(160)))
        }
        if obj["stop_reason"] as? String == "refusal" { throw Failure.refused }
        let text = (obj["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        guard let jd = text.data(using: .utf8), let j = try? JSONSerialization.jsonObject(with: jd) as? [String: Any],
              let fonts = j["fonts"] as? [[String: Any]] else { throw Failure.unreadable }
        return fonts.compactMap { f in
            guard let n = f["name"] as? String, !n.isEmpty else { return nil }
            return FMSuggestion(name: n, confidence: max(0, min(100, f["confidence"] as? Int ?? 0)), category: f["category"] as? String ?? "", note: f["note"] as? String ?? "")
        }
    }

    static func pngData(_ img: CGImage, maxSide: Int) -> Data? {
        var src = img
        let m = max(img.width, img.height)
        if m > maxSide, let c = CGContext(data: nil, width: img.width * maxSide / m, height: img.height * maxSide / m, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            c.interpolationQuality = .high
            c.draw(img, in: CGRect(x: 0, y: 0, width: c.width, height: c.height))
            if let s = c.makeImage() { src = s }
        }
        let d = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dst, src, nil)
        return CGImageDestinationFinalize(dst) ? d as Data : nil
    }
}
