# mFONTS

## About

**mFONTS** is a font manager for macOS: libraries, collections, tags, favorites, activation, live preview, and import of Right Fonts libraries, collections and preferences. Each font you add or import is copied into the folder of its mFONTS library; the original file stays where it is, and Right Fonts is never modified. Inspired by Right Fonts, not affiliated with it.

- Authors: Starbudweiser & Claude Code (Anthropic) — MIT License, © 2026 Starbudweiser.
- Provided as is, without warranty. Part of the **DESKTOP MAC TOOLKIT**.
- In the app: menu **mFONTS ▸ About mFONTS**.

**Font health** (bottom of the sidebar) finds what makes Mail and web pages show `[?]`: duplicates of macOS fonts, font files that are gone, orphaned deactivations, and apps still holding removed fonts. The scan is read-only. A repair runs only after you confirm it, deletes no font file and needs no password. mFONTS also blocks a third-party duplicate of a critical macOS font (Arial, Helvetica, Verdana and others) unless you confirm.

**Create a font** (Workshop in the sidebar) turns your handwriting into a font. Print the three-page sheet or fill it in on a tablet, then drop the scan or photos on mFONTS. The companion Android app mPLUME can also send your strokes over Wi-Fi or Bluetooth, after you pair it with a 4-digit code. mFONTS reads your letters, accents, punctuation and a short text, then works out the spacing, joins, kerning and alternate shapes so repeated letters don't look stamped. It exports TTF, OTF and WOFF2, or installs the font directly. Joined handwriting runs on with an unbroken stroke, and the letters of a font you already made can be joined afterwards. **My signature** turns one signature into a PNG, a PDF or a TTF font.

Requires macOS 14 or later, on Apple Silicon or Intel.

![The mFONTS library with a Posters collection open: live previews of each family, libraries, smart lists and collections in the sidebar.](docs/screenshot.png)

## Build
`./build_app.sh` (install locally) · `DEV=1 ./build_app.sh` (dev edition, bundle id `fr.stephan.mfonts.dev`) · `./test.sh` (core tests). Design: `maquettes/`, architecture: `ARCHITECTURE.md`.

## Support / Soutenir

This app is free. If it is useful to you, you can support the project (optional, no reward expected): [GitHub Sponsors](https://github.com/sponsors/starbudweiser).

Cette appli est gratuite. Si elle vous est utile, vous pouvez soutenir le projet (facultatif, sans contrepartie) : [GitHub Sponsors](https://github.com/sponsors/starbudweiser).
