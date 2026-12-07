# Texte brut absolu

Textuel n'affiche que du texte. Ce document décrit ce qui arrive à un message entre le serveur et l'écran.

## Principes

- Aucun moteur HTML : ni WebKit, ni `WKWebView`, ni `NSAttributedString(html:)`. Un test
  (`testNoHTMLRenderingAPIInSources`) parcourt les sources et échoue si l'une de ces API apparaît.
  `scripts/verify.sh` vérifie aussi que le binaire ne lie pas WebKit.
- Aucun appel réseau pendant l'analyse ou la lecture (`testSanitizingMakesNoNetworkCall` intercepte toute requête).
- Le corps est affiché dans un `NSTextView` non riche : pas d'images, pas de détection de liens ou de données.

## Chaîne de traitement (`Sanitizer`)

1. **Analyse MIME** (`MIMEParser`) : en-têtes RFC 5322, mots encodés RFC 2047, paramètres RFC 2231,
   quoted-printable, base64, jeux de caractères, `format=flowed`. Les limites de profondeur et de
   nombre de parties évitent les messages piégés. Un message mal formé ne fait jamais planter l'app.
2. **Choix du corps** : dans `multipart/alternative`, la partie `text/plain` est préférée.
   Une partie HTML est convertie seulement en l'absence de texte.
3. **Conversion HTML → texte** (`HTMLTextExtractor`) : tokeniseur maison.
   - `script`, `style`, `iframe`, `object`, `svg`, etc. et leur contenu sont supprimés et comptés.
   - Une balise `script` ou `style` non fermée supprime tout le reste.
   - Les images distantes sont comptées comme ressources bloquées.
   - Chaque lien `<a>` devient `texte [n]` et son URL est listée à part, jamais rendue cliquable.
   - Une ancre trompeuse (texte affichant un autre domaine que la cible) est signalée.
4. **Neutralisation** (`TextNeutralizer`) : les caractères bidirectionnels (RLO, LRI…) et invisibles
   (espaces de largeur nulle, etc.) sont retirés ou rendus visibles.
5. **Pièces jointes** : toute partie qui n'est pas du texte en ligne est une pièce jointe.
   - Elle est déclarée par nom, type annoncé, type réel (octets magiques), taille et empreinte SHA-256.
   - Elle n'est jamais ouverte. Selon les réglages, elle est rejetée ou placée en quarantaine chiffrée.
6. **Rapport de transformation** : ce qui a été retiré ou modifié est affiché au lecteur
   (HTML converti, scripts, ressources distantes, liens, pièces jointes).

## Contrat de lecture

Avant d'afficher un message transformé, Textuel montre un contrat de lecture : « Ce message sera
affiché en texte brut. Aucune ressource distante ne sera chargée. »

## Source neutralisée

La commande « Source » (⌥⌘U) montre la source brute avec les caractères de contrôle rendus visibles.

## Rédaction

- Le compositeur n'accepte que du texte : le collage et le glisser-déposer ne lisent que le type chaîne,
  et il n'existe aucun champ de pièce jointe, ni dans l'interface ni dans le modèle (`OutgoingMessage`).
- Le message sortant est un `text/plain; charset=utf-8` en quoted-printable.
- Pas d'en-tête `X-Mailer`. `Date` est en UTC. `Bcc` n'est pas transmis dans les en-têtes.
- Toute injection d'en-tête (CR/LF) est refusée.

## Limites

Textuel ne peut pas empêcher une capture ou une photographie de l'écran. En mode bunker, la fenêtre
est exclue du partage d'écran (`sharingType = .none`), ce qui gêne certaines captures logicielles
mais n'offre **aucune garantie absolue**.
