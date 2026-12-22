# Calibration couleur

Application Windows et Android qui calibre les couleurs d'une photo (JPEG, TIFF ou RAW) avec
la mire **Scuadra ColorMix Medium** (28 patchs), puis applique la même
correction à d'autres photos.

## Utilisation

1. **Photographier** (Android) ou **Ouvrir une photo** : JPEG, TIFF
   (RVB 8 ou 16 bits), RAW au format DNG (Bayer, non compressé ou compressé
   sans perte, testé avec un Honor BVL-N49) ou CR2 (Canon EOS 50D).
   L'appareil photo intégré prend au choix un JPEG ou un RAW DNG (Camera2 +
   DngCreator) ; l'original est aussi copié dans `DCIM/Calibration couleur`.
   Le viseur affiche un histogramme et les zones brûlées, cherche la mire en
   direct, signale un reflet ou une ombre et règle l'exposition sur sa case
   blanche. En RAW, une rafale de 6 photos est recalée puis moyennée (2,4 fois
   moins de bruit), en écartant ce qui a bougé.
   Une ou plusieurs photos partagées depuis une autre application (Galerie…)
   s'ouvrent directement.
2. La mire est cherchée automatiquement dès l'ouverture, dans n'importe
   quelle orientation. Le sélecteur sous la photo choisit la correction :
   *Mire de la photo*, ou un *profil* gardé d'une autre mire. La ligne en
   dessous indique la fiabilité de la mesure et l'écart de couleur attendu.
3. **Enregistrer** : même définition, mêmes métadonnées (EXIF, XMP, IPTC,
   orientation) et même profil ICC que l'original. Seules les couleurs
   changent. Un TIFF garde sa profondeur. Pour un RAW, au choix : TIFF 16 bits Adobe RGB ou JPEG sRGB, avec
   les métadonnées EXIF / GPS du DNG. **Partager** (Android) enregistre puis
   propose les applications installées. Une photo corrigée avec sa mire fait
   de cette mire le nouveau profil actif.

Maintenir le clic (ou le doigt, ou la barre d'espace sous Windows) sur la
photo montre l'original ; la correction revient au relâchement. En zoomant,
les pixels de la photo elle-même remplacent l'aperçu.

**Outils**

- **Couleur** et **Lumière** : part de la correction appliquée, de 0 à 100 %,
  pour la teinte, la saturation et la luminosité, mélangées dans l'espace CIE
  LCh. Sans la luminosité, la photo garde son exposition ; sans les couleurs,
  elle garde ses teintes. Le dosage est enregistré dans le profil.
- **Bruit** (RAW) : comparaison avant / après à 100 %, réglage automatique ou
  manuel de la couleur, du grain et des détails.
- **Mire** : carrés mesurés, rapport patch par patch (ΔE2000), nom et export
  du profil (`.json` réutilisable, ou table `.cube` sRGB pour un logiciel
  photo ou vidéo si la mire vient d'un JPEG ou d'un TIFF), et placement de la mire si elle n'est pas
  trouvée ou mal placée :
  - *Ajuster les 4 coins* : quatre poignées à glisser sur les patchs 1 (bleu),
    7 (jaune), 22 (blanc) et 28 (noir), avec une loupe ; chacune se cale sur
    le centre de son patch. *Pivoter* tourne les numéros d'un quart de tour.
  - *Chercher dans une zone* : entourer la mire à peu près, ou zoomer dessus.

**Corriger un lot** applique un même profil à plusieurs photos. Sous Windows,
les photos corrigées vont dans un dossier « Calibrées » à côté des originaux ;
sur Android, dans `Pictures/Calibration couleur`.

Chaque mire mesurée est gardée dans la liste des profils, une par photo, et
peut être renommée. La mire de la photo précédente devient le profil actif de
la suivante.

Sous Windows : bande des photos ouvertes en bas (glisser-déposer accepté),
réglages à droite, Ctrl+O pour ouvrir, Ctrl+S pour enregistrer, Ctrl+1 pour le
zoom 100 %, G pour les carrés de la mire, Échap pour annuler un placement. On
peut aussi ouvrir une photo avec « Ouvrir avec ».

## Méthode

- **Références** : les valeurs Adobe RGB (1998) imprimées sur la carte, converties
  en Lab D50. Le Lab imprimé de la carte contient des erreurs (patchs 15, 16,
  19, 20, 21), il n'est pas utilisé.
- **Espace de travail** : celui de la photo (profil ICC intégré, sRGB par défaut),
  en lumière linéaire. La photo corrigée reste dans son espace d'origine.
- **Détection**, deux méthodes qui se complètent : les carrés colorés entourés
  de blanc (chaque pixel est comparé au blanc le plus proche, ce qui annule les
  ombres et la couleur de la lumière), puis les zones sans contour. Jusqu'à cinq
  cases peuvent être cachées.
- **Correction** :
  1. l'éclairage de la mire est égalisé d'après ses bordures blanches ;
  2. les 7 gris donnent la tonalité de chaque canal : un gain et un décalage
     pour un RAW, dont les valeurs suivent la lumière, ou une courbe pour un JPEG ;
  3. une correction globale racine-polynomiale (r, g, b, √rg, √gb, √rb) ou
     matricielle, dont les lignes somment à 1 pour garder les gris neutres ;
  4. une correction locale lisse (fonctions radiales gaussiennes) rapproche chaque
     patch de sa référence, sans le suivre exactement, et s'éteint loin des
     couleurs de la mire.
- Plusieurs réglages de ces étapes sont essayés ; celui qui prédit le mieux les
  patchs retirés du calcul est gardé. Les patchs incompatibles avec tous les
  autres (reflet, ombre, objet devant) sont écartés et signalés.
- **Fiabilité** (bonne, moyenne, faible) : d'après l'erreur en validation croisée,
  les cases saturées ou écartées, l'éclairage et la netteté de la mire.
- La correction est figée dans une **LUT 3D 33³** appliquée par interpolation
  tétraédrique.
- **Rapport** : ΔE2000 avant / après sur chaque patch, et ΔE en validation
  croisée (patch retiré du calcul) : une estimation prudente de la précision sur
  les couleurs situées entre les patchs.

## RAW

Le DNG est développé dans l'application : niveaux de noir et de blanc, réduction
du bruit sur les données du capteur (bruit mesuré sur la photo, transformation
en cosinus par blocs, luminance et couleurs séparées), correction du vignetage du fichier (GainMap), dématriçage Malvar-He-Cutler, balance des
blancs et matrices couleur du DNG (interpolées selon la température), vers du
ProPhoto RGB linéaire 16 bits. La mire est mesurée sur ces données, et la
correction est appliquée en 16 bits avant l'enregistrement. Un profil mesuré sur
un RAW ne convient qu'aux RAW (et de même pour les JPEG) : l'application prévient
en cas de mélange.

## Développement

```
flutter test                      # tests du moteur
dart run tool/calibrate.dart measure mire.jpg profil.json
dart run tool/calibrate.dart apply profil.json photo.jpg photo_calibree.jpg
```

Le moteur (`lib/core`) est en Dart pur ; l'interface est dans `lib/ui`.
Les builds Windows et Android sont produits par GitHub Actions
(onglet *Actions*, artefacts `calibration-couleur-windows` et
`calibration-couleur-android`).

### Clé de signature Android

Android n'installe une mise à jour que si elle est signée avec la même clé. La
clé est fournie à GitHub Actions par deux secrets du dépôt :
`ANDROID_KEYSTORE_BASE64` (le fichier de clé, encodé en base64) et
`ANDROID_KEYSTORE_PASSWORD`. Sans eux, l'APK est signé avec une clé de test
différente à chaque build. La clé ne doit jamais être ajoutée au dépôt.
