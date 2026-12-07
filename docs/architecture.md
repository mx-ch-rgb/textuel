# Architecture

Application macOS 14+, SwiftUI, Swift 6 (mode de langage 6 pour les sources), MVVM.
Aucune dépendance tierce. Les frameworks système utilisés sont Foundation, Network, CryptoKit,
Security, AuthenticationServices, AppKit/SwiftUI et la bibliothèque `libsqlite3`.

```
App/ (cible Textuel)            TextuelApp, AppDelegate, Info.plist, droits, icône, PrivacyInfo
Packages/TextuelModules/
  TextuelKit        modèles, protocoles (MailStore, MailTransport, SecretStore), erreurs FR, réglages, journal expurgé
  Crypto            empreintes SHA-256, coffre AES-256-GCM, effacement mémoire, détection PGP, PGPEngine (indisponible)
  Sanitizer         MIME, HTML → texte, analyse de liens, neutralisation, rapport, construction du message sortant
  Storage           SQLite chiffré par colonne, trousseau, quarantaine chiffrée, répertoire de données
  ProtocolAdapters  IMAP, SMTP, JMAP, Microsoft Graph, OAuth2 PKCE, flux TLS, HTTP sécurisé
  MailCore          MailEngine (synchro, ingestion, file d'envoi), LinkResolver, fabrique d'adaptateurs, réseau
  UI                AppModel (@Observable, @MainActor) et vues SwiftUI ; NSTextView inertes
UITests/                        XCUITest (schéma TextuelUITests)
scripts/                        build-dmg.sh, notarize.sh, verify.sh, generate-icon.swift
```

Dépendances : `TextuelKit` ← `Crypto` ← `Sanitizer`, `Storage` ← `ProtocolAdapters` ← `MailCore` ← `UI` ← App.

## Flux de réception

1. `MailEngine.sync` demande au `MailStore` du compte (IMAP, JMAP ou Graph) les changements
   depuis le curseur (`uidvalidity:lastUID`, état JMAP, `deltaLink` Graph).
2. Chaque source brute passe par `MessageSanitizer` (module Sanitizer, sans réseau).
3. En-têtes, rapport, liens et empreinte sont chiffrés puis stockés dans `MailDatabase`.
   Le corps texte est stocké chiffré, sauf en mode bunker : il reste en cache mémoire et sera
   redemandé au serveur (`fetchMessage`) si nécessaire.
4. Les pièces jointes en quarantaine sont chiffrées dans `QuarantineStore` (`.tqz`).
   Elles ne sont jamais ouvertes ni exportées.
5. La source brute n'est pas conservée.

## Flux d'envoi

`ComposerDraft` → validation des adresses → `PlainTextMessageBuilder` (text/plain, QP, injection
refusée) → file d'envoi persistante (outbox chiffrée) → `MailTransport` (SMTP, JMAP
`EmailSubmission`, Graph `sendMail`). Les tentatives suivent un délai exponentiel
(5 s × 2ⁿ, au plus 15 min, 8 essais). Une erreur permanente arrête les tentatives.

## Concurrence

- `MailEngine` est un acteur. Sa base (`database`) est `nonisolated` et protégée par son propre verrou.
- `AppModel` est `@MainActor`. Les lectures de base se font hors du fil principal (`Task.detached`).
- Les connexions réseau sont isolées par adaptateur. Une erreur transitoire provoque une seule reconnexion.

## Stockage

- `~/Library/Containers/app.textuel.Textuel/Data/Library/Application Support/Textuel/`, en 0700.
  Marqueur `.metadata_never_index` (Spotlight). Exclusion de Time Machine en mode bunker.
- SQLite en WAL avec `secure_delete=ON`. Colonnes sensibles chiffrées en AES-256-GCM avec une clé
  aléatoire conservée dans le trousseau (service `app.textuel.secrets`).
- Secrets (mots de passe, jetons OAuth) : trousseau uniquement, jamais dans SQLite ni dans les journaux.

## Interface

`NavigationSplitView` en trois colonnes : comptes et dossiers, liste, lecture ou rédaction.
Le corps des messages est affiché dans un `NSTextView` configuré par `InertTextViewFactory` :
non riche, sans images, sans détection de liens ou de données. Le compositeur
(`PlainOnlyTextView`) n'accepte que le type chaîne.

Le lancement avec `--ui-tests` utilise une base temporaire, des secrets en mémoire et des messages
de démonstration, sans réseau.

## Tests

92 tests de modules (`make test`) et 3 tests XCUITest (`make test-ui`).
Ils couvrent notamment la charge de 10 000 messages, la reprise après redémarrage, la perte réseau,
le changement de compte, la conversion HTML, le rejet des pièces jointes et la résolution des liens.
