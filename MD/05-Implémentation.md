Implémente uniquement le jalon 4 : moteur « texte brut absolu ».

Crée un module Sanitizer indépendant de l’UI.

Fonctionnalités :  
- Détection du type MIME.  
- Si text/plain : afficher directement.  
- Si text/html : extraire le texte, sans exécuter HTML, CSS ou JavaScript.  
- Si multipart/alternative : préférer text/plain.  
- Si multipart/mixed avec pièce jointe : conserver le texte, rejeter ou mettre en quarantaine la pièce jointe.  
- Supprimer les balises, scripts, styles, iframes, images distantes et contenus embarqués.  
- Neutraliser les liens : les afficher comme texte, jamais cliquables par défaut.  
- Détecter les URL, y compris les liens raccourcis.  
- Ne jamais charger de ressource distante.  
- Ne jamais ouvrir de lien automatiquement.

UI :  
- Afficher un badge : « HTML converti », « liens neutralisés », « pièce jointe rejetée ».  
- Afficher le nombre de transformations appliquées.  
- Permettre de voir la source MIME neutralisée, sans exécution.

Tests :  
- HTML malveillant : script, iframe, image distante, CSS, onclick.  
- Pièce jointe déguisée.  
- Multipart/alternative.  
- Lien raccourci détecté.  
- Aucun appel réseau pendant la lecture.  
- Aucun contenu HTML rendu.