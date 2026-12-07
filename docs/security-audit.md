# Audit de sécurité (jalon 10)

État : décembre 2026, version 1.0.0. Audit mené sur l'ensemble du code des modules et de l'application.

## Points vérifiés

| Exigence | Résultat | Où / preuve |
|---|---|---|
| Identifiants et clés dans le trousseau | Conforme | `KeychainSecretStore` ; `testAddAccountStoresSecretOnlyInSecretStoreAndSyncs`, `testFailedVerificationDoesNotKeepSecret` |
| Pas de secret dans journaux, erreurs, tests | Conforme après correctif n° 2 | `SecureLog` ; `testRedactsKnownSecrets`, `testListSyncAndNoSecretInLogs`, `testSendPlainTextWithDotStuffingAndNoSecretLogged` ; les tests n'utilisent que des valeurs fictives |
| TLS strict, validation des certificats | Conforme | `TLSByteStream` (TLS 1.2 min., validation système, aucun contournement) ; `SecureHTTP` refuse `http://` (`testRefusesPlainHTTP`) |
| Aucun HTML, JS, CSS, iframe, image distante rendu | Conforme | `testNoHTMLRenderingAPIInSources`, `testMaliciousHTMLIsReducedToText`, `testReaderTextViewNeverCreatesLinks` ; WebKit non lié (`verify.sh`) |
| Aucune pièce jointe ouverte | Conforme | Aucun chemin de code n'ouvre ni n'exporte ; `testAttachmentsQuarantinedOrRejected`, `testDisguisedAttachments`, `testNoAttachmentPossibleEvenInternally` |
| Quarantaine chiffrée | Conforme | `QuarantineStore` (AES-GCM, écrasement avant suppression) ; `testQuarantineIsEncryptedAndDeletable` |
| Liens jamais ouverts automatiquement | Conforme | `requestOpen` → confirmation → `NSWorkspace` ; `testOpeningALinkAlwaysRequiresConfirmation` |
| Résolution sans téléchargement de page | Conforme | `HEAD` puis `GET Range 0-0` annulé ; `testRealProbeNeverFollowsRedirects`, `testMultipleRelativeRedirectsAndGETFallback` |
| Aucun appel réseau pendant la lecture | Conforme | `testSanitizingMakesNoNetworkCall`, `testNoThirdPartyContacted` |
| Injection MIME, hameçonnage | Conforme après correctif n° 1 | `testCommandInjectionRefused`, `testHeaderInjectionRefused`, `testValidationRejectsInjection`, `testDeceptiveAnchorIsFlagged`, `testURLWithUserInfoWarns`, `testInvisibleAndBidiCharactersNeutralized` |
| Liens externes bloqués sans confirmation | Conforme | `testBlockedDomainNeverContacted`, `testRefusesLocalAndNonWebTargets` |
| Absence de télémétrie | Conforme | Aucun SDK, aucun point de terminaison d'analyse ; `PrivacyInfo.xcprivacy` |
| Mode bunker | Conforme | `testBunkerModeNeverPersistsBodies`, `testBunkerModeKeepsBodiesOffDisk`, `testDataDirectoryIsNeverIndexed` |

## Vulnérabilités et défauts corrigés

1. **Injection de commande IMAP par CR/LF (gravité haute).** La vérification utilisait
   `String.contains("\r")`. En Swift, `"\r\n"` forme un seul graphème : une valeur contenant CRLF
   passait le contrôle. Un nom de dossier ou un terme de recherche piégé pouvait injecter une
   commande IMAP. Le contrôle porte désormais sur les `unicodeScalars`.
   Régression : `testCommandInjectionRefused`.
2. **Jeton OAuth non expurgé dans les journaux (moyenne).** Le motif ne reconnaissait pas la forme
   JSON `"access_token": "…"` (guillemet après la clé). Le motif est corrigé.
   Régression : `testRedactsKnownSecrets`.
3. **Scripts dans `<head>` non comptés (faible).** `<head>` était ignoré en bloc, donc les scripts et
   styles qu'il contenait n'apparaissaient pas dans le rapport de transformation. Le rapport sous-estimait
   le contenu actif. Régression : `testMaliciousHTMLIsReducedToText`.
4. **Texte masqué par une balise non fermée (faible).** Un `<embed>` ou `<object>` sans fermeture
   avalait le reste du document : du texte légitime pouvait disparaître de l'affichage.
   Les éléments vides sont maintenant reconnus. Un élément non fermé, autre que `script` ou `style`,
   ne supprime que sa balise. Les scripts imbriqués dans un SVG ignoré sont comptés.
   Régression : `testMaliciousHTMLIsReducedToText`.
5. **Lectures de base sur le fil principal (robustesse).** Elles sont déplacées hors du fil principal
   pour éviter les gels sur de grosses boîtes.

## Choix de durcissement assumés

- **Pas de STARTTLS** : TLS implicite uniquement (RFC 8314), pour éviter les attaques par retrait de
  STARTTLS. Conséquence : les serveurs qui n'offrent que le port 587 (SMTP iCloud, Outlook.com) ne
  sont pas pris en charge.
- **PGP reporté** : aucune vérification n'est simulée. Les messages signés ou chiffrés sont signalés
  comme tels.
- **Réputation des liens** : optionnelle, désactivée par défaut. Comparaison locale avec une liste publique téléchargée (HTTPS, session éphémère sans cookie) ; aucune URL consultée n'est transmise.
- Pas de restauration de fenêtre en mode bunker. Les données ne sont jamais indexées par Spotlight.

## Risques résiduels

- Capture ou photographie d'écran : aucune protection absolue possible.
- Résolution de liens : les serveurs de la chaîne voient l'adresse IP de l'utilisateur. Un DNS
  dynamique (« rebinding ») pourrait diriger une requête vers le réseau local entre la vérification
  et la connexion. Le refus porte sur le nom et sur les adresses littérales, pas sur l'adresse
  résolue au moment de la connexion.
- Le texte « caché » par CSS (`display:none`) est affiché, car aucun CSS n'est interprété. Un
  hameçonneur peut s'en servir pour faire apparaître du texte inattendu, sans risque d'exécution.
- La sécurité dépend du serveur de courrier pour l'en-tête `Authentication-Results`.

## Checklist de mise en production

- [ ] `make test` : 92 tests verts ; `make test-ui` vert
- [ ] `swift build` sans avertissement ; aucune dépendance tierce ajoutée
- [ ] Aucun secret dans le dépôt : `git grep -iE "password|token|secret"` relu
- [ ] Droits limités à `app-sandbox` et `network.client` (`scripts/verify.sh`)
- [ ] Runtime renforcé, signature Developer ID, notarisation et agrafage (`make dmg`)
- [ ] Identifiants OAuth (Google, Microsoft) enregistrés par l'éditeur et testés, ou laissés vides
- [ ] `PrivacyInfo.xcprivacy` relu
- [ ] Identifiant de paquet `app.textuel.Textuel` confirmé (changer d'identifiant change le conteneur et le trousseau)
- [ ] Test manuel : message HTML hostile, pièce jointe déguisée, lien raccourci, mode bunker
