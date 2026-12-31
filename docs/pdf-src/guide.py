"""mFONTS, document « Guide de l'utilisateur » (FR | EN)."""
from socle_pdf import *

d = Doc("guide", ("Guide de l'utilisateur", "User guide"), "cover-guide.jpg")
d.cover(("Installer vos polices dans mFONTS, les organiser, les activer, les identifier et en créer une.",
         "Adding your fonts to mFONTS, organizing, activating, identifying and creating them."))
d.toc()

S = ("Démarrer", "Start")
d.opener("1", ("Prise en main", "Getting started"),
         ("La fenêtre, l'ajout de polices et l'import depuis Right Fonts.", "The window, adding fonts and importing from Right Fonts."),
         "start.jpg", S)

d.add(title(("Fenêtre", "Window"), ("La fenêtre principale", "The main window")) +
      shot_marked("library", [(13, 18), (16.5, 96.8), (43, 9.8), (58.5, 9.8), (45.5, 23)],
                  [("Barre latérale : toutes les polices, favoris, récentes, doublons, bibliothèques, listes, atelier et collections.", "Sidebar: all fonts, favorites, recent, duplicates, libraries, lists, workshop and collections."),
                   ("Santé des polices, en bas de la barre latérale.", "Font health, at the bottom of the sidebar."),
                   ("Taille et texte d'aperçu (Document, Alphabet, Pangramme, Nom, Texte libre).", "Preview size and text (Document, Alphabet, Pangram, Name, Custom text)."),
                   ("Recherche, filtres, vue, tri, informations, identifier, trouver, réglages, import et ajout.", "Search, filters, view, sort, info, identify, find, settings, import and add."),
                   ("Une carte par famille : clic pour la sélectionner, double clic pour l'activer ou la désactiver.", "One card per family: click to select it, double-click to turn it on or off.")]), S)

d.add(title(("Ajouter", "Add"), ("Faire entrer ses polices", "Bringing your fonts in")) +
      steps([("Cliquez sur <b>Ajouter des polices</b>, ou glissez des fichiers, des dossiers ou des archives ZIP dans la fenêtre.", "Click <b>Add fonts</b>, or drag files, folders or ZIP archives onto the window."),
             ("Si une bibliothèque est affichée, les polices y vont. Sinon elles vont dans « Ajoutées ».", "If a library is showing, the fonts go there. Otherwise they go to Added."),
             ("Chaque police est copiée dans le dossier de sa bibliothèque. Votre original ne bouge pas.", "Each font is copied into its library folder. Your original does not move.")]) +
      h3(("Depuis Right Fonts", "From Right Fonts")) +
      text("<b>Importer…</b> lit un dossier de bibliothèques Right Fonts. Cochez ce que vous voulez reprendre : collections, étiquettes, favoris, polices actives et préférences. Right Fonts n'est jamais modifié.",
           "<b>Import…</b> reads a folder of Right Fonts libraries. Tick what you want to keep: collections, tags, favorites, active fonts and preferences. Right Fonts is never modified.") +
      note(("Si le fichier d'une police a disparu, elle est désactivée et marquée introuvable. Ajoutez de nouveau le même fichier pour la réparer.",
            "When a font file has disappeared, the font is deactivated and marked as missing. Add the same file again to repair it.")), S)

O = ("Organiser et activer", "Organize and activate")
d.opener("2", O, ("Bibliothèques, collections, étiquettes, favoris et activation.", "Libraries, collections, tags, favorites and activation."), "organize.jpg", O, right=True)

d.add(title(("Inspecteur", "Inspector"), ("Une famille en détail", "A family in detail")) +
      shot("inspector", ("Styles avec leur interrupteur, glyphes, licence, fichier, collections et étiquettes.", "Styles with their switches, glyphs, license, file, collections and tags.")) +
      bullets([("Bouton ⓘ : affiche ou masque l'inspecteur.", "The ⓘ button shows or hides the inspector."),
               ("Le point en haut d'une carte active la famille. Vert plein : tous les styles sont actifs.", "The dot at the top of a card activates the family. Solid green means all styles are on."),
               ("<b>Menu contextuel</b> d'une carte : activer, favori, collection, bibliothèque, étiquette, afficher dans le Finder, supprimer.", "A card's <b>context menu</b>: activate, favorite, collection, library, tag, show in Finder, delete.")]), O)

d.add(title(("Ranger", "File"), ("Bibliothèques et collections", "Libraries and collections")) +
      table((["Objet", "À quoi il sert"], ["Item", "What it is for"]),
            [(["Bibliothèque", "Un dossier de fichiers. Une police est dans une seule bibliothèque."], ["Library", "A folder of files. A font lives in one library."]),
             (["Collection", "Une sélection pour un projet. Une police peut être dans plusieurs."], ["Collection", "A selection for a project. A font can be in several."]),
             (["Étiquette", "Un mot libre pour retrouver des polices."], ["Tag", "A free word to find fonts again."]),
             (["Enregistrer…", "Transforme le résultat des filtres en collection."], ["Save…", "Turns the filtered results into a collection."])]) +
      h3(("Sur une bibliothèque", "On a library")) +
      text("Le menu contextuel l'active, l'exporte en ZIP (polices, favoris, collections, étiquettes), ouvre son dossier, la renomme ou la supprime. Supprimer une bibliothèque n'efface aucun fichier : ses polices passent dans « Ajoutées ».",
           "Its context menu activates it, exports it as a ZIP (fonts, favorites, collections, tags), opens its folder, renames it or deletes it. Deleting a library erases no file: its fonts move to Added.") +
      note(("<b>Supprimer</b> une police la retire de mFONTS et met sa copie de bibliothèque à la Corbeille. Le fichier d'origine reste.",
            "<b>Delete</b> removes a font from mFONTS and moves its library copy to the Trash. The original file stays.")), O)

d.add(title(("Activation", "Activation"), ("Manuelle et à la demande", "Manual and on demand")) +
      text("Une police activée reste active après la fermeture de session, sauf si vous décochez « Activation persistante » dans les Réglages. Un doublon d'une police essentielle de macOS (Arial, Helvetica, Verdana…) est bloqué tant que vous ne confirmez pas.",
           "An activated font stays active after you log out, unless you turn off Persistent activation in Settings. A duplicate of an essential macOS font (Arial, Helvetica, Verdana and so on) is blocked until you confirm.") +
      h3(("À l'ouverture d'un document", "When a document opens")) +
      steps([("Choisissez <b>Fichier &gt; Ouvrir un document via mFONTS…</b> (<kbd>⌘O</kbd>) : les polices demandées sont activées, puis le document s'ouvre.", "Choose <b>File &gt; Open Document via mFONTS…</b> (<kbd>⌘O</kbd>): the fonts it asks for are activated, then the document opens."),
             ("Ou cochez des applications dans <b>Réglages &gt; À la demande</b> : Pages, Keynote, Numbers, Word, PowerPoint, Excel, Illustrator, After Effects, Premiere Pro, DaVinci Resolve, Sketch. macOS demande de donner à mFONTS l'accès à ces applis.", "Or tick apps in <b>Settings &gt; On demand</b>: Pages, Keynote, Numbers, Word, PowerPoint, Excel, Illustrator, After Effects, Premiere Pro, DaVinci Resolve, Sketch. macOS asks you to give mFONTS access to these apps."),
             ("Pour Photoshop et InDesign, installez l'extension mFONTS depuis le même écran et gardez mFONTS lancé.", "For Photoshop and InDesign, install the mFONTS extension from the same screen and keep mFONTS running.")]) +
      note(("Ces activations durent jusqu'à la fin de la session. La liste « Auto-activées » les réunit, avec un bouton pour tout désactiver.",
            "These activations last until the end of the session. The Auto-activated list gathers them, with a button to deactivate everything.")), O)

F = ("Identifier et trouver", "Identify and find")
d.opener("3", F, ("Retrouver une police d'après une image, ou en télécharger une gratuite.", "Finding a font from an image, or downloading a free one."), "identify.jpg", F)

d.add(title(("Identifier", "Identify"), ("Depuis une image", "From an image")) +
      shot("identify", ("Le texte lu se corrige. « Superposé » pose la police sur l'image.", "The text read can be corrected. Overlaid puts the font on top of the image.")) +
      bullets([("<kbd>⇧⌘I</kbd> ouvre le panneau. Déposez une image ou un PDF, collez, choisissez un fichier ou capturez une zone de l'écran.", "<kbd>⇧⌘I</kbd> opens the panel. Drop an image or a PDF, paste, choose a file or capture part of the screen."),
               ("Une ligne de texte d'au moins 20 pixels de haut donne de meilleurs résultats.", "A line of text at least 20 pixels tall gives better results."),
               ("<kbd>↑</kbd><kbd>↓</kbd> parcourt les résultats, <kbd>Espace</kbd> montre l'original, <kbd>Entrée</kbd> active.", "<kbd>↑</kbd><kbd>↓</kbd> browse the results, <kbd>Space</kbd> shows the original, <kbd>Return</kbd> activates.")]), F)

d.add(title(("Identifier", "Identify"), ("Affiner le résultat", "Refining the result")) +
      bullets([("Ouvrez « Lettres lues » pour corriger ou écarter une lettre.", "Open Letters read to fix or exclude a letter."),
               ("Cherchez dans la bibliothèque, le système ou Google Fonts.", "Search the library, the system or Google Fonts."),
               ("« Détail lettre à lettre » compare les formes une à une.", "Letter-by-letter detail compares the shapes one by one."),
               ("La mémoire de corrections retient vos corrections. Vous pouvez l'annuler ou l'effacer.", "Correction memory keeps your fixes. You can undo or erase it.")]) +
      h3(("Avis de l'IA (facultatif)", "AI opinion (optional)")) +
      text("« Demander l'avis de l'IA » envoie la zone de texte à l'IA choisie : Claude (par Claude Code ou une clé API), Gemini (clé gratuite) ou Ollama, qui reste sur le Mac. Si rien ne ressemble, mFONTS peut aussi chercher sur le web avec Claude Code.",
           "Ask the AI sends the text area to the AI you choose: Claude (through Claude Code or an API key), Gemini (free key) or Ollama, which stays on the Mac. When nothing is close, mFONTS can also search the web with Claude Code.") +
      note(("Vous pouvez aussi ouvrir WhatTheFont, WhatFontIs ou Matcherator dans mFONTS : l'image est déjà prête à envoyer.",
            "You can also open WhatTheFont, WhatFontIs or Matcherator inside mFONTS: the image is ready to send.")), F)

d.add(title(("Trouver", "Find"), ("Polices gratuites", "Free fonts")) +
      shot("find", ("Recherche, catégorie et sources. « Installer » télécharge et range la police.", "Search, category and sources. Install downloads the font and files it.")) +
      bullets([("<kbd>⇧⌘F</kbd> ouvre le panneau. Font Squirrel est désactivé par défaut.", "<kbd>⇧⌘F</kbd> opens the panel. Font Squirrel is off by default."),
               ("L'onglet Navigateur ouvre d'autres portails. Un fichier de police téléchargé vous est proposé à l'installation.", "The Browser tab opens other portals. When you download a font file there, mFONTS offers to install it."),
               ("Les mots de passe des portails vont dans le Trousseau macOS, jamais dans mFONTS.", "Portal passwords go into the macOS Keychain, never into mFONTS.")]), F)

A = ("Atelier", "Workshop")
d.opener("4", ("Créer une typo", "Create a font"), ("De votre écriture à un fichier de police.", "From your handwriting to a font file."), "create.jpg", A, right=True)

d.add(title(("Écrire", "Write"), ("Choisir sa méthode", "Picking a method")) +
      shot("atelier", ("« Créer une typo », dans la barre latérale.", "Create a font, in the sidebar.")) +
      bullets([("<b>Papier.</b> Enregistrez le PDF à imprimer (trois pages), remplissez-le au stylo, scannez ou photographiez, puis déposez les pages.", "<b>Paper.</b> Save the printable PDF (three pages), fill it in with a pen, scan or photograph it, then drop the pages."),
               ("<b>Tablette.</b> Avec mPLUME (Android), en Wi-Fi ou Bluetooth, après un jumelage par code à 4 chiffres que vous acceptez sur le Mac.", "<b>Tablet.</b> With mPLUME (Android), over Wi-Fi or Bluetooth, after pairing with a 4-digit code that you accept on the Mac."),
               ("<b>Stylet.</b> À l'écran avec une tablette graphique, un iPad en Sidecar, ou le trackpad.", "<b>Stylus.</b> On screen with a graphics tablet, an iPad in Sidecar, or the trackpad.")]), A)

d.add(title(("Générer", "Generate"), ("Vérifier puis installer", "Check, then install")) +
      steps([("<b>Vérifier.</b> Parcourez vos lettres. « À revoir » montre les cases vides.", "<b>Check.</b> Go through your letters. To check shows the empty boxes."),
             ("<b>Régler.</b> Variantes, lettres accentuées construites, crénage, liaisons, taille harmonisée.", "<b>Adjust.</b> Alternates, built accented letters, kerning, joins, evened-out size."),
             ("<b>Générer et installer</b> range la police dans « Mes écritures ». <b>Exporter…</b> enregistre en TTF, OTF ou WOFF2.", "<b>Generate and install</b> files the font in My handwriting. <b>Export…</b> saves TTF, OTF or WOFF2.")]) +
      h3(("Signature et liaisons", "Signature and joins")) +
      text("<b>Ma signature</b> : signez une fois, ou photographiez votre signature, puis exportez en PNG sans fond, en PDF ou en police TTF. <b>Lier une police</b> : relie les lettres d'une TTF ou OTF déjà faite avec mPLUME ou mFONTS ; le fichier d'origine est conservé.",
           "<b>My signature</b>: sign once, or photograph your signature, then export a PNG with no background, a PDF or a TTF font. <b>Join a font</b> connects the letters of a TTF or OTF made with mPLUME or mFONTS; the original file is kept."), A)

H = ("Santé des polices", "Font health")
d.opener("5", H, ("Les [?] dans Mail ou Safari viennent souvent de polices en double ou supprimées sans avoir été désactivées.",
                  "[?] marks in Mail or Safari often come from duplicate fonts, or fonts removed without being deactivated first."), "health.jpg", H)

d.add(title(("Diagnostic", "Report"), ("Analyser puis réparer", "Scan, then repair")) +
      shot("health", ("Exemple de diagnostic avec des données de démonstration.", "Sample report built from demo data.")) +
      bullets([("<b>Analyser</b> ne modifie rien.", "<b>Scan</b> changes nothing."),
               ("<b>Réparer…</b> demande confirmation : désactivation des polices disparues ou en double, nettoyage des désactivations orphelines, cache des polices, redémarrage de fontd et, au choix, de Mail.", "<b>Repair…</b> asks first: it deactivates missing or duplicate fonts, clears orphaned deactivations, rebuilds the font cache, restarts fontd and, if you choose, Mail."),
               ("La réparation ne supprime aucun fichier de police et ne demande pas de mot de passe. Enregistrez d'abord vos brouillons Mail.", "Repair deletes no font file and needs no password. Save your Mail drafts first.")]), H)

R = ("Réglages", "Settings")
d.chapter("6", ("Réglages et raccourcis", "Settings and shortcuts"))
d.add(title(R, ("Réglages et raccourcis", "Settings and shortcuts")) +
      table((["Onglet", "Contenu"], ["Tab", "Content"]),
            [(["Général", "Activation persistante ; Dock, barre de menus ou les deux ; lancement à l'ouverture de session."], ["General", "Persistent activation; Dock, menu bar or both; launch at login."]),
             (["À la demande", "Applications surveillées, extensions Adobe, notification."], ["On demand", "Watched apps, Adobe extensions, notification."]),
             (["Sources", "Catalogues, activation après installation, portails et comptes."], ["Sources", "Catalogs, activate after install, portals and accounts."]),
             (["Affichage", "Texte et taille des aperçus."], ["Display", "Preview text and size."]),
             (["Mises à jour", "Recherche quotidienne sur GitHub, installation automatique ou manuelle."], ["Updates", "Daily check on GitHub, automatic or manual install."])]) +
      table((["Raccourci", "Action"], ["Shortcut", "Action"]),
            [(["<kbd>⇧⌘F</kbd>", "Trouver des polices"], ["<kbd>⇧⌘F</kbd>", "Find fonts"]),
             (["<kbd>⇧⌘I</kbd>", "Identifier une police"], ["<kbd>⇧⌘I</kbd>", "Identify a font"]),
             (["<kbd>⌘O</kbd>", "Ouvrir un document via mFONTS"], ["<kbd>⌘O</kbd>", "Open a document via mFONTS"]),
             (["<kbd>⌥⌘M</kbd>", "Réduire dans la barre de menus"], ["<kbd>⌥⌘M</kbd>", "Minimize to the menu bar"]),
             (["<kbd>⌘,</kbd>", "Réglages"], ["<kbd>⌘,</kbd>", "Settings"])]), R)

L = ("Licence et soutien", "License and support")
d.chapter("7", L)
d.add(title(L, ("Libre et gratuit", "Free and open source")) +
      identity("mFONTS fait partie du DESKTOP MAC TOOLKIT.", "mFONTS is part of the DESKTOP MAC TOOLKIT.") +
      text("Vos bibliothèques et votre catalogue sont dans <code>~/Library/Application Support/mFONTS</code>. mFONTS est publié sous <b>licence MIT</b>, en l'état et sans garantie : <b>github.com/starbudweiser/mFONTS</b>.",
           "Your libraries and catalog are in <code>~/Library/Application Support/mFONTS</code>. mFONTS is released under the <b>MIT license</b>, as is and without warranty: <b>github.com/starbudweiser/mFONTS</b>.", tags=True) +
      note(("<b>♥ Soutenir le projet</b> : facultatif, aucune fonction n'est bloquée : github.com/sponsors/starbudweiser.",
            "<b>♥ Support the project</b>: optional, no feature is locked: github.com/sponsors/starbudweiser.")), L)
