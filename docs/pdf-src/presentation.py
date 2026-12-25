"""mFONTS, document « Présentation » (FR | EN)."""
from socle_pdf import *

d = Doc("presentation", ("Présentation", "Overview"), "cover-presentation.jpg")
d.cover(("Un gestionnaire de polices pour macOS : bibliothèques, activation, identification d'une police sur une image et création de la vôtre.",
         "A font manager for macOS: libraries, activation, identifying a font in an image and making your own."))
d.toc(art="cover-guide.jpg")

S = ("Présentation", "Overview")
d.opener("1", ("Pourquoi mFONTS", "Why mFONTS"),
         ("Des milliers de fichiers de polices s'empilent dans des dossiers, et il faut se souvenir lequel contient quoi. mFONTS les range, les montre avec votre texte et les active quand vous en avez besoin.",
          "Thousands of font files pile up in folders, and you have to remember which one holds what. mFONTS files them, shows them with your own text and turns them on when you need them."),
         "start.jpg", S)

d.add(title(("La fenêtre", "The window"), ("Vos polices en un coup d'œil", "Your fonts at a glance")) +
      shot("library", ("Une collection ouverte : un aperçu par famille, et à gauche les bibliothèques, les listes et les collections.",
                       "An open collection: one preview per family, with libraries, lists and collections on the left.")) +
      bullets([("Grille ou liste, taille d'aperçu de 50 à 200 %.", "Grid or list, preview size from 50 to 200%."),
               ("Filtres par statut, style (serif, sans, script, chasse fixe…), langue, favoris et italiques.", "Filters by status, style (serif, sans, script, monospace and so on), language, favorites and italics."),
               ("Import des bibliothèques, collections, étiquettes et favoris de Right Fonts.", "Import of Right Fonts libraries, collections, tags and favorites.")]), S)

d.add(title(("Activation", "Activation"), ("Seulement ce qu'il faut", "Only what you need")) +
      shot("inspector", ("L'inspecteur : chaque style s'active avec son interrupteur.", "The inspector: each style has its own switch.")) +
      text("Un clic sur le point d'une carte active toute la famille. mFONTS peut aussi activer les polices que demande un document, jusqu'à la fin de la session.",
           "One click on the dot of a card turns on the whole family. mFONTS can also activate the fonts a document asks for, until the end of the session."), S)

d.opener("2", ("Identifier et trouver", "Identify and find"),
         ("Vous avez une image et vous voulez savoir quelle police elle utilise. Ou vous cherchez une police gratuite.",
          "You have an image and want to know which font it uses. Or you are looking for a free one."),
         "identify.jpg", S, right=True)

d.add(title(("Identifier", "Identify"), ("Une police sur une image", "A font from an image")) +
      shot("identify", ("mFONTS lit le texte de l'image et classe les polices proches par ressemblance.", "mFONTS reads the text in the image and ranks close fonts by similarity.")) +
      text("La comparaison se fait sur le Mac, avec vos polices, celles du système et Google Fonts. L'avis d'une IA est en option.",
           "The comparison runs on your Mac, against your fonts, the system fonts and Google Fonts. An AI opinion is optional."), S)

d.add(title(("Trouver", "Find"), ("Des polices gratuites", "Free fonts")) +
      shot("find", ("La recherche réunit Google Fonts, Fontsource et Fontshare.", "Search brings together Google Fonts, Fontsource and Fontshare.")) +
      text("Un clic télécharge, range dans la bibliothèque « Téléchargées » et active. Un navigateur intégré donne accès aux autres portails. Lisez la licence de chaque police avant de vous en servir.",
           "One click downloads the font, files it in the Downloaded library and activates it. A built-in browser reaches the other portals. Read each font's license before you use it."), S)

d.opener("3", ("Créer et réparer", "Create and repair"),
         ("Votre écriture peut devenir une police. Et quand Mail affiche des [?], mFONTS cherche la cause.",
          "Your handwriting can become a font. And when Mail shows [?] marks, mFONTS looks for the cause."),
         "create.jpg", S)

d.add(title(("Atelier", "Workshop"), ("Votre écriture en police", "Your handwriting as a font")) +
      shot("atelier", ("Trois façons d'écrire : sur papier, sur tablette avec mPLUME, ou à l'écran au stylet.", "Three ways to write: on paper, on a tablet with mPLUME, or on screen with a stylus.")) +
      text("mFONTS calcule l'espacement, les liaisons, le crénage et des variantes, puis exporte en TTF, OTF et WOFF2.",
           "mFONTS works out spacing, joins, kerning and alternates, then exports TTF, OTF and WOFF2."), S)

d.add(title(("Santé des polices", "Font health"), ("Pourquoi des [?]", "Why the [?] marks")) +
      shot("health", ("Exemple de diagnostic : doublons de polices macOS, fichiers disparus, apps à relancer.", "Sample report: duplicates of macOS fonts, missing files, apps to relaunch.")) +
      text("L'analyse ne modifie rien. La réparation demande votre confirmation et ne supprime aucun fichier de police.",
           "Scanning changes nothing. Repairing asks for your confirmation and deletes no font file."), S)

B = ("En bref", "At a glance")
d.chapter("4", B)
d.add(title(B, ("Fiche technique", "Facts and limits")) +
      table((["Sujet", "Détail"], ["Topic", "Detail"]),
            [(["Version", "1.18.1, licence MIT"], ["Version", "1.18.1, MIT license"]),
             (["Système", "macOS 14 ou plus, Apple Silicon et Intel"], ["System", "macOS 14 or later, Apple Silicon and Intel"]),
             (["Langues", "français, anglais, espagnol, italien"], ["Languages", "French, English, Spanish, Italian"]),
             (["Formats lus", "OTF, TTF, TTC, OTC et archives ZIP"], ["Formats read", "OTF, TTF, TTC, OTC and ZIP archives"]),
             (["Formats créés", "TTF, OTF, WOFF2 ; signature en PNG, PDF ou TTF"], ["Formats created", "TTF, OTF, WOFF2; signature as PNG, PDF or TTF"])]) +
      h3(("À savoir", "Good to know")) +
      bullets([("Une police ajoutée est copiée dans le dossier de sa bibliothèque ; votre fichier d'origine reste en place.", "A font you add is copied into its library folder; your original file stays where it is."),
               ("Internet sert aux polices gratuites, aux mises à jour et, si vous l'activez, à l'avis d'une IA.", "The internet is used for free fonts, for updates and, if you turn it on, for the AI opinion."),
               ("Inspiré de Right Fonts, sans lien avec lui.", "Inspired by Right Fonts, not affiliated with it.")]), B)

L = ("Licence et soutien", "License and support")
d.chapter("5", L)
d.add(title(L, ("Libre et gratuit", "Free and open source")) +
      identity("mFONTS fait partie du DESKTOP MAC TOOLKIT.", "mFONTS is part of the DESKTOP MAC TOOLKIT.") +
      text("mFONTS est publié sous <b>licence MIT</b>, en l'état et sans garantie. Le code source est sur <b>github.com/starbudweiser/mFONTS</b>. Les polices restent soumises à leurs licences.",
           "mFONTS is released under the <b>MIT license</b>, as is and without warranty. The source code is at <b>github.com/starbudweiser/mFONTS</b>. Fonts remain subject to their own licenses.", tags=True) +
      note(("<b>♥ Soutenir le projet</b> : facultatif, aucune fonction n'est bloquée. Le lien est dans la fenêtre « À propos » : github.com/sponsors/starbudweiser.",
            "<b>♥ Support the project</b>: optional, no feature is locked. The link is in the About window: github.com/sponsors/starbudweiser.")) +
      stats([("4", ("langues", "languages")), ("3", ("formats de police exportés", "exported font formats")), ("1.18.1", ("version décrite ici", "version described here"))]), L)
