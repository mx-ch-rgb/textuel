Implémente uniquement le jalon 6 : PGP optionnel.

Crée un module Crypto indépendant des protocoles.

Fonctionnalités :  
- Génération de paire de clés OpenPGP.  
- Import/export de clés publiques et privées.  
- Empreinte, identité, expiration, révocation.  
- Signature, vérification, chiffrement, déchiffrement.  
- Chiffrement multi-destinataires.  
- Aucune confiance automatique.  
- Rotation et révocation.  
- Effacement sécurisé des clés privées.

Sécurité :  
- Clés privées et passphrase dans Keychain.  
- Déverrouillage biométrique ou mot de passe de session lorsque possible.  
- Aucune clé privée, passphrase ou clé de session dans les logs ou tests.  
- Mémoire sensible effacée après usage.

UI :  
- Gestionnaire de clés.  
- Badge « signé », « chiffré », « signature invalide », « clé inconnue ».  
- Confirmation avant envoi chiffré.  
- Avertissement si le destinataire n’a pas de clé publique valide.

Tests :  
- Signature/vérification.  
- Chiffrement/déchiffrement.  
- Clé expirée, révoquée, corrompue.  
- Multi-destinataires.  
- Aucune fuite de secret.