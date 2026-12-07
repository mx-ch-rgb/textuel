Entre en mode Plan. Ne modifie aucun fichier.

Crée le plan complet d’une application macOS native nommée « Textuel ».

Concept :  
Textuel est un client e-mail macOS conçu pour les usages extrêmes, la confidentialité et le plaisir d’une messagerie radicale.  
Il affiche uniquement du texte brut.  
Il ne rend jamais HTML, JavaScript, CSS actif, iframe, image distante ou police distante.  
Il interdit les pièces jointes à l’envoi et bloque ou met en quarantaine celles reçues.  
Il permet de révéler la destination réelle des liens raccourcis sans ouvrir la page.  
Il peut fonctionner avec IMAP/SMTP, puis JMAP et Microsoft Graph.

Fonctionnalités V1 :  
- Ajout de compte IMAP/SMTP.  
- Liste des dossiers et messages.  
- Lecture en texte brut uniquement.  
- Rédaction en texte brut uniquement.  
- Envoi SMTP.  
- Réception IMAP.  
- Conversion des messages HTML entrants en texte brut.  
- Rejet ou quarantaine des pièces jointes.  
- Neutralisation des liens : affichage texte, jamais cliquable par défaut.  
- « Révéler la destination » : résolution locale des redirections, sans ouverture ni téléchargement de page.  
- Confirmation obligatoire avant ouverture d’un lien.  
- PGP optionnel : signature, vérification, chiffrement, déchiffrement.  
- Mode « bunker » : pas d’aperçu, pas d’indexation Spotlight, pas de sauvegarde du contenu sensible.  
- Interface macOS native, sombre/clair, clavier-first, français.

Livre :  
1. Arborescence Xcode et SwiftPM.  
2. Interfaces Swift principales.  
3. Choix de dépendances, avec risques.  
4. Plan de conversion MIME vers texte brut.  
5. Plan de résolution des liens raccourcis.  
6. Plan de tests, y compris sécurité.  
7. Plan de packaging DMG, signature et notarisation.  
8. Jalons livrables.

Ne commence pas l’implémentation. Pose-moi d’abord toutes les questions nécessaires.