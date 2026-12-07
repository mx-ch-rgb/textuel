# Révéler la destination d'un lien

Un lien n'est jamais ouvert automatiquement. « Révéler la destination » (⌘K, ou le bouton à côté
d'un lien) affiche où il mène sans charger la page.

## Analyse locale (sans réseau)

`LinkAnalyzer` signale :

- raccourcisseurs connus (bit.ly, t.co, tinyurl…) ;
- paramètres de suivi (`utm_*`, `fbclid`, `gclid`, `mc_eid`…), retirés dans l'URL nettoyée ;
- domaines punycode / homographes ;
- identifiants dans l'URL (`https://banque.fr@evil.example`) ;
- ancres trompeuses (texte affiché ≠ domaine réel) ;
- liens `http://` non chiffrés.

## Résolution des redirections (`LinkResolver`)

Seulement à la demande de l'utilisateur :

- requête `HEAD`. Si le serveur la refuse (400, 403, 405, 501), `GET` avec `Range: bytes=0-0`,
  annulé dès réception des en-têtes. **Le corps de la page n'est jamais téléchargé** ;
- les redirections ne sont jamais suivies par le système : chaque saut est examiné (`Location`,
  `Refresh`) avant le suivant ;
- arrêt après 5 redirections, sur une boucle, à l'expiration du délai, ou sur un domaine bloqué ;
  un domaine bloqué n'est jamais contacté ;
- adresses locales ou privées (127.0.0.1, 10/8, 192.168/16, `.local`…) refusées ;
- schémas autres que `https`/`http` refusés ;
- session éphémère : pas de cookies, pas de cache.

Le résultat affiche la chaîne complète des sauts, la destination finale, la version nettoyée des
paramètres de suivi et les avertissements.

## Actions

- **Copier** la destination nettoyée ou d'origine.
- **Ouvrir** dans le navigateur, seulement après une confirmation qui affiche le domaine.
- **Bloquer le domaine** : ajouté à la liste de blocage (réglages), sous-domaines compris.
- **Vérifier la réputation** : désactivé par défaut (Réglages › Sécurité). Une fois activé, Textuel
  télécharge la liste publique Phishing.Database (licence MIT, domaines d'hameçonnage actifs) au plus
  une fois par jour, puis compare **localement** le domaine du lien et de chaque redirection révélée.
  Aucune URL ni aucun domaine consulté n'est envoyé : l'hébergeur de la liste (GitHub) voit seulement
  l'adresse IP qui la télécharge. Les entrées qui désignent un service partagé entier (raccourcisseurs,
  hébergeurs comme `bit.ly` ou `sites.google.com`) sont ignorées : pour ces liens, il faut résoudre les
  redirections puis vérifier la destination. Une absence de la liste ne garantit pas qu'un site est sûr.

## Limites

- Une redirection faite en JavaScript ou par une page intermédiaire ne peut pas être révélée sans
  charger la page. Textuel ne la charge pas : la destination affichée est alors la dernière connue.
- La résolution contacte les serveurs de la chaîne. Ceux-ci peuvent savoir qu'une requête a eu lieu
  (adresse IP, heure). C'est pourquoi elle n'est jamais automatique.
