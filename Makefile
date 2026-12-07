# Textuel — cibles de construction. Aucun secret ici : voir docs/release.md.
DESTINATION := 'platform=macOS'
DERIVED     := build/DerivedData

.PHONY: project build test test-ui package-test dmg dmg-local notarize verify clean

project:          ## Régénère Textuel.xcodeproj depuis project.yml
	xcodegen generate

build:
	xcodebuild -scheme Textuel -destination $(DESTINATION) -derivedDataPath $(DERIVED) build

test:             ## Tests unitaires et d'intégration (modules SwiftPM)
	xcodebuild -scheme Textuel -destination $(DESTINATION) -derivedDataPath $(DERIVED) test

package-test:     ## Mêmes tests, via SwiftPM seul
	cd Packages/TextuelModules && swift test

test-ui:          ## Tests XCUITest (exige l'autorisation Accessibilité ; prend le contrôle de l'écran)
	xcodebuild -scheme TextuelUITests -destination $(DESTINATION) -derivedDataPath $(DERIVED) test

dmg:              ## DMG signé Developer ID, notarisé, agrafé, vérifié
	scripts/build-dmg.sh

dmg-local:        ## DMG local signé ad hoc, sans notarisation (contrôle du processus)
	SKIP_SIGN=1 scripts/build-dmg.sh

notarize:         ## Notarise et agrafe le dernier DMG (DMG=chemin pour en choisir un)
	scripts/notarize.sh $${DMG:-$$(ls -t build/release/*.dmg | head -1)}

verify:           ## Vérifie le dernier DMG (DMG=chemin pour en choisir un)
	scripts/verify.sh $${DMG:-$$(ls -t build/release/*.dmg | head -1)}

clean:            ## Supprime les produits de construction (dossier build/)
	rm -rf ./build
