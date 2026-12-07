#!/bin/bash
# Notarise un DMG (ou un .zip) puis agrafe le ticket.
# Identifiants, dans cet ordre de préférence :
#   NOTARY_KEYCHAIN_PROFILE   profil créé une fois avec
#                             xcrun notarytool store-credentials <profil> --apple-id … --team-id …
#   APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD   (variables d'environnement)
# Le mot de passe n'est jamais écrit sur disque ni affiché.
source "$(dirname "$0")/lib.sh"

TARGET="${1:-}"
[[ -f "$TARGET" ]] || fail "Usage : scripts/notarize.sh chemin/vers/Textuel.dmg"

if [[ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
  AUTH=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
else
  : "${APPLE_ID:?APPLE_ID manquant (ou définir NOTARY_KEYCHAIN_PROFILE)}"
  : "${APPLE_APP_SPECIFIC_PASSWORD:?APPLE_APP_SPECIFIC_PASSWORD manquant}"
  TEAM="$(team_id)"; [[ -n "$TEAM" ]] || fail "APPLE_TEAM_ID manquant"
  AUTH=(--apple-id "$APPLE_ID" --team-id "$TEAM" --password "$APPLE_APP_SPECIFIC_PASSWORD")
fi

info "Envoi à Apple pour notarisation (peut prendre quelques minutes)…"
OUT="$(xcrun notarytool submit "$TARGET" "${AUTH[@]}" --wait --output-format json)" || true
ID="$(plutil -extract id raw -o - - <<<"$OUT" 2>/dev/null || true)"
STATUS="$(plutil -extract status raw -o - - <<<"$OUT" 2>/dev/null || true)"
info "Soumission ${ID:-?} : ${STATUS:-inconnu}"

if [[ "$STATUS" != "Accepted" ]]; then
  if [[ -n "$ID" ]]; then
    LOG="$(dirname "$REPORT")/notarization-log.json"
    xcrun notarytool log "$ID" "${AUTH[@]}" "$LOG" || true
    warn "Journal de notarisation : $LOG"
  fi
  report "## Notarisation"; report ""; report "- Soumission ${ID:-?} : **${STATUS:-échec}**"; report ""
  fail "Notarisation refusée (${STATUS:-échec})."
fi

info "Agrafage du ticket"
xcrun stapler staple "$TARGET"
xcrun stapler validate "$TARGET"
report "## Notarisation"
report ""
report "- Soumission : \`$ID\` — Accepted"
report "- Ticket agrafé et validé"
report ""
