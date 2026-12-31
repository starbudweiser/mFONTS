# mFONTS : guide utilisateur

Version 1.18.1. macOS 14 ou plus récent, Apple Silicon et Intel. DESKTOP MAC TOOLKIT.

mFONTS est un gestionnaire de polices : bibliothèques, collections, activation, identification d'une police sur une image, recherche de polices gratuites et création d'une police à partir de votre écriture.

## La fenêtre

![La bibliothèque avec une collection ouverte](img/library-fr.png)

À gauche : toutes les polices, favoris, récentes, doublons, bibliothèques, listes intelligentes (actives, auto-activées, désactivées), atelier, collections et étiquettes. En bas, « Santé des polices ». En haut : précédent et suivant, taille d'aperçu (50 à 200 %), texte d'aperçu (Document, Alphabet, Pangramme, Nom de la police, Texte libre), recherche, filtres, grille ou liste, tri, informations, identifier, trouver, réglages, « Importer… » et « Ajouter des polices ».

Les filtres portent sur le statut, le style (serif, sans serif, script, chasse fixe, titrage, symboles, autres), la langue, les favoris et les italiques. « Enregistrer… » transforme le résultat en collection.

## Ajouter des polices

- « Ajouter des polices », ou glissez des fichiers (OTF, TTF, TTC, OTC), des dossiers ou des archives ZIP dans la fenêtre.
- Les polices vont dans la bibliothèque affichée, sinon dans « Ajoutées ».
- Chaque police est copiée dans le dossier de sa bibliothèque. Le fichier d'origine ne bouge pas.
- « Importer… » reprend des bibliothèques Right Fonts, avec au choix les collections, étiquettes, favoris, polices actives et préférences. Right Fonts n'est jamais modifié.
- Une police dont le fichier a disparu est désactivée et marquée introuvable. Ajouter de nouveau le même fichier la répare.

## Organiser

![L'inspecteur d'une famille](img/inspector-fr.png)

- Une bibliothèque est un dossier de fichiers ; une police n'est que dans une seule. Une collection ou une étiquette peut réunir des polices de plusieurs bibliothèques.
- Menu contextuel d'une famille : activer, favori, collection, bibliothèque, étiquette, afficher dans le Finder, supprimer.
- « Supprimer » retire la police de mFONTS et met sa copie de bibliothèque à la Corbeille. L'original reste.
- Menu contextuel d'une bibliothèque : activer, exporter en ZIP, afficher le dossier, renommer, supprimer. Supprimer une bibliothèque n'efface aucun fichier : ses polices passent dans « Ajoutées ».

## Activer

- Cliquez sur le point en haut d'une carte, double-cliquez sur la carte, ou utilisez les interrupteurs de l'inspecteur.
- L'activation reste après la fermeture de session, sauf si vous décochez « Activation persistante ».
- Un doublon d'une police essentielle de macOS (Arial, Helvetica, Verdana…) est bloqué tant que vous ne confirmez pas.

### À la demande

- Fichier > « Ouvrir un document via mFONTS… » (⌘O) active les polices demandées puis ouvre le document.
- Réglages > À la demande : surveillance des documents ouverts dans Pages, Keynote, Numbers, Word, PowerPoint, Excel, Illustrator, After Effects, Premiere Pro, DaVinci Resolve et Sketch. mFONTS n'a besoin d'accéder qu'aux applis cochées. Avec macOS 27.3 ou plus récent : Réglages Système > Confidentialité et sécurité > Ignorer les protections du système et des apps, bouton +, mFONTS, « Choisir des apps », puis ces applis. Avant : Réglages Système > Confidentialité et sécurité > Accessibilité.
- Photoshop et InDesign : installez l'extension mFONTS depuis le même écran et gardez mFONTS lancé.
- Ces activations durent jusqu'à la fin de la session.

## Identifier une police (⇧⌘I)

![Identification d'une police](img/identify-fr.png)

Déposez une image ou un PDF, collez, choisissez un fichier ou capturez une zone de l'écran. mFONTS lit le texte et classe les polices proches, parmi vos bibliothèques, les polices du système et Google Fonts. Le texte lu et les lettres se corrigent, et la mémoire de corrections s'en souvient. Flèches pour parcourir, Espace pour voir l'original, Entrée pour activer.

L'avis de l'IA est facultatif. Il envoie la zone de texte à Claude (Claude Code ou clé API), à Gemini (clé gratuite) ou à Ollama, qui reste sur le Mac. Si rien ne ressemble, mFONTS peut chercher sur le web avec Claude Code.

## Trouver des polices (⇧⌘F)

![Recherche de polices gratuites](img/find-fr.png)

La recherche couvre Google Fonts, Fontsource et Fontshare (Font Squirrel est désactivé par défaut). « Installer » télécharge la police, la range dans « Téléchargées » et l'active. L'onglet Navigateur ouvre d'autres portails ; les mots de passe vont dans le Trousseau macOS. Vérifiez la licence avant d'utiliser une police.

## Créer une typo

![L'atelier](img/atelier-fr.png)

1. Importer : feuille PDF de trois pages à remplir au stylo puis à scanner, appli mPLUME (Wi-Fi ou Bluetooth, jumelage par code à 4 chiffres), ou écriture à l'écran au stylet ou au trackpad.
2. Vérifier : parcourez les lettres ; « À revoir » montre les cases vides.
3. Générer : variantes, accents construits, crénage, liaisons, taille harmonisée. « Générer et installer » range la police dans « Mes écritures » ; « Exporter… » écrit des fichiers TTF, OTF ou WOFF2.

« Ma signature » produit un PNG sans fond, un PDF ou une police TTF. « Lier une police » relie les lettres d'une police faite avec mPLUME ou mFONTS, en conservant l'original.

## Santé des polices

![Diagnostic avec des données de démonstration](img/health-fr.png)

Quand Mail ou Safari affichent des [?], lancez « Analyser », qui ne modifie rien. « Réparer… » demande confirmation, puis désactive les polices disparues ou en double, nettoie les désactivations orphelines, reconstruit le cache, redémarre fontd et, au choix, Mail. La réparation ne supprime aucun fichier de police et ne demande pas de mot de passe.

## Réglages (⌘,)

- Général : activation persistante, Dock et/ou barre de menus, lancement à l'ouverture de session.
- À la demande : applications, extensions Adobe, notification.
- Sources : catalogues, activation après installation, portails, comptes et sessions.
- Affichage : texte et taille des aperçus.
- Mises à jour : recherche quotidienne sur GitHub.

⌥⌘M réduit mFONTS dans la barre de menus.

## Données, licence, soutien

Bibliothèques et catalogue : `~/Library/Application Support/mFONTS`. Licence MIT, sans garantie. Les polices restent soumises à leurs licences. Projet facultativement soutenable sur [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
