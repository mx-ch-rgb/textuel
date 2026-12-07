# Journal des modifications

Format inspiré de « Keep a Changelog ». Versions sémantiques.

## [1.0.7] — 2026-12-07

- « Vérifier la réputation des liens » fonctionne (Réglages › Sécurité, désactivé par défaut) : Textuel télécharge la liste publique Phishing.Database (une fois par jour au plus) et compare localement le domaine du lien et de ses redirections. Aucune URL n'est envoyée à un tiers. Les services partagés (raccourcisseurs, hébergeurs) ne sont pas jugés en bloc : Textuel invite à révéler la destination finale.
- Barre latérale : suppression de la mention « Texte brut uniquement », qui chevauchait la liste des dossiers.
- Barre latérale : retrait du filtre « PGP détecté » tant que la vérification et le déchiffrement PGP ne sont pas disponibles. Le badge reste affiché sur les messages concernés.

## [1.0.6] — 2026-12-07

- Gmail : le dossier « Tous les messages » (ainsi que « Important » et « Suivis ») n'est plus relevé en arrière-plan. Ces dossiers virtuels contiennent des copies de messages déjà présents ailleurs : ils dupliquaient le téléchargement et faisaient apparaître chaque message deux fois dans les filtres (Non lus, Favoris…) et la recherche. Ils restent consultables : leur relève se fait à l'ouverture.
- Les copies déjà téléchargées sont exclues des vues globales et de la recherche ; chaque message n'apparaît plus qu'une fois, dans son dossier réel.
- JMAP : les rôles `all`, `important` et `flagged` sont traités de la même façon.

## [1.0.5] — 2026-12-07

- Correction : plantage possible (« pointer being freed was not allocated ») quand deux opérations IMAP utilisaient la même connexion en même temps, par exemple ouvrir un message pendant une relève. Les commandes d'une connexion s'exécutent désormais strictement l'une après l'autre et le tampon de lecture TLS est protégé. Tests de concurrence ajoutés.
- La sélection dans la barre latérale prend l'accent vert sauge au lieu du bleu système.

## [1.0.4] — 2026-12-07

- Ajout de compte : la fenêtre se ferme dès la connexion vérifiée et les dossiers enregistrés. La première relève se poursuit en arrière-plan, boîte de réception d'abord (affichée dès qu'elle est prête), puis envoyés, brouillons et autres dossiers. Auparavant, la fenêtre attendait la relève complète de tous les dossiers, ce qui pouvait durer très longtemps avec Gmail.
- Une relève déjà en cours n'est plus relancée en parallèle (relève périodique, bouton Relever).

## [1.0.3] — 2026-12-07

- Correction : l'application quittait sans message juste après l'authentification OAuth (Google, Microsoft). La fin de session d'authentification est rappelée par macOS hors du fil principal ; le gestionnaire est désormais non isolé et ne reprend la suite qu'une seule fois. Tests de non-régression ajoutés.

## [1.0.2] — 2026-12-03

- Nouvelle interface « Liquid Glass » apaisée (macOS 26+, repli translucide sous macOS 14–15) : fond uni « papier » en clair, ardoise en sombre ; aucun dégradé ; un seul accent vert sauge ; tons minéraux réservés aux signaux (ocre = attention, terre cuite = danger, bleu brume = liens).
- Cartes de verre pour l'en-tête, le corps et les liens ; barre d'actions flottante dans le lecteur ; contrat de lecture épuré ; compositeur en cartes avec Cc/Cci repliables.
- Monogrammes sur teintes unies (aucune photo distante), icônes de barre latérale monochromes.
- Badges de sécurité adaptatifs : libellé long, court ou icône seule selon la place, sans retour à la ligne.
- Taille de fenêtre par défaut 1320 × 820.

## [1.0.1] — 2026-12-03

### Corrigé
- Réglages : deux valeurs saisies coup sur coup (identifiant client puis URI de redirection) pouvaient s'écraser ; les réglages sont désormais appliqués immédiatement et enregistrés dans l'ordre (test de régression ajouté).
- OAuth Google : message d'erreur et avertissement indiquant où renseigner l'identifiant client, avec le mot de passe d'application comme alternative.

### Modifié
- Nouvelle icône d'application.

## [1.0.0] — 2026-12-03

### Ajouté
- Client de courrier macOS 14+ en texte brut absolu : aucun HTML, script, CSS, image ni pièce jointe rendus.
- Comptes IMAP + SMTP (TLS implicite), JMAP (RFC 8620/8621), Microsoft 365 via Graph ; OAuth2 PKCE (Google, Microsoft) et mots de passe d'application.
- Conversion HTML → texte sans moteur de rendu, avec rapport de transformation et contrat de lecture.
- Analyse MIME complète (RFC 2047, 2231, QP, base64, format=flowed) avec limites anti-piège.
- Pièces jointes rejetées ou placées en quarantaine chiffrée, jamais ouvertes ; détection des types déguisés.
- « Révéler la destination » : redirections (5 au plus), boucles, délai, paramètres de suivi, copie, ouverture confirmée, blocage de domaine.
- Neutralisation des caractères bidirectionnels et invisibles ; avertissements d'hameçonnage.
- Rédaction en texte brut uniquement ; file d'envoi persistante avec reprise.
- Stockage SQLite chiffré par colonne (AES-256-GCM), secrets dans le trousseau, aucun index Spotlight.
- Mode bunker : pas d'aperçu, corps jamais écrits sur disque, exclusion des sauvegardes, fenêtre exclue du partage d'écran.
- Détection PGP (signé / chiffré) sans vérification prétendue.
- Raccourcis : ⌘N, ⌘R, ⇧⌘R, ⌘F, ⌘K, ⇧⌘N, ⌥⌘U, ⇧⌘U, ⇧⌘L, ⌘⌫.
- Scripts de publication : DMG signé Developer ID, notarisé, agrafé et vérifié ; Makefile.
- Documentation : architecture, sécurité, audit, texte brut, révélation des liens, publication.

### Sécurité
- Correction d'une injection de commande IMAP par CR/LF (contrôle sur les scalaires Unicode).
- Expurgation des jetons OAuth au format JSON dans les journaux.
- Voir `docs/security-audit.md`.

### Non inclus
- PGP (vérification, déchiffrement, signature) : reporté.
- STARTTLS (ports 587/143) : non pris en charge volontairement.
- Service de réputation des liens ; dossiers enfants Microsoft Graph ; résultats de recherche côté serveur seulement.
