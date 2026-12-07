Implémente uniquement le jalon 9 : audit de sécurité et durcissement.

Fais un audit complet du code, puis corrige les problèmes trouvés.

Vérifie :  
- Keychain pour credentials et clés privées.  
- Absence de secrets dans logs, erreurs, crash reports et tests.  
- TLS strict et validation des certificats.  
- Aucun HTML, JavaScript, CSS actif, iframe ou image distante rendu.  
- Aucune pièce jointe ouverte.  
- Quarantaine chiffrée.  
- Liens jamais ouverts automatiquement.  
- Résolution de liens sans téléchargement de page.  
- Aucun appel réseau pendant la lecture.  
- Protection contre l’injection MIME et le phishing.  
- Blocage des liens externes sans confirmation.  
- Absence de télémétrie.  
- Mode bunker : pas d’aperçu, pas d’indexation, pas de sauvegarde du contenu sensible.

Livre :  
- docs/security-audit.md.  
- Liste des vulnérabilités corrigées.  
- Tests de régression.  
- Checklist de mise en production.