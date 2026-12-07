#!/bin/bash
# Fonctions communes aux scripts de publication. Aucun secret ici :
# les identifiants viennent de l'environnement ou du trousseau.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="${BUILD_DIR:-$ROOT/build/release}"
REPORT="${REPORT:-$ROOT/build/release-report.md}"
APP_NAME="Textuel"
SCHEME="Textuel"
PROJECT="$ROOT/Textuel.xcodeproj"

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33m[attention]\033[0m %s\n' "$*" >&2; }
fail()  { printf '\033[1;31m[échec]\033[0m %s\n' "$*" >&2; exit 1; }

report() { mkdir -p "$(dirname "$REPORT")"; printf '%s\n' "$*" >> "$REPORT"; }

# Version lue dans le projet (MARKETING_VERSION / CURRENT_PROJECT_VERSION).
app_version() {
  xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release -showBuildSettings 2>/dev/null \
    | awk -F' = ' '/ MARKETING_VERSION = /{v=$2} / CURRENT_PROJECT_VERSION = /{b=$2} END{print v" ("b")"}'
}

# Équipe déduite de l'identité « Developer ID Application: Nom (TEAMID) » si APPLE_TEAM_ID est absent.
team_id() {
  if [[ -n "${APPLE_TEAM_ID:-}" ]]; then echo "$APPLE_TEAM_ID"; return; fi
  sed -nE 's/.*\(([A-Z0-9]{10})\)$/\1/p' <<<"${DEVELOPER_ID_APPLICATION:-}"
}

require_identity() {
  [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]] || fail "DEVELOPER_ID_APPLICATION n'est pas défini (ex. « Developer ID Application: Nom (ABCDE12345) »). Pour un DMG local non signé : SKIP_SIGN=1."
  security find-identity -v -p codesigning | grep -Fq "$DEVELOPER_ID_APPLICATION" \
    || fail "Identité introuvable dans le trousseau : $DEVELOPER_ID_APPLICATION"
}
