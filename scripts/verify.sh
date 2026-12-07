#!/bin/bash
# Vérifie un DMG publié : signature, Gatekeeper, ticket agrafé, et l'app qu'il contient
# (signature stricte, runtime renforcé, bac à sable, droits, absence de get-task-allow).
#   ALLOW_UNSIGNED=1     signatures en avertissement (DMG local ; implique ALLOW_UNNOTARIZED)
#   ALLOW_UNNOTARIZED=1  ticket absent et refus Gatekeeper (« Unnotarized Developer ID ») en avertissement
source "$(dirname "$0")/lib.sh"

DMG="${1:-}"
[[ -f "$DMG" ]] || DMG="$(ls -t "$BUILD_DIR"/*.dmg 2>/dev/null | head -1 || true)"
[[ -f "$DMG" ]] || fail "Usage : scripts/verify.sh chemin/vers/Textuel.dmg"
ALLOW_UNSIGNED="${ALLOW_UNSIGNED:-0}"
ALLOW_UNNOTARIZED="${ALLOW_UNNOTARIZED:-0}"
[[ "$ALLOW_UNSIGNED" == 1 ]] && ALLOW_UNNOTARIZED=1

RESULTS=()
FAILED=0
check() { # check <libellé> <tolérable:0|1> <commande…>
  local label="$1" tolerable="$2"; shift 2
  if "$@" >/dev/null 2>&1; then
    RESULTS+=("- [x] $label"); info "OK — $label"
  elif [[ "$tolerable" == 1 ]]; then
    RESULTS+=("- [ ] $label (ignoré : build local ou non notarisé)"); warn "$label"
  else
    RESULTS+=("- [ ] $label **ÉCHEC**"); printf '\033[1;31m[échec]\033[0m %s\n' "$label" >&2; FAILED=1
  fi
}

check "DMG : signature valide" "$ALLOW_UNSIGNED" codesign --verify --verbose=2 "$DMG"
# Pour un DMG, Gatekeeper s'évalue avec le type « open » et le contexte primary-signature
# (« --type execute » ne s'applique qu'aux applications).
check "DMG : accepté par Gatekeeper (spctl -t open)" "$ALLOW_UNNOTARIZED" \
  spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
check "DMG : ticket de notarisation agrafé" "$ALLOW_UNNOTARIZED" xcrun stapler validate "$DMG"

MOUNT="$(mktemp -d "${TMPDIR:-/tmp}/textuel-verify.XXXXXX")"
cleanup() { hdiutil detach "$MOUNT" -quiet >/dev/null 2>&1 || true; rmdir "$MOUNT" 2>/dev/null || true; }
trap cleanup EXIT
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" -quiet || fail "Impossible de monter $DMG"
APP="$MOUNT/$APP_NAME.app"
[[ -d "$APP" ]] || fail "$APP_NAME.app absente du DMG"

check "App : signature stricte valide" "$ALLOW_UNSIGNED" codesign --verify --strict --deep --verbose=2 "$APP"
check "App : acceptée par Gatekeeper (spctl -t execute)" "$ALLOW_UNNOTARIZED" spctl --assess --type execute --verbose=2 "$APP"
check "App : runtime renforcé" "$ALLOW_UNSIGNED" bash -c "codesign -dv '$APP' 2>&1 | grep -q 'flags=.*runtime'"
ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null || true)"
check "App : bac à sable activé" 0 grep -q "com.apple.security.app-sandbox" <<<"$ENT"
check "App : aucun droit get-task-allow" "$ALLOW_UNSIGNED" bash -c "! grep -q get-task-allow <<<\"\$0\"" "$ENT"
EXTRA="$(grep -oE 'com\.apple\.security\.[a-z.-]+' <<<"$ENT" | grep -vE '^com\.apple\.security\.(app-sandbox|network\.client)$' || true)"
check "App : seuls les droits app-sandbox et network.client" 0 test -z "$EXTRA"
check "App : aucun WebKit lié" 0 bash -c "! otool -L '$APP/Contents/MacOS/$APP_NAME' | grep -q WebKit"

report "## Vérifications"
report ""
for r in "${RESULTS[@]}"; do report "$r"; done
report ""
[[ "$FAILED" == 0 ]] || fail "Au moins une vérification a échoué."
info "Toutes les vérifications obligatoires sont passées."
