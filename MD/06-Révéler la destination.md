Implémente uniquement le jalon 5 : « Révéler la destination ».

Fonctionnalité :  
- L’utilisateur sélectionne un lien texte.  
- Il clique sur « Révéler la destination ».  
- L’app résout les redirections localement.  
- Elle affiche la chaîne complète des redirections.  
- Elle affiche l’URL finale, le domaine final, le nombre de redirections et les paramètres de suivi détectés.  
- Elle n’ouvre jamais la page et ne télécharge jamais son contenu.  
- Elle n’envoie jamais l’URL à un service tiers par défaut.  
- L’ouverture nécessite une confirmation explicite.

Implémentation :  
- Requête HTTP HEAD ou GET minimal avec AllowRedirects = false.  
- Suivi manuel des redirections, maximum 5.  
- Détection de boucle.  
- Timeout court et annulation.  
- Affichage de chaque étape : URL source, URL cible, code HTTP.  
- Détection des paramètres utm_*, fbclid, gclid.  
- Option « Copier l’URL finale ».  
- Option « Ouvrir après confirmation ».  
- Option « Bloquer ce domaine ».  
- Option « Vérifier la réputation » désactivée par défaut.

Tests :  
- Redirection simple.  
- Redirection multiple.  
- Boucle de redirection.  
- Trop de redirections.  
- Timeout.  
- Domaine bloqué.  
- Aucun téléchargement de page.  
- Aucun appel à un service tiers par défaut.