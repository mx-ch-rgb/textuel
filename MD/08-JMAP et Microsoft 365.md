Implémente uniquement le jalon 7 : JMAP puis Microsoft Graph.

JMAP :  
- Découverte de session.  
- Authentification Basic, Bearer ou OAuth2.  
- Récupération des comptes, mailboxes et emails.  
- Synchronisation via state strings.  
- Email/query, Email/get, Email/set.  
- Envoi via Email/submit.  
- Gestion des erreurs et resynchronisation.

Microsoft Graph :  
- OAuth 2.0 avec PKCE.  
- Refresh token dans Keychain.  
- Lecture des dossiers et messages.  
- Envoi de messages.  
- Synchronisation delta.  
- Gestion des quotas et erreurs.

Règles produit :  
- Aucune pièce jointe sortante.  
- Pièces jointes entrantes rejetées ou mises en quarantaine.  
- Aucun HTML rendu.  
- Liens neutralisés.  
- « Révéler la destination » disponible.

Tests :  
- Fixtures JMAP.  
- Synchronisation incrémentale.  
- OAuth refresh.  
- Mapping Graph vers le domaine.  
- Aucun secret dans les logs.