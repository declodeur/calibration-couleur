# Calibration couleur

Application Windows et Android qui calibre les couleurs d'une photo (JPEG ou RAW DNG) avec
la mire **Scuadra ColorMix Medium** (28 patchs), puis applique la même
correction à d'autres photos.

## Utilisation

1. **Photographier** (Android) ou **Ouvrir une photo** : JPEG, ou RAW au
   format DNG (Bayer, non compressé ou compacté, testé avec un Honor BVL-N49).
   L'appareil photo intégré prend au choix un JPEG ou un RAW DNG (Camera2 +
   DngCreator) ; l'original est aussi copié dans `DCIM/Calibration couleur`.
2. La mire est cherchée automatiquement dès l'ouverture (n'importe quelle
   orientation, perspective modérée). **Corriger avec** : *La mire* de cette
   photo, ou le *Profil actif* (celui de la dernière mire enregistrée, ou un
   profil chargé). Si la mire n'est pas trouvée, ou pour la placer soi-même,
   **Ajuster la mire** / **Placer les coins** : toucher le centre des patchs
   1 (bleu), 7 (jaune), 22 (blanc) et 28 (noir).
3. **Enregistrer la photo** : même définition, mêmes métadonnées (EXIF, XMP,
   IPTC, orientation) et même profil ICC que l'original. Seules les couleurs
   changent. Pour un RAW, au choix : TIFF 16 bits Adobe RGB ou JPEG sRGB, avec
   les métadonnées EXIF / GPS du DNG. Une photo corrigée avec sa mire fait de
   cette mire le nouveau profil actif.

**Doser** applique la correction en partie : préréglages Complète / Couleurs /
Luminosité et trois curseurs (Luminosité, Teinte, Saturation) de 0 à 100 %,
mélangés dans l'espace CIE LCh. Le dosage est enregistré dans le profil.

Maintenir le clic (ou le doigt, ou la barre d'espace sous Windows) sur la
photo montre l'original ; la correction revient au relâchement. Les carrés de
la mire détectée s'affichent ou se masquent avec le bouton grille (touche G
sous Windows).

**Désigner la mire** : si elle n'est pas trouvée, l'entourer à peu près (ou
zoomer dessus, la vue affichée sert alors de zone), puis « Chercher dans la
zone » ; en dernier recours, « Placer les 4 coins ».

Sur Android, « Ouvrir une photo » montre les photos JPEG et DNG du téléphone,
les plus récentes en premier (« Fichiers » pour parcourir ailleurs). Sous
Windows, la fenêtre d'ouverture reprend le dernier dossier utilisé.

Chaque mire mesurée est gardée dans la liste des profils (« Charger un
profil »), une par photo ; la mire de la photo précédente devient le profil
actif de la suivante.

Le dosage se comporte comme une exposition : *Couleurs* garde la luminosité
de l'original et applique les teintes et la saturation corrigées à cette
luminosité ; *Luminosité* corrige l'exposition en gardant les couleurs
d'origine, sans les délaver ni les sursaturer.
**Rapport** montre la précision patch par patch (ΔE2000), **Enregistrer le
profil** produit un fichier `.json` réutilisable.

Sous Windows : panneau à droite en 4 étapes, Ctrl+O pour ouvrir, Ctrl+S pour
enregistrer, Échap pour annuler le placement des coins. On peut aussi ouvrir
une photo avec « Ouvrir avec » : le fichier passé en argument est ouvert au
démarrage.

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

## RAW (DNG)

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
