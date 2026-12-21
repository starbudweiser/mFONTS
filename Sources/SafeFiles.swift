// Garde-fous sur les fichiers venus de l'extérieur (archives, polices) : taille avant décompression, vraie signature de police.
import Foundation

enum SafeFiles {
    /// Taille maximale d'un fichier de police accepté.
    static let maxFont: Int = 300_000_000
    /// Taille maximale d'une fiche de bibliothèque (JSON).
    static let maxManifest: Int = 5_000_000

    /// Taille décompressée d'une archive .zip, lue dans son répertoire central sans rien extraire. nil si illisible.
    static func uncompressedBytes(_ zip: URL) -> Int64? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/zipinfo"); p.arguments = ["-t", zip.path]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        guard let s = String(data: d.prefix(4096), encoding: .utf8),
              let r = s.range(of: #"(\d+) bytes uncompressed"#, options: .regularExpression),
              let n = Int64(s[r].split(separator: " ")[0]) else { return nil }
        return n
    }

    /// Vrai fichier de police (TrueType, OpenType, collection) de taille raisonnable : jamais un autre contenu renommé en .ttf.
    static func isFont(_ u: URL) -> Bool {
        guard let v = try? u.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true,
              let size = v.fileSize, size >= 12, size <= maxFont,
              let h = try? FileHandle(forReadingFrom: u), let d = try? h.read(upToCount: 4) else { return false }
        try? h.close()
        return d == Data([0, 1, 0, 0]) || d == Data("OTTO".utf8) || d == Data("true".utf8) || d == Data("ttcf".utf8)
    }
}
