#!/bin/bash
# Construit Textuel.app (Release), l'exporte signée Developer ID, crée et signe le DMG,
# puis le notarise, l'agrafe et le vérifie. Produit build/release-report.md.
#
# Variables :
#   DEVELOPER_ID_APPLICATION   identité de signature (app et DMG)
#   APPLE_TEAM_ID              équipe (déduite de l'identité si absente)
#   APPLE_ID, APPLE_APP_SPECIFIC_PASSWORD  ou  NOTARY_KEYCHAIN_PROFILE  (notarisation)
#   SKIP_SIGN=1        DMG local, signature ad hoc, sans notarisation (tests)
#   SKIP_NOTARIZE=1    signe mais ne notarise pas
#
# DEVELOPER_ID_INSTALLER n'est pas utilisé : il ne sert qu'aux paquets .pkg ;
# un DMG se signe avec le certificat Developer ID Application.
source "$(dirname "$0")/lib.sh"

SKIP_SIGN="${SKIP_SIGN:-0}"
SKIP_NOTARIZE="${SKIP_NOTARIZE:-0}"
[[ "$SKIP_SIGN" == 1 ]] && SKIP_NOTARIZE=1

ARCHIVE="$BUILD_DIR/$APP_NAME.xcarchive"
EXPORT_DIR="$BUILD_DIR/export"
STAGING="$BUILD_DIR/dmg-staging"

[[ "$SKIP_SIGN" == 1 ]] || require_identity
TEAM="$(team_id)"
[[ "$SKIP_SIGN" == 1 || -n "$TEAM" ]] || fail "APPLE_TEAM_ID introuvable."

# 1. Nettoyage
info "1. Nettoyage de $BUILD_DIR"
case "$BUILD_DIR" in "$ROOT"/build/?*) ;; *) fail "BUILD_DIR doit se trouver sous $ROOT/build/" ;; esac
rm -rf -- "$BUILD_DIR"
rm -f -- "$REPORT"
mkdir -p "$BUILD_DIR"
VERSION="$(app_version)"
SHORT_VERSION="${VERSION%% *}"
DMG="$BUILD_DIR/$APP_NAME-$SHORT_VERSION.dmg"

report "# Rapport de publication — $APP_NAME $VERSION"
report ""
report "- Date : $(date -u '+%Y-%m-%d %H:%M:%S UTC')"
report "- Machine : $(sw_vers -productName) $(sw_vers -productVersion), $(xcodebuild -version | head -1)"
report "- Mode : $([[ $SKIP_SIGN == 1 ]] && echo 'local non signé (SKIP_SIGN)' || echo 'Developer ID')$([[ $SKIP_NOTARIZE == 1 && $SKIP_SIGN != 1 ]] && echo ', sans notarisation')"
report ""

# 2–3. Compilation Release et archive (xcodebuild archive compile en Release).
info "2-3. Compilation Release et archive"
SIGN_ARGS=(CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="")
if [[ "$SKIP_SIGN" != 1 ]]; then
  SIGN_ARGS=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$DEVELOPER_ID_APPLICATION" DEVELOPMENT_TEAM="$TEAM"
             OTHER_CODE_SIGN_FLAGS="--timestamp")
fi
xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
  -destination 'generic/platform=macOS' -archivePath "$ARCHIVE" \
  "${SIGN_ARGS[@]}" archive | tail -n 3

# 4. Export Developer ID (ou copie directe de l'app en mode local).
info "4. Export de l'application"
mkdir -p "$EXPORT_DIR"
if [[ "$SKIP_SIGN" == 1 ]]; then
  ditto "$ARCHIVE/Products/Applications/$APP_NAME.app" "$EXPORT_DIR/$APP_NAME.app"
else
  OPTIONS="$BUILD_DIR/ExportOptions.plist"
  cat > "$OPTIONS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$TEAM</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$EXPORT_DIR" -exportOptionsPlist "$OPTIONS" | tail -n 2
fi
APP="$EXPORT_DIR/$APP_NAME.app"
[[ -d "$APP" ]] || fail "Application exportée introuvable : $APP"

# 5. Signature. L'export Developer ID signe déjà l'app avec le runtime renforcé et un horodatage.
#    On ne re-signe PAS avec « codesign --deep » (déconseillé par Apple : il écrase les
#    droits des composants imbriqués). On vérifie la signature et les options à la place.
info "5. Vérification de la signature de l'application"
codesign --verify --strict --deep --verbose=2 "$APP"
FLAGS="$(codesign -dv "$APP" 2>&1 | sed -nE 's/.*flags=0x[0-9a-f]+\(([^)]*)\).*/\1/p')"
if [[ "$SKIP_SIGN" != 1 ]]; then
  [[ "$FLAGS" == *runtime* ]] || fail "Runtime renforcé absent (flags : $FLAGS)"
fi
ENTITLEMENTS="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null || true)"
grep -q "get-task-allow" <<<"$ENTITLEMENTS" && [[ "$SKIP_SIGN" != 1 ]] && fail "Le droit get-task-allow est présent : build de débogage ?"
report "## Application"
report ""
report "- Signature : $([[ $SKIP_SIGN == 1 ]] && echo 'ad hoc' || echo "$DEVELOPER_ID_APPLICATION")"
report "- Options : ${FLAGS:-aucune}"
report "- Droits : $(grep -oE 'com\.apple\.security\.[a-z.-]+' <<<"$ENTITLEMENTS" | tr '\n' ' ')"
report ""

# 6. Dossier de distribution
info "6. Dossier de distribution"
mkdir -p "$STAGING"
ditto "$APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"

# 7. DMG (hdiutil, compressé, lecture seule)
info "7. Création du DMG"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" >/dev/null

# 8. Signature du DMG
if [[ "$SKIP_SIGN" != 1 ]]; then
  info "8. Signature du DMG"
  codesign --sign "$DEVELOPER_ID_APPLICATION" --timestamp "$DMG"
  codesign --verify --verbose=2 "$DMG"
fi

# 9–10. Notarisation et agrafage
if [[ "$SKIP_NOTARIZE" != 1 ]]; then
  info "9-10. Notarisation et agrafage"
  "$ROOT/scripts/notarize.sh" "$DMG"
else
  report "## Notarisation"; report ""; report "- Non effectuée (SKIP_NOTARIZE / SKIP_SIGN)."; report ""
fi

# 11. Vérifications finales
info "11. Vérifications"
ALLOW_UNSIGNED="$SKIP_SIGN" ALLOW_UNNOTARIZED="$SKIP_NOTARIZE" "$ROOT/scripts/verify.sh" "$DMG"

# 12. Rapport
report "## DMG"
report ""
report "- Fichier : \`${DMG#$ROOT/}\`"
report "- Taille : $(du -h "$DMG" | cut -f1)"
report "- SHA-256 : \`$(shasum -a 256 "$DMG" | cut -d' ' -f1)\`"
info "Terminé : $DMG"
info "Rapport : $REPORT"
