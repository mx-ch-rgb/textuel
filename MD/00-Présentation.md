# Textuel — client e-mail macOS texte pur

Application macOS native de messagerie en texte brut uniquement.

## Produit  
- Nom : Textuel  
- Plateforme : macOS 14+  
- UI : SwiftUI  
- Langage : Swift 5.10+  
- Architecture : MVVM + modules SwiftPM  
- Distribution : DMG signé Developer ID et notarisé

## Règles produit non négociables  
- Aucun HTML rendu.  
- Aucun JavaScript, CSS actif, iframe, image distante, police distante ou ressource réseau pendant la lecture.  
- Aucune pièce jointe à l’envoi.  
- Aucune pièce jointe ouverte à la réception.  
- Les pièces jointes entrantes sont rejetées ou mises en quarantaine chiffrée.  
- Les messages HTML entrants sont convertis en texte brut ou affichés comme source neutralisée.  
- Les liens ne sont jamais ouverts automatiquement.  
- Les liens raccourcis peuvent être résolus localement via « Révéler la destination ».  
- La résolution de liens ne télécharge jamais le contenu de la page cible.  
- Toute ouverture de lien exige une confirmation explicite.  
- Aucun tracking, télémétrie, analyse distante ou envoi de contenu à un service tiers par défaut.

## Protocoles  
- IMAP + SMTP en priorité.  
- JMAP RFC 8620 / RFC 8621 ensuite.  
- Microsoft Graph pour Microsoft 365 ensuite.  
- EWS uniquement si nécessaire.  
- PGP optionnel pour signature, chiffrement et vérification.

## Architecture  
- `TextuelKit` : modèles du domaine.  
- `MailCore` : logique métier, synchronisation, envoi.  
- `ProtocolAdapters` : IMAP/SMTP, JMAP, Graph, EWS.  
- `Crypto` : PGP, empreintes, clés.  
- `Storage` : SQLite chiffré, Keychain, quarantaine.  
- `UI` : SwiftUI.

## Sécurité  
- Keychain pour credentials, tokens OAuth et clés privées.  
- Aucun secret dans les logs, erreurs, tests ou crash reports.  
- TLS strict, validation des certificats obligatoire.  
- Rendu du texte dans NSTextView ou SwiftUI Text, jamais WKWebView.  
- Aucune ressource distante chargée pendant la lecture.

## Commandes  
- Build : xcodebuild -scheme Textuel -destination 'platform=macOS' build  
- Tests : xcodebuild -scheme Textuel -destination 'platform=macOS' test  
- Lint : swiftlint  
- Format : swiftformat .  
- DMG : scripts/build-dmg.sh

## Conventions  
- Un adaptateur par protocole, derrière MailTransport et MailStore.  
- Aucune dépendance de protocole dans le domaine.  
- Tests obligatoires pour chaque règle de sécurité.  
- Messages d’erreur en français.  
- Ne jamais prétendre à une protection absolue contre la copie ou la photographie d’écran.