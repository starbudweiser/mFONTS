#!/bin/zsh
# Construit « mFONTS.app » (ou « mFONTS dev.app » avec DEV=1 : autre identifiant fr.stephan.mfonts.dev, autres données),
# la signe (certificat local stable) puis (version normale seulement) l'installe dans ~/Applications/Applications Personnelles.
# DEV=1 n'installe jamais. NO_INSTALL=1 : ne pas installer ; NO_OPEN=1 : ne pas lancer.
set -euo pipefail
cd "$(dirname "$0")"
DEST="$HOME/Applications/Applications Personnelles"
if [ -n "${DEV:-}" ]; then NAME="mFONTS dev"; BID="fr.stephan.mfonts.dev"; else NAME="mFONTS"; BID="fr.stephan.mfonts"; fi
APP="$NAME.app"
rm -rf "$APP" build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Universel (Apple Silicon et Intel), macOS 14 ou plus récent.
mkdir -p build
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -parse-as-library -target $arch-apple-macos14 -o "build/mFONTS-$arch" Sources/*.swift
done
lipo -create build/mFONTS-arm64 build/mFONTS-x86_64 -output "$APP/Contents/MacOS/mFONTS"
cp assets/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cp -R Resources/plugins "$APP/Contents/Resources/plugins"
cp Resources/portals.json "$APP/Contents/Resources/portals.json"
mkdir -p "$APP/Contents/Library/LaunchAgents"
cat > "$APP/Contents/Library/LaunchAgents/$BID.agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
 <key>Label</key><string>$BID.agent</string>
 <key>BundleProgram</key><string>Contents/MacOS/mFONTS</string>
 <key>ProgramArguments</key><array><string>Contents/MacOS/mFONTS</string><string>--background</string></array>
 <key>RunAtLoad</key><true/>
 <key>ProcessType</key><string>Interactive</string>
</dict></plist>
EOF
cp Resources/Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $BID" -c "Set :CFBundleName $NAME" -c "Set :CFBundleDisplayName $NAME" "$APP/Contents/Info.plist"
for l in fr en es it; do mkdir -p "$APP/Contents/Resources/$l.lproj"; cp "Resources/$l.lproj/InfoPlist.strings" "$APP/Contents/Resources/$l.lproj/InfoPlist.strings"; done
SIGN="/Volumes/SKYRIM/TOOLS/MAC/_tools/sign_app.sh"
if [ -x "$SIGN" ]; then "$SIGN" "$APP"; else codesign --force --deep -s - "$APP"; fi
# Jamais d'édition de dev dans Applications Personnelles : elle reste dans le dossier du projet.
if [ -n "${DEV:-}" ]; then NO_INSTALL=1; fi
if [ -z "${NO_INSTALL:-}" ]; then
  mkdir -p "$DEST"
  pkill -f "$NAME.app/Contents/MacOS/mFONTS" 2>/dev/null || true
  rm -rf "$DEST/$APP"; cp -R "$APP" "$DEST/$APP"
  echo "Installée : $DEST/$APP"
fi
echo "OK : $APP"
