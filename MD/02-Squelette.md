Implémente uniquement le jalon 1 : squelette macOS.

Crée :  
- Projet Xcode « Textuel ».  
- Application SwiftUI native macOS 14+.  
- Modules SwiftPM : TextuelKit, MailCore, ProtocolAdapters, Crypto, Storage, UI.  
- Fenêtre principale à trois colonnes : comptes, messages, lecture/rédaction.  
- Écran d’ajout de compte.  
- Écran de préférences.  
- Thème sombre/clair automatique.  
- Localisation française complète.  
- Accessibilité VoiceOver de base.  
- Icône placeholder.  
- Aucune dépendance tierce, sauf nécessité absolue.

Règles UI :  
- Aucun bouton « Joindre ».  
- Aucun sélecteur de fichier dans la rédaction.  
- Aucun éditeur riche.  
- Zone de texte brut uniquement.  
- Aucun lien cliquable par défaut.

Livre :  
- Code compilable.  
- README.  
- Tests minimaux.  
- Commandes xcodebuild.

Vérifie avec :  
xcodebuild -scheme Textuel -destination 'platform=macOS' build  
xcodebuild -scheme Textuel -destination 'platform=macOS' test

Corrige toutes les erreurs avant de terminer.