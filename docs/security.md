# Sécurité de Textuel

## Modèle de menace

Textuel vise un lecteur qui reçoit du courrier potentiellement hostile : hameçonnage, pixels espions,
pièces jointes piégées, HTML exploitant un moteur de rendu, liens trompeurs. Il réduit la surface
d'attaque en n'affichant que du texte et en ne contactant aucun tiers sans action explicite.

Hors périmètre : un Mac déjà compromis, un serveur de courrier malveillant qui modifie le contenu,
la capture ou la photographie de l'écran. Aucune protection absolue n'est revendiquée contre la copie
ou la photographie de l'écran.

## Mesures

| Domaine | Mesure |
|---|---|
| Rendu | Aucun moteur HTML, JS, CSS ; aucune image ; texte inerte. Vérifié par test statique et par `verify.sh` (WebKit non lié). |
| Réseau à la lecture | Aucun. Analyse et affichage hors ligne (test d'interception). |
| Liens | Jamais cliquables ni ouverts automatiquement ; ouverture après confirmation ; résolution sans téléchargement de page ; domaines bloqués jamais contactés. |
| Pièces jointes | Jamais ouvertes. Rejetées ou mises en quarantaine chiffrée ; empreinte SHA-256 ; type réel par octets magiques. Aucune pièce jointe en envoi. |
| Transport | TLS implicite uniquement (IMAPS 993, SMTPS 465, HTTPS), TLS 1.2 minimum, validation système des certificats. Pas de STARTTLS ni de texte clair. |
| Authentification | Mot de passe d'application ou OAuth2 PKCE (session éphémère). Secrets dans le trousseau. |
| Stockage | Colonnes sensibles en AES-256-GCM ; `secure_delete` ; quarantaine chiffrée ; aucun index Spotlight. |
| Journaux | Expurgation (LOGIN, AUTHENTICATE, Authorization, jetons) ; aucun contenu de message journalisé. |
| Injection | CR/LF refusés dans les commandes IMAP/SMTP et les en-têtes sortants ; caractères bidi et invisibles neutralisés. |
| Hameçonnage | Ancres trompeuses, punycode, identifiants dans l’URL, `Authentication-Results` en échec (DMARC, SPF, DKIM), adresse dans le nom affiché ≠ expéditeur réel, `Reply-To` vers un autre domaine. |
| Télémétrie | Aucune. `PrivacyInfo.xcprivacy` déclare zéro suivi et zéro collecte. |
| Bac à sable | `app-sandbox` + `network.client` uniquement ; runtime renforcé. |
| PGP | Détection seulement : « signé, non vérifié » ou « chiffré, non déchiffré ». Aucune vérification n'est prétendue. |

## Mode bunker

- Pas d'aperçu dans la liste.
- Corps jamais écrits sur disque : ils restent en mémoire, sont purgés à l'activation, et sont redemandés au serveur si besoin.
- Données exclues de la sauvegarde Time Machine.
- Pas de restauration de fenêtre.
- Fenêtre exclue du partage d'écran (`sharingType = .none`). Cela gêne certaines captures, sans garantie.

## Signaler une vulnérabilité

Voir `docs/security-audit.md` pour l'état de l'audit et la checklist de mise en production.
