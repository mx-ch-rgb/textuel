Implémente uniquement le jalon 3 : adaptateur IMAP + SMTP.

Crée un adaptateur derrière MailTransport et MailStore.

Fonctionnalités :  
- Ajout de compte IMAP/SMTP.  
- OAuth2 lorsque disponible, sinon mot de passe d’application dans Keychain.  
- Liste des dossiers.  
- Synchronisation incrémentale.  
- Récupération des en-têtes et corps.  
- Marquer lu/non lu, favori, déplacé, supprimé.  
- Envoi SMTP avec TLS.  
- File d’envoi persistante avec retries et backoff.  
- Recherche IMAP et locale.

Règles produit :  
- Aucune pièce jointe sortante.  
- Aucun MIME multipart avec pièce jointe.  
- Message sortant en texte brut uniquement.  
- Refus de tout ajout de fichier, même via API interne.  
- Conversion ou rejet des messages HTML entrants.

Tests :  
- Mock IMAP/SMTP.  
- Reprise après coupure réseau.  
- File d’envoi.  
- Aucune pièce jointe possible.  
- Aucun secret dans les logs.