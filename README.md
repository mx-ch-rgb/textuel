# Textuel

Client de courrier pour macOS qui n'affiche **que du texte** : aucun HTML, script, image distante
ni pièce jointe. Une messagerie de crise, sobre et vérifiable.

## Télécharger

La dernière version signée et notarisée par Apple (DMG) est disponible dans les
[Releases](../../releases). macOS 14 ou plus récent.

## Construire et tester

Prérequis : macOS 14+, Xcode 16 ou plus récent, et [XcodeGen](https://github.com/yonaskolb/XcodeGen)
pour régénérer le projet si `project.yml` change.

```bash
xcodebuild -scheme Textuel -destination 'platform=macOS' build
xcodebuild -scheme Textuel -destination 'platform=macOS' test
```

Ou, via le Makefile : `make build`, `make test`, `make package-test` (SwiftPM seul), `make test-ui`
(XCUITest : exige l'autorisation Accessibilité et prend le contrôle de l'écran).

## Publier

```bash
make dmg-local      # DMG local, signature ad hoc
make dmg            # DMG signé Developer ID, notarisé, agrafé, vérifié
```

Voir [docs/release.md](docs/release.md). Aucun secret n'est stocké dans le dépôt.

## Documentation

- [Architecture](docs/architecture.md)
- [Sécurité](docs/security.md) et [audit](docs/security-audit.md)
- [Texte brut absolu](docs/text-only.md)
- [Révéler la destination d'un lien](docs/link-reveal.md)
- [Publication](docs/release.md)
- [Journal des modifications](CHANGELOG.md)

## Comptes

- IMAP/SMTP en TLS implicite (993/465). Exemples préréglés : Gmail, Fastmail, Infomaniak.
- JMAP (Fastmail, etc.).
- Microsoft 365 via Graph.
- OAuth Google/Microsoft : renseigner l'identifiant client et l'URI de redirection dans
  Réglages › Avancé (vides par défaut).

Textuel ne prétend à aucune protection absolue contre la copie ou la photographie de l'écran.

## Licence

Aucune licence n'est accordée pour l'instant : © 2026, tous droits réservés.
Le code est publié pour consultation ; sa réutilisation, modification ou redistribution
nécessite une autorisation écrite.
