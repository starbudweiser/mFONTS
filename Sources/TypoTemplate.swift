// mFONTS — gabarit de la feuille d'écriture : source unique pour dessiner le PDF et pour le relire.
// Unités : millimètres, origine en haut à gauche de la page A4 (210 × 297).
import Foundation
import CoreGraphics

struct TypoCell: Codable, Hashable {
    let face: Int          // 0 recto, 1 verso, 2 texte
    let rect: CGRect       // case entière, en mm
    let char: String       // caractère écrit dans la case
    let variant: Int       // 1 = premier tracé, 2 = tracé de variante
    var label: String { variant > 1 ? "\(char) · \(variant)" : char }

    // Guides, en mm depuis le haut de la case (mêmes mesures dans toutes les cases).
    static let descFromBottom = 2.0, descender = 4.0, xHeight = 6.0, capHeight = 9.0, accentZone = 3.5
    var baseline: Double { rect.maxY - Self.descFromBottom - Self.descender }
    var xLine: Double { baseline - Self.xHeight }
    var capLine: Double { baseline - Self.capHeight }
    var accentLine: Double { capLine - Self.accentZone }
    var descLine: Double { baseline + Self.descender }
}

struct TypoSection { let title: String; let note: String; let cells: [TypoCell]; let y: Double }

struct TypoTextLine: Hashable {
    let model: String?     // phrase à recopier ; nil = phrase libre
    let top: Double        // haut du bloc, en mm
    static let xHeight = 4.0, capHeight = 6.5, descender = 3.0
    var baseline: Double { top + 18 }
    var xLine: Double { baseline - Self.xHeight }
    var capLine: Double { baseline - Self.capHeight }
    var descLine: Double { baseline + Self.descender }
    var writeRect: CGRect { CGRect(x: TypoTemplate.x0, y: capLine - 4, width: TypoTemplate.x1 - TypoTemplate.x0, height: descLine + 3 - (capLine - 4)) }
}

struct TypoFace {
    let index: Int
    let sections: [TypoSection]
    let lines: [TypoTextLine]
    let trialRect: CGRect?   // ligne d'essai (recto)
    var cells: [TypoCell] { sections.flatMap(\.cells) }
}

enum TypoTemplate {
    static let version = 1
    static let pageW = 210.0, pageH = 297.0
    static let x0 = 16.0, x1 = 194.0, cols = 10, gap = 1.5, cellH = 24.0
    static var cellW: Double { (x1 - x0 - Double(cols - 1) * gap) / Double(cols) }
    static let gridTop = 41.0, sectionHead = 5.0
    /// Repères d'angle : carrés de 6 mm (anneau + point), plus un petit carré d'orientation à droite du coin haut-gauche.
    static let fiducials: [CGPoint] = [CGPoint(x: 6, y: 6), CGPoint(x: 198, y: 6), CGPoint(x: 6, y: 285), CGPoint(x: 198, y: 285)]
    static let fiducialSize = 6.0
    static let orientMark = CGRect(x: 13.5, y: 6, width: 2, height: 2)
    static let qrRect = CGRect(x: 176, y: 8, width: 16, height: 16)
    static let penTest = CGRect(x: 126, y: 18.5, width: 42, height: 8)

    static let lower = "abcdefghijklmnopqrstuvwxyz".map(String.init)
    static let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map(String.init)
    static let digits = "0123456789".map(String.init)
    static let accented = "à â ä á ç é è ê ë í î ï ì ó ô ö ò ú ù û ü ÿ ñ œ æ ß ø å ã õ".split(separator: " ").map(String.init)
    static let marks = ["\u{00B4}", "`", "^", "\u{00A8}", "~", "\u{00B8}", "\u{02DA}", "Æ", "¿", "¡"]
    static let punctuation = [".", ",", ";", ":", "!", "?", "'", "\u{2019}", "\"", "«", "»", "(", ")", "[", "]", "-", "\u{2013}", "\u{2014}", "/", "\u{2026}"]
    static let symbols = ["@", "#", "&", "*", "+", "\u{2212}", "=", "%", "€", "$", "£", "¥", "_", "<", ">", "|", "\\", "°", "§", "©"]

    static func faces(lang: String) -> [TypoFace] {
        let t = TypoText.table(lang)
        func layout(_ face: Int, _ specs: [(String, String, [(String, Int)])]) -> ([TypoSection], Double) {
            var y = gridTop, out: [TypoSection] = []
            for (title, note, chars) in specs {
                let top = y; y += sectionHead
                var cells: [TypoCell] = []
                for (i, c) in chars.enumerated() {
                    let col = i % cols, row = i / cols
                    cells.append(TypoCell(face: face, rect: CGRect(x: x0 + Double(col) * (cellW + gap), y: y + Double(row) * (cellH + gap), width: cellW, height: cellH), char: c.0, variant: c.1))
                }
                y += Double((chars.count + cols - 1) / cols) * (cellH + gap) + 1.5
                out.append(TypoSection(title: title, note: note, cells: cells, y: top))
            }
            return (out, y)
        }
        let one = { (a: [String]) in a.map { ($0, 1) } }
        let (recto, ry) = layout(0, [
            (t["sec.lower"]!, t["sec.lower.note"]!, one(lower) + ["e", "a", "s", "t"].map { ($0, 2) }),
            (t["sec.upper"]!, t["sec.upper.note"]!, one(upper + ["À", "É", "Ç", "Œ"])),
            (t["sec.digits"]!, "", one(digits)),
        ])
        let (verso, _) = layout(1, [
            (t["sec.accents"]!, t["sec.accents.note"]!, one(accented)),
            (t["sec.marks"]!, t["sec.marks.note"]!, one(marks)),
            (t["sec.punct"]!, "", one(punctuation)),
            (t["sec.symbols"]!, "", one(symbols)),
        ])
        var lines: [TypoTextLine] = []
        var y = 44.0
        for p in TypoText.phrases(lang) + [nil] { lines.append(TypoTextLine(model: p, top: y)); y += 28.5 }
        return [
            TypoFace(index: 0, sections: recto, lines: [], trialRect: CGRect(x: x0, y: ry + 6, width: x1 - x0, height: 16)),
            TypoFace(index: 1, sections: verso, lines: [], trialRect: nil),
            TypoFace(index: 2, sections: [], lines: lines, trialRect: nil),
        ]
    }

    /// Code de page lisible sans Vision : 8 carrés dans la marge gauche.
    /// bits 0-1 face, 2-3 langue, 4-6 version, 7 parité paire.
    static let langs = ["fr", "en", "es", "it"]
    static let codeRects: [CGRect] = (0..<8).map { CGRect(x: 8.2, y: 15 + Double($0) * 2.4, width: 1.6, height: 1.6) }
    static func codeBits(face: Int, lang: String) -> [Bool] {
        let v = face | ((langs.firstIndex(of: lang) ?? 1) << 2) | ((version & 7) << 4)
        var b = (0..<7).map { v >> $0 & 1 == 1 }
        b.append(b.filter { $0 }.count % 2 == 1)
        return b
    }
    static func parseCode(_ b: [Bool]) -> (version: Int, face: Int, lang: String)? {
        guard b.count == 8, b.filter({ $0 }).count % 2 == 0 else { return nil }
        let v = (0..<7).reduce(0) { $0 | ((b[$1] ? 1 : 0) << $1) }
        let face = v & 3, ver = v >> 4 & 7
        guard face <= 2, ver == version else { return nil }
        return (ver, face, langs[v >> 2 & 3])
    }

    /// Contenu du QR de chaque face : gabarit, version, face, langue.
    static func qrPayload(face: Int, lang: String) -> String { "MFONTS-TYPO|v\(version)|f\(face)|\(lang)" }
    static func parseQR(_ s: String) -> (version: Int, face: Int, lang: String)? {
        let p = s.split(separator: "|").map(String.init)
        guard p.count == 4, p[0] == "MFONTS-TYPO", let v = Int(p[1].dropFirst()), v == version, let f = Int(p[2].dropFirst()), (0...2).contains(f),
              TypoText.tables[p[3]] != nil else { return nil }
        return (v, f, p[3])
    }
}

/// Textes imprimés sur la feuille, dans les quatre langues de l'appli.
enum TypoText {
    static func table(_ lang: String) -> [String: String] { tables[lang] ?? tables["en"]! }
    static func phrases(_ lang: String) -> [String] { sentences[lang] ?? sentences["en"]! }

    static let sentences: [String: [String]] = [
        "fr": ["Portez ce vieux whisky au juge blond qui fume.", "Elles entrent tranquillement dans la maison.", "Le chat noir dort sous la table, près du feu.",
               "Quatre oiseaux chantaient au-dessus des toits.", "Bientôt, l'été reviendra avec ses longues soirées.", "Mme Rousseau a payé 12,50 € le 24/12/2026 à 18 h.",
               "Il faut apprendre à écrire comme on respire."],
        "en": ["The quick brown fox jumps over the lazy dog.", "She sells seashells by the quiet seashore.", "We will meet at the little bookshop at noon.",
               "Every morning the old ferry crosses the river.", "Please bring three apples and a jar of honey.", "Mr Wallace paid $12.50 on 24/12/2026 at 6 pm.",
               "Writing by hand should feel like breathing."],
        "es": ["El veloz murciélago hindú comía feliz cardillo y kiwi.", "Ellas entran tranquilamente en la casa.", "El gato negro duerme bajo la mesa, junto al fuego.",
               "Cuatro pájaros cantaban sobre los tejados.", "Pronto volverá el verano con sus largas tardes.", "La Sra. Ruiz pagó 12,50 € el 24/12/2026 a las 18 h.",
               "Hay que aprender a escribir como se respira."],
        "it": ["Quel vituperabile xenofobo zelante assaggia il whisky ed esclama alleluja!", "Loro entrano tranquillamente nella casa.", "Il gatto nero dorme sotto il tavolo, vicino al fuoco.",
               "Quattro uccelli cantavano sopra i tetti.", "Presto tornerà l'estate con le sue lunghe serate.", "La sig.ra Rossi ha pagato 12,50 € il 24/12/2026 alle 18.",
               "Bisogna imparare a scrivere come si respira."],
    ]

    static let tables: [String: [String: String]] = [
        "fr": ["title": "Ma typo manuscrite", "writer": "Écriture de",
               "face0": "Feuille 1 · recto : lettres et chiffres", "face1": "Feuille 1 · verso : accents, ponctuation, symboles", "face2": "Feuille 2 · recto : texte de liaison",
               "step0.1": "Stylo noir ou bleu foncé", "step0.2": "Un caractère par case, posé sur la ligne de base", "step0.3": "Écrivez comme d'habitude",
               "step1.1": "Même stylo qu'au recto", "step1.2": "Les accents seuls servent aux majuscules accentuées", "step1.3": "Ponctuation : posez-la sur la ligne",
               "step2": "Recopiez chaque phrase sous son modèle, avec votre écriture de tous les jours. Attachez les lettres si c'est votre habitude.",
               "pen": "test du stylo : griffonnez",
               "sec.lower": "Minuscules", "sec.lower.note": "les 4 dernières cases : un 2ᵉ e, a, s, t pour varier le texte",
               "sec.upper": "Majuscules", "sec.upper.note": "avec les quatre majuscules accentuées les plus courantes", "sec.digits": "Chiffres",
               "sec.accents": "Lettres accentuées", "sec.accents.note": "français, espagnol, italien, allemand, portugais, scandinave",
               "sec.marks": "Accents seuls et signes inversés", "sec.marks.note": "É, Ñ, Ô, Ü… seront composées à partir de vos majuscules et de ces accents",
               "sec.punct": "Ponctuation", "sec.symbols": "Symboles",
               "trial": "Ligne d'essai", "trial.note": "prénom et nom, à votre taille habituelle, sans guides", "free": "Une phrase de votre choix, comme elle vous vient :",
               "foot": "Imprimez à 100 % (sans « ajuster à la page ») · scannez à 300 ppp minimum · ou remplissez ce PDF au stylet sur une tablette.",
               "foot2": "mFONTS apprend ici vos liaisons, l'espace entre vos mots et votre rythme."],
        "en": ["title": "My handwriting font", "writer": "Handwriting of",
               "face0": "Sheet 1 · front: letters and digits", "face1": "Sheet 1 · back: accents, punctuation, symbols", "face2": "Sheet 2 · front: joining text",
               "step0.1": "Black or dark blue pen", "step0.2": "One character per box, sitting on the baseline", "step0.3": "Write as you usually do",
               "step1.1": "Same pen as the front", "step1.2": "Accents alone are used for accented capitals", "step1.3": "Punctuation sits on the line",
               "step2": "Copy each sentence under its model, in your everyday handwriting, joined up if that's how you write.",
               "pen": "pen test: scribble here",
               "sec.lower": "Lowercase", "sec.lower.note": "last 4 boxes: a second e, a, s, t to vary the text",
               "sec.upper": "Capitals", "sec.upper.note": "with the four most common accented capitals", "sec.digits": "Digits",
               "sec.accents": "Accented letters", "sec.accents.note": "French, Spanish, Italian, German, Portuguese, Nordic",
               "sec.marks": "Accents alone and inverted marks", "sec.marks.note": "É, Ñ, Ô, Ü… will be built from your capitals and these accents",
               "sec.punct": "Punctuation", "sec.symbols": "Symbols",
               "trial": "Trial line", "trial.note": "first and last name, at your usual size, no guides", "free": "A sentence of your own, as it comes:",
               "foot": "Print at 100% (no \"fit to page\") · scan at 300 dpi or more · or fill in this PDF with a stylus on a tablet.",
               "foot2": "This is where mFONTS learns your joins, your word spacing and your rhythm."],
        "es": ["title": "Mi tipografía manuscrita", "writer": "Letra de",
               "face0": "Hoja 1 · anverso: letras y cifras", "face1": "Hoja 1 · reverso: acentos, puntuación, símbolos", "face2": "Hoja 2 · anverso: texto de enlace",
               "step0.1": "Bolígrafo negro o azul oscuro", "step0.2": "Un carácter por casilla, apoyado en la línea base", "step0.3": "Escriba como de costumbre",
               "step1.1": "El mismo bolígrafo que en el anverso", "step1.2": "Los acentos sueltos sirven para las mayúsculas acentuadas", "step1.3": "Puntuación: apóyela en la línea",
               "step2": "Copie cada frase bajo su modelo, con su letra de todos los días, ligada si es su costumbre.",
               "pen": "prueba del bolígrafo: garabatee",
               "sec.lower": "Minúsculas", "sec.lower.note": "las 4 últimas casillas: otra e, a, s, t para variar el texto",
               "sec.upper": "Mayúsculas", "sec.upper.note": "con las cuatro mayúsculas acentuadas más comunes", "sec.digits": "Cifras",
               "sec.accents": "Letras acentuadas", "sec.accents.note": "francés, español, italiano, alemán, portugués, escandinavo",
               "sec.marks": "Acentos sueltos y signos invertidos", "sec.marks.note": "É, Ñ, Ô, Ü… se compondrán con sus mayúsculas y estos acentos",
               "sec.punct": "Puntuación", "sec.symbols": "Símbolos",
               "trial": "Línea de prueba", "trial.note": "nombre y apellido, a su tamaño habitual, sin guías", "free": "Una frase a su elección, como le salga:",
               "foot": "Imprima al 100 % (sin «ajustar a la página») · escanee a 300 ppp como mínimo · o rellene este PDF con un lápiz en una tableta.",
               "foot2": "Aquí mFONTS aprende sus enlaces, el espacio entre palabras y su ritmo."],
        "it": ["title": "Il mio carattere scritto a mano", "writer": "Grafia di",
               "face0": "Foglio 1 · fronte: lettere e cifre", "face1": "Foglio 1 · retro: accenti, punteggiatura, simboli", "face2": "Foglio 2 · fronte: testo di legatura",
               "step0.1": "Penna nera o blu scuro", "step0.2": "Un carattere per casella, appoggiato sulla linea di base", "step0.3": "Scriva come al solito",
               "step1.1": "La stessa penna del fronte", "step1.2": "Gli accenti da soli servono per le maiuscole accentate", "step1.3": "Punteggiatura: appoggiata sulla linea",
               "step2": "Ricopi ogni frase sotto il suo modello, con la sua grafia di tutti i giorni, in corsivo se è la sua abitudine.",
               "pen": "prova della penna: scarabocchi",
               "sec.lower": "Minuscole", "sec.lower.note": "le ultime 4 caselle: un'altra e, a, s, t per variare il testo",
               "sec.upper": "Maiuscole", "sec.upper.note": "con le quattro maiuscole accentate più comuni", "sec.digits": "Cifre",
               "sec.accents": "Lettere accentate", "sec.accents.note": "francese, spagnolo, italiano, tedesco, portoghese, scandinavo",
               "sec.marks": "Accenti da soli e segni capovolti", "sec.marks.note": "É, Ñ, Ô, Ü… saranno composte dalle sue maiuscole e da questi accenti",
               "sec.punct": "Punteggiatura", "sec.symbols": "Simboli",
               "trial": "Riga di prova", "trial.note": "nome e cognome, alla sua grandezza abituale, senza guide", "free": "Una frase a sua scelta, come le viene:",
               "foot": "Stampi al 100% (senza «adatta alla pagina») · scansioni ad almeno 300 dpi · o compili questo PDF con uno stilo su un tablet.",
               "foot2": "Qui mFONTS impara le sue legature, lo spazio tra le parole e il suo ritmo."],
    ]
}
