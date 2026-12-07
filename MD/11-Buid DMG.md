Implémente uniquement le jalon 10 : build, DMG, signature et notarisation.

Crée un script scripts/build-dmg.sh qui :

1. Nettoie le build.  
2. Compile l’app en Release.  
3. Archive avec xcodebuild archive.  
4. Exporte une app .app avec mon Developer ID.  
5. Signe l’app avec codesign --deep --options runtime.  
6. Crée un dossier de distribution.  
7. Crée un DMG avec hdiutil ou create-dmg.  
8. Signe le DMG avec mon compte Developper Apple.  
10. Notarise le DMG avec xcrun notarytool submit.  
11. Staple le ticket avec xcrun stapler staple.  
12. Vérifie avec spctl --assess --type execute et xcrun stapler validate.  
13. Génère un rapport dans build/release-report.md.

Variables d’environnement attendues :  
- APPLE_ID  
- APPLE_TEAM_ID  
- APPLE_APP_SPECIFIC_PASSWORD  
- DEVELOPER_ID_APPLICATION  
- DEVELOPER_ID_INSTALLER

Ne stocke aucun secret dans le dépôt.  
Utilise Keychain ou variables d’environnement.

Livre :  
- scripts/build-dmg.sh  
- scripts/notarize.sh  
- scripts/verify.sh  
- docs/release.md  
- Makefile avec cibles build, test, dmg, notarize, verify

Vérifie :  
xcodebuild -scheme Textuel -destination 'platform=macOS' build  
xcodebuild -scheme Textuel -destination 'platform=macOS' test  
scripts/build-dmg.sh