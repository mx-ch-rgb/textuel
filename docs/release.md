# Publication de Textuel (DMG signé et notarisé)

## Prérequis

- macOS 14 ou plus récent, Xcode avec les outils en ligne de commande, XcodeGen (`brew install xcodegen`) si `project.yml` change.
- Un certificat **Developer ID Application** dans le trousseau de session.
  `DEVELOPER_ID_INSTALLER` n'est **pas** utilisé : il ne sert qu'à signer des paquets `.pkg`.
  Un DMG se signe avec le certificat Developer ID Application.
- Un mot de passe pour app (appleid.apple.com), ou mieux, un profil `notarytool` enregistré dans le trousseau.

## Secrets

Aucun secret n'est stocké dans le dépôt. Deux possibilités :

1. **Profil dans le trousseau (recommandé)** — une seule fois :

   ```bash
   xcrun notarytool store-credentials textuel-notary --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID"
   ```

   `notarytool` demande le mot de passe pour app et l'enregistre dans le trousseau.
   Ensuite : `export NOTARY_KEYCHAIN_PROFILE=textuel-notary`.

2. **Variables d'environnement** pour la session en cours : `APPLE_ID`, `APPLE_TEAM_ID`,
   `APPLE_APP_SPECIFIC_PASSWORD`. Le script ne les écrit jamais sur disque.

Dans les deux cas :

```bash
export DEVELOPER_ID_APPLICATION="Developer ID Application: Nom (ABCDE12345)"
```

`APPLE_TEAM_ID` est déduit de cette identité s'il est absent.

## Construire

```bash
make test        # tests des modules
make dmg         # archive, export Developer ID, DMG signé, notarisation, agrafage, vérifications
```

Étapes de `scripts/build-dmg.sh` :

| # | Étape | Commande |
|---|-------|----------|
| 1 | Nettoyage | `build/release` supprimé |
| 2–3 | Compilation Release + archive | `xcodebuild archive` (configuration Release) |
| 4 | Export Developer ID | `xcodebuild -exportArchive`, méthode `developer-id` |
| 5 | Contrôle de la signature | `codesign --verify --strict`, runtime renforcé exigé, `get-task-allow` refusé |
| 6 | Dossier de distribution | `Textuel.app` + lien vers `/Applications` |
| 7 | DMG | `hdiutil create -format UDZO` |
| 8 | Signature du DMG | `codesign --sign "$DEVELOPER_ID_APPLICATION" --timestamp` |
| 9–10 | Notarisation + agrafage | `scripts/notarize.sh` (`notarytool submit --wait`, `stapler staple`) |
| 11 | Vérifications | `scripts/verify.sh` |
| 12 | Rapport | `build/release-report.md` (version, signature, droits, soumission, SHA-256) |

L'application n'est **pas** re-signée avec `codesign --deep` : Apple le déconseille, car l'option
écrase la signature et les droits des composants imbriqués. L'export `developer-id` signe déjà
l'app avec le runtime renforcé et un horodatage sécurisé.

### Modes partiels

```bash
make dmg-local                     # SKIP_SIGN=1 : signature ad hoc, pas de notarisation
SKIP_NOTARIZE=1 scripts/build-dmg.sh   # signé Developer ID, non notarisé
make notarize DMG=build/release/Textuel-1.0.0.dmg
make verify   DMG=build/release/Textuel-1.0.0.dmg
```

## Vérifications (`scripts/verify.sh`)

- DMG : `codesign --verify`, `spctl --assess --type open --context context:primary-signature`,
  `xcrun stapler validate`. Pour un DMG, `spctl --type execute` ne s'applique pas : ce type ne
  concerne que les applications.
- App montée depuis le DMG : `codesign --verify --strict --deep`, `spctl --assess --type execute`,
  runtime renforcé, bac à sable, seuls les droits `app-sandbox` et `network.client`, aucun
  `get-task-allow`, WebKit non lié.

En mode local (`ALLOW_UNSIGNED=1`), les contrôles de signature et de Gatekeeper sont signalés mais
ne font pas échouer le script.

## En cas de refus de notarisation

`scripts/notarize.sh` télécharge le journal dans `build/notarization-log.json`.

## Checklist avant diffusion

- [ ] `make test` vert, `make test-ui` vert (sur une machine qui autorise l'Accessibilité)
- [ ] `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` incrémentés dans `project.yml`, `make project`
- [ ] `CHANGELOG.md` à jour
- [ ] `make dmg` sans erreur ; `build/release-report.md` relu ; toutes les cases cochées
- [ ] DMG ouvert sur une autre machine : aucun avertissement Gatekeeper
- [ ] SHA-256 publié à côté du DMG
