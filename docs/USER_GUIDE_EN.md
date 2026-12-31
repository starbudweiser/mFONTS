# mFONTS: user guide

Version 1.18.1. macOS 14 or later, Apple Silicon and Intel. DESKTOP MAC TOOLKIT.

mFONTS is a font manager: libraries, collections, activation, identifying a font in an image, finding free fonts and making a font from your handwriting.

## The window

![The library with a collection open](img/library-en.png)

On the left: all fonts, favorites, recent, duplicates, libraries, smart lists (active, auto-activated, inactive), workshop, collections and tags. "Font health" sits at the bottom. Along the top: back and forward, preview size (50 to 200%), preview text (Document, Alphabet, Pangram, Font name, Custom text), search, filters, grid or list, sort, info, identify, find, settings, "Import…" and "Add fonts".

Filters cover status, style (serif, sans serif, script, monospace, display, symbols, other), language, favorites and italics. "Save…" turns the result into a collection.

## Adding fonts

- "Add fonts", or drag files (OTF, TTF, TTC, OTC), folders or ZIP archives onto the window.
- Fonts go into the library on screen, otherwise into "Added".
- Each font is copied into its library folder. The original file does not move.
- "Import…" brings in Right Fonts libraries, with collections, tags, favorites, active fonts and preferences as you choose. Right Fonts is never modified.
- A font whose file has disappeared is deactivated and marked as missing. Adding the same file again repairs it.

## Organizing

![The inspector for a family](img/inspector-en.png)

- A library is a folder of files, and a font lives in only one. A collection or a tag can gather fonts from several libraries.
- A family's context menu: activate, favorite, collection, library, tag, show in Finder, delete.
- "Delete" removes the font from mFONTS and moves its library copy to the Trash. The original stays.
- A library's context menu: activate, export as ZIP, show the folder, rename, delete. Deleting a library erases no file: its fonts move to "Added".

## Activating

- Click the dot at the top of a card, double-click the card, or use the switches in the inspector.
- Activation survives logout unless you turn off "Persistent activation".
- A duplicate of an essential macOS font (Arial, Helvetica, Verdana and others) is blocked until you confirm.

### On demand

- File > "Open Document via mFONTS…" (⌘O) activates the fonts the document asks for, then opens it.
- Settings > On demand: watches documents open in Pages, Keynote, Numbers, Word, PowerPoint, Excel, Illustrator, After Effects, Premiere Pro, DaVinci Resolve and Sketch. mFONTS only needs access to the apps you tick. On macOS 27.3 or later: System Settings > Privacy & Security > System & App Protection Override, + button, mFONTS, "Choose Apps", then those apps. Earlier: System Settings > Privacy & Security > Accessibility.
- Photoshop and InDesign: install the mFONTS extension from the same screen and keep mFONTS running.
- These activations last until the end of the session.

## Identifying a font (⇧⌘I)

![Identifying a font](img/identify-en.png)

Drop an image or a PDF, paste, choose a file or capture part of the screen. mFONTS reads the text and ranks close fonts from your libraries, the system fonts and Google Fonts. You can correct the text and the letters, and correction memory keeps your fixes. Arrows browse, Space shows the original, Return activates.

The AI opinion is optional. It sends the text area to Claude (Claude Code or an API key), Gemini (free key) or Ollama, which stays on the Mac. When nothing is close, mFONTS can search the web with Claude Code.

## Finding fonts (⇧⌘F)

![Searching free fonts](img/find-en.png)

Search covers Google Fonts, Fontsource and Fontshare (Font Squirrel is off by default). "Install" downloads the font, files it under "Downloaded" and activates it. The Browser tab opens other portals, and passwords go into the macOS Keychain. Check the license before you use a font.

## Creating a font

![The workshop](img/atelier-en.png)

1. Import: a three-page PDF sheet to fill in with a pen and scan, the mPLUME app (Wi-Fi or Bluetooth, paired with a 4-digit code), or writing on screen with a stylus or the trackpad.
2. Check: go through the letters. "To check" shows the empty boxes.
3. Generate: alternates, built accented letters, kerning, joins, evened-out size. "Generate and install" files the font under "My handwriting". "Export…" writes TTF, OTF or WOFF2 files.

"My signature" produces a PNG with no background, a PDF or a TTF font. "Join a font" connects the letters of a font made with mPLUME or mFONTS and keeps the original.

## Font health

![Sample report built from demo data](img/health-en.png)

When Mail or Safari show [?] marks, run "Scan", which changes nothing. "Repair…" asks first, then deactivates missing or duplicate fonts, clears orphaned deactivations, rebuilds the cache, restarts fontd and, if you choose, Mail. It deletes no font file and needs no password.

## Settings (⌘,)

- General: persistent activation, Dock and/or menu bar, launch at login.
- On demand: apps, Adobe extensions, notification.
- Sources: catalogs, activate after install, portals, accounts and sessions.
- Display: preview text and size.
- Updates: daily check on GitHub.

⌥⌘M minimizes mFONTS to the menu bar.

## Data, license, support

Libraries and catalog: `~/Library/Application Support/mFONTS`. MIT license, no warranty. Fonts remain subject to their own licenses. You can support the project (optional) on [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
