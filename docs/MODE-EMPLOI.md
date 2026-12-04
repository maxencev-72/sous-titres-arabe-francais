# Mode d'emploi détaillé et journal des essais

*(Notes prises au fil de la mise au point, le 3 décembre 2026, sur un MacBook Pro M1 Pro 16 Go et une Freebox Player POP.)*

## Mode Mac : sous-titres pour les vidéos lues sur le Mac (toutes applis)

Le Mac écoute le son de **n'importe quelle appli** (YouTube dans Chrome ou Safari, Shahid,
une appli de streaming…), reconnaît l'arabe, le traduit en français et affiche le sous-titre.
Comme l'écran du Mac est recopié sur la télé par AirScreen, tout apparaît aussi sur la télé.

Tout se passe sur le Mac : pas de compte, rien de payant, aucune vidéo téléchargée.

Depuis le 4 décembre 2026, le mode Mac utilise **les mêmes moteurs que le mode télé** :
reconnaissance **Cohere Transcribe** (version dialectale), traduction **Aya Expanse 8B** avec le
**glossaire**. Comme le différé de 15 s laisse du temps, les morceaux sont plus longs (jusqu'à 6 s
de parole) et Aya dispose de 4 s par réplique au lieu de 2. Essai sur 3 min d'une chaîne syrienne :
38 répliques sur 38 traduites par Aya, chaque sous-titre prêt au plus 8,9 s après le début de la
réplique, donc affiché à l'heure. En mode `--sens auto` (détection de la langue), c'est Whisper qui
écoute ; le secours de traduction est la traduction Apple hors ligne.
Hors plein écran, le sous-titre se place au-dessus du Dock.

## Le principe : un léger différé pour des sous-titres pile à l'heure

Par défaut, l'outil **rejoue l'image et le son avec 15 secondes de retard**, comme un direct
télé en léger différé. Ces 15 s lui laissent le temps de comprendre et traduire chaque
réplique : le sous-titre apparaît **exactement quand le personnage parle**, jamais en retard.

- Au lancement, l'écran affiche « Préparation des sous-titres… 15 s », puis l'image arrive.
- Le son en direct de la vidéo est coupé : on entend le son différé, synchronisé avec l'image.
- On continue à piloter la vidéo normalement (clavier, souris, télécommande de l'appli) :
  les clics passent à travers l'image différée vers l'appli en dessous.

**À savoir :** comme l'image a 15 s de retard,
- après **Pause**, la vidéo continue encore 15 s avant de s'arrêter ;
- après un **saut** dans la vidéo, l'ancienne scène continue 15 s ;
- les boutons que tu vois à l'écran sont ceux d'il y a 15 s (ils sont au même endroit).
- Pendant que l'outil tourne, le son de toutes les applis du Mac passe par lui (notifications
  comprises, avec 15 s de retard). Quitter l'outil remet tout comme avant.

## Lancer

1. Lancer la vidéo dans l'appli de ton choix, en plein écran.
2. Cliquer sur l'icône **SousTitres** dans le **Dock** (elle est aussi dans le dossier
   **Applications**).
3. Attendre ≈ 20 s (chargement puis « Préparation des sous-titres… »), puis regarder
   normalement. La recopie AirScreen vers la télé s'utilise comme d'habitude.

Pendant que SousTitres tourne, macOS affiche « Partage en cours — SousTitres » en haut de
l'écran : c'est normal, l'appli filme l'écran pour le rejouer en différé. Rien ne sort du Mac.

**Arrêter** (au choix) :
- appuyer sur **Ctrl ⌃ + Option ⌥ + Q**, n'importe quand, même en plein écran ;
- ou **re-cliquer sur l'icône SousTitres du Dock** (pastille sous l'icône = en marche) ;
- ou clic droit sur l'icône du Dock › *Arrêter les sous-titres*.

Ne pas utiliser « Ne plus partager » : l'appli relancerait la capture. Le son et l'image
reviennent aussitôt.

Avec des options (voir plus bas), passer par le Terminal :

```bash
~/SousTitresSyrie/sous-titres --arabe
```

## Le menu (clic droit sur l'icône SousTitres du Dock)

Le même menu existe aussi en haut de l'écran (ع→FR), mais il peut être caché par l'encoche
du MacBook : le Dock est plus sûr.

- **Pause / reprendre** les sous-titres.
- **Texte plus grand / plus petit**.
- **Afficher / masquer l'arabe** : ajoute la phrase arabe reconnue au-dessus du français
  (pratique pour vérifier ce que l'outil a compris).

## Sur la télé (Freebox) : Shahid et les autres applis de la télé

Deux applis, qu'on allume seulement quand on veut :
- sur le **Mac** : **SousTitres Télé** (icône FR·SY avec un badge TV, dans le Dock et dans
  Applications) ;
- sur la **télé** : la tuile **SousTitres FR**.

La télé envoie au Mac le son de l'appli qui joue (Shahid…). Le Mac renvoie le texte, qui
s'affiche **par-dessus** la vidéo. C'est seulement du texte : le son de la série ne change pas.

**Regarder :**
1. Sur le Mac, cliquer sur **SousTitres Télé** dans le Dock (un message confirme, puis plus rien
   ne s'affiche sur le Mac ; on peut le laisser de côté, allumé et sur le même Wi-Fi).
2. Sur la télé, ouvrir la tuile **Sous-titres** : un menu propose
   - **Arabe syrien → Français** (séries syriennes),
   - **Français → Arabe** (films français),
   - **Éteindre les sous-titres** (série déjà sous-titrée…).
   Le mode actif est **coché en vert** ; le curseur de la télécommande démarre dessus.
   À l'allumage et à chaque changement, un petit repère « عربي → FR » ou « FR → عربي » s'affiche
   5 s en haut à droite.
3. Revenir dans Shahid.

**Appairage (sécurité) :** la télé et le Mac partagent un jeton secret
(`jeton-appairage.txt`, créé par `tele/construire.sh` et mis dans l'appli télé, jamais publié).
À chaque connexion, chacun prouve à l'autre qu'il connaît le jeton (défi-réponse HMAC-SHA256),
puis chaque message (sous-titres, choix du sens, mesures) est signé avec une clé propre à la séance et porte
un numéro qui augmente toujours : un message intercepté puis renvoyé est ignoré. Un autre appareil du Wi-Fi ne
peut donc ni recevoir le son de la télé, ni afficher du texte dessus. Si la télé affiche
« Mac refusé : appairage différent », reconstruire l'appli télé avec `tele/construire.sh` depuis
ce Mac.

**Séries en deux langues** (Bab al-Hara, les scènes avec les officiers français) : un petit détecteur de
langue (VoxLingua107, 27 Mo) écoute chaque réplique. En arabe → français, une réplique en français n'est pas
sous-titrée ; en français → arabe, une réplique en arabe non plus. Il ne coupe que s'il est sûr à 90 % et juge
vraiment hésiter entre arabe et français. Réglé le 4/12 : 0 réplique syrienne sur 382 coupée à tort, phrases
françaises reconnues, ≈ 12 ms par réplique. Les répliques écartées sont notées dans `journaux/cohere-serveur.log`.

**Arrêter :** tuile **Sous-titres** → « Éteindre » ; sur le Mac : re-cliquer sur l'icône
**SousTitres Télé** du Dock, ou **⌃⌥Q**.

**Pour que ce soit rapide : quitter LM Studio** (ou décharger son modèle) pendant qu'on regarde.
Il occupe la puce graphique et fait passer le décalage de ≈ 2 s à 4-5 s.

- **Réglages sans relancer** : fichier `~/SousTitresSyrie/reglages-tele.txt` (pris en compte en
  3 s). Par défaut l'**arabe en direct est éteint** : sur ce Mac (M1 Pro), il partage la puce
  graphique avec Whisper et Aya et retarde le français de ≈ 0,8 s (mesuré le 3/12 : un mot en
  français ≈ **2,4 s** sans lui, 3,2 s avec). `arabe_direct=1` le rallume (phrase arabe écrite
  pendant qu'elle est dite, mots incertains en jaune pâle) ; `fr_direct=1` ajoute le français
  pendant la phrase (rarement possible : Aya est déjà occupé). Morceaux plus courts (`max=1.8`)
  ou coupure plus rapide (`pause=140`) : pas plus rapide, essayé.
- **Hauteur des sous-titres** : `position=` dans `reglages-tele.txt` (en % de l'écran depuis le bas,
  pris en compte au sous-titre suivant, sans réinstaller) : `3` = tout en bas (par défaut depuis le 3/12),
  `13` = au-dessus des bandeaux défilants des chaînes d'info.
- **Anti-charabia** (`confiance=` dans `reglages-tele.txt`, 0.38 par défaut, à chaud) : sur le bruit, la
  musique ou l'anglais des jurés, Whisper écrit des mots arabes sans sens et Aya leur inventait une
  phrase (« Il tourne la tête, visiblement embarrassé »). Une réplique de 7 mots au plus, que Whisper
  a entendue avec moins d'assurance que −0,38, n'est plus affichée (≈ 9 % des répliques du 3/12,
  presque toutes du charabia). Changer le prompt d'Aya n'y faisait rien. Plus grand (0.5) = moins masqué.
- **Anglais** (jurés, mots repris) : le modèle dialectal ne reconnaît plus la langue et écrit l'anglais en
  lettres arabes (« پرفكتلي كوكت، ويل سيسوند »). Quand une réplique en montre des signes (lettres latines,
  پ چ ڤ گ, mots comme ذا, ديس, فيري, بيرفكت…), le morceau repasse dans Whisper en anglais imposé : l'anglais
  sort alors en lettres latines (« Perfectly cooked. Well seasoned. ») et Aya le traduit. Gardé seulement si
  Whisper en est plus sûr qu'en arabe et que le nombre de mots concorde. Journal : « anglais reconnu / écarté ».
  Essai du 3/12 : déclencher aussi sur la seule confiance basse faisait inventer de l'anglais sur les
  accents maghrébins (« I'm the one ») → abandonné.
- **Prénoms** : consigne dans le prompt d'Aya (3/12) : les noms de personnes restent en lettres latines
  (« يا نور تعالي » → « Viens ici, Nour », « ما في أمل » → « plus d'espoir »). Un prénom encore traduit
  par son sens : l'ajouter au glossaire (`نور = Nour (prénom)`).
- **Bruits pris pour « oui »** : « إييه », « إيهو », « ايي », « ياك » seuls ne sont plus traduits.
- **Passages rapides** : si plusieurs morceaux attendent Whisper, ils sont traités ensemble (8 s au
  plus), une seule traduction Aya ; le journal note « N morceaux en attente regroupés ».
- **Reconnaissance vocale : Cohere Transcribe** (`asr=cohere` dans `reglages-tele.txt`, par défaut depuis le
  3/12 au soir ; `asr=whisper` pour revenir à Whisper, à la relance). Comparé le 3/12 sur 3 min d'une chaîne
  syrienne et de Top Chef : Cohere dialectal entend nettement mieux que Whisper turbo (« تسلم لي عينك يا رنا،
  الولاد يتعشوا وناموا » au lieu de « استهل يا عينيك يا ر، ر، ر ») et répond en ≈ 0,2 s au lieu de 0,6 s.
  En direct : un mot s'affiche ≈ 1,7 s après avoir été dit (2,5 s avec Whisper).
  Fonctionnement : `cohere-serveur.py` (transcribe.cpp, modèle `asr-essais/cohere-dialectal/…Q8_0.gguf`)
  imite whisper-server sur le port 8178 ; journal `journaux/cohere-serveur.log`. `asr_modele=base` = modèle
  officiel Cohere (plus d'arabe littéraire). Limites : Cohere ne donne pas de note de confiance (le seuil
  `confiance=` ne sert plus avec lui) ; il traduit l'anglais en arabe littéraire (Aya le traduit ensuite) ;
  balises de musique (« @@@موسيقى ») retirées par le serveur. **Détecteur de voix** (Silero, `asr-essais/silero/`) : sur la musique
  et les ambiances, Cohere inventait des phrases en arabe littéraire (« إذا لم تكن هناك أي شخص… », « لا تنسوا
  الاشتراك في القناة »). Un morceau où aucun instant ne dépasse 0,5 de probabilité de voix n'est plus transcrit
  (variable `VAD_SEUIL` du serveur ; journal « sans voix »). Calibré le 3/12 : inventions ≤ 0,47, vraies
  répliques ≥ 0,67. Écartés : Voxtral Realtime arabe (> 1 s par
  morceau sur ce Mac, et en 8 bits il a saturé la mémoire et coupé le direct le 3/12), Qwen3-ASR (anglais bien,
  arabe non évalué en entier), gros Whisper dialectal (lent, boucles de 20-30 s).
- **Découpage avec Cohere** (essais en direct du 3/12, chaîne syrienne ; réglages à chaud) :
  | max / min / pause | mot → écran (médiane / lents) | répliques de ≤ 2 mots |
  |---|---|---|
  | 2.5 / 1.2 / 200 (ancien) | 1,68 / 2,35 s | 29 % |
  | **1.8 / 0.9 / 200 (retenu)** | 1,30 / 1,80 s | 44 % |
  | 1.8 / 0.9 / 140 | 1,15 / 1,55 s | 60-63 % (trop haché pour bien traduire) |
  | 2.0 / 1.0 / 160 | 1,58 / 2,15 s | 35 % |
  Les chiffres varient d'une scène à l'autre (≈ ±0,2 s). Avec Whisper, raccourcir n'apportait rien (puce saturée).
- **Recopie** : si Aya renvoie presque la même traduction que la précédente alors que la phrase arabe est
  différente, elle est rejetée (traduction de secours) ; une vraie répétition du dialogue reste traduite.
- **Glossaire** : fichier `~/SousTitresSyrie/glossaire.txt` (pris en compte en 3 s, sans relancer).
  Une ligne par mot : `بشاميل|بشامال = béchamel`. Quand Whisper entend un de ces mots, Aya reçoit
  l'indice avec la réplique (essai du 3/12 : « البشامال » donnait « baklava », avec l'indice
  « béchamel »). Le journal note « glossaire : … » à chaque fois. N'y mettre que des mots sans autre
  sens courant (طحين = farine, à ne pas confondre avec طحينة = tahiné). Un contexte général
  (« émission de cuisine ») dans le prompt a été essayé : Aya invente davantage, abandonné.
  Limite : si Whisper entend mal le mot lui-même (tahiné entendu « تيمي »), le glossaire ne peut rien.
- **Modèle Whisper** (`modele=` dans `reglages-tele.txt`, pris en compte à la relance) :
  **`turbo`** (par défaut) = français ≈ 2,3 s après le mot ; `large` = gros modèle dialectal, entend
  nettement mieux (« منافس شرس », « مكرونة بشاميل »…) mais, sur ce Mac, ne suit pas les passages
  très bavards : le retard s'empile jusqu'à 8-9 s (essayé le 3/12 sur Top Chef VIP). À réserver
  aux séries calmes.
- **Anti-inventions** (3/12) : les répliques faites seulement d'interjections (« إيه », « آآ »), les bouts
  courts avec des mots non levantins (« توا », « ده », « شنوة », « ڨ ») ou mal entendus (confiance
  basse) ne s'affichent pas ; Aya ne doit rien ajouter, répond « … » (rien à l'écran) si la réplique
  n'a pas de sens, et une traduction bien plus longue que l'arabe est jetée. Chaque sous-titre reste
  au moins 1,5 s. *(Sur une émission égyptienne, quelques vraies répliques courtes peuvent être écartées.)*
- **Affichage** : français seul (2 lignes fixes), cadre remonté au-dessus des bandeaux défilants
  des chaînes d'info. La phrase arabe ne s'affiche que si `arabe_direct=1`.
- Essayé le 3/12 : Whisper sur le Neural Engine (CoreML) — 1,05 s rien que pour l'encodeur,
  contre 0,6 s pour tout Whisper sur la puce graphique : abandonné.
- **Relancer après une modification du code** : `~/SousTitresSyrie/relancer-tele.sh`.
- **Traduction française : Aya Expanse 8B** (modèle d'IA de Cohere, sur le Mac, gratuit, hors
  ligne). Il connaît le syrien et le libanais et tient compte des répliques précédentes :
  nettement plus juste que l'ancien traducteur (NLLB). Il se charge ≈ 10 s après l'arrivée du
  son ; en attendant, et pour une réplique qu'il ne traduit pas en 2 s, NLLB prend le relais.
  Il sert aussi pour français → arabe. Sans lui : option `--sans-aya`.
  *(Comparé le 3/12 à Gemini gratuit — très bon mais ≈ 5 s et parfois indisponible — et à
  Tiny Aya — plus rapide de 0,3 s mais invente trop.)*
  **Deux emplacements** (3/12 nuit) : Aya traduit deux répliques à la fois. Avant, ≈ 1 réplique
  sur 10 arrivait pendant la précédente et partait chez NLLB ; maintenant aucune, pour la même
  vitesse (0,59 s). Contexte 2 × 4096, cache en 8 bits (même mémoire qu'avant).
  **Consigne** : prénoms toujours en lettres latines (exemple lié à la forme arabe : نور = Nour) et
  petit lexique syrien (لك = « hé », لا يطلع خلقك = « ne t'énerve pas », تقبرني, الله يرضى عليك, يمّا).
  Un lexique plus long ou un exemple de prénom seul (« Ahmad », « Amal ») ressortait dans les
  traductions : à garder court. Les mots de la série ou de l'émission vont dans `glossaire.txt`.
  `glossaire.txt` contient aussi ≈ 40 prénoms courants sans autre sens (أحمد, عبدو, رنا, لمى…) ;
  ceux qui sont aussi des mots (علي « sur moi », نور, أمل, التوفيق « bonne chance »…) en sont exclus exprès.
  *(Comparé le 3/12 à SeamlessM4T v2, de Meta, qui traduit le son en français en une étape :
  bien moins bon sur le dialogue syrien rapide — charabia, boucles, « \*musique épique\* » — et
  trop gourmand pour tourner à côté du direct. Supprimé.)*
- **Décalage mesuré sur la télé** (3 décembre 2026, débat et reportage, LM Studio fermé) : un mot
  apparaît en français **≈ 2,4 s** après avoir été dit (≈ 2,8-3 s dans les cas lents). Whisper
  ≈ 0,6 s + Aya ≈ 0,6 s + attente de la fin du morceau (≤ 2,5 s).
  Chaque nouvelle phrase **remplace** la précédente dans un cadre fixe, sans animation.
- **Reconnaissance** : Whisper turbo affiné sur les dialectes arabes (syrien compris) —
  nettement meilleur que le modèle d'origine sur l'arabe de Damas. Une partie des erreurs de
  traduction vient encore de ce que Whisper entend (scènes de rue, musique).
- Pas encore de tiret « – » au changement de personnage : les essais de reconnaissance des
  voix n'étaient pas assez fiables (un tiret au mauvais endroit tromperait).
- Message « Mac introuvable » sur la télé : SousTitres Télé n'est pas lancé, ou le Mac est en
  veille ou sur un autre Wi-Fi.
- Netflix et certaines applis interdisent qu'on écoute leur son : rien ne s'affichera avec elles.
- Réinstaller l'appli télé : `~/SousTitresSyrie/tele/construire.sh <adresse-IP-de-la-télé>:5555`.

## Options au lancement

```bash
~/SousTitresSyrie/sous-titres --arabe --avance 20
```

| Option | Effet |
|---|---|
| `--avance 20` | différé de 20 s au lieu de 15 (plus de marge pour les longues répliques) |
| `--direct` | **sans différé** : image et son en direct ; la phrase s'affiche pendant qu'elle est dite (≈ 1,5-2 s de décalage) |
| `--arabe` | affiche aussi la phrase d'origine (arabe ou français) au-dessus de la traduction |
| `--sens ar-fr` / `--sens fr-ar` | force un sens au lieu de la détection automatique |
| `--taille 70` | taille du texte (par défaut ≈ 5,5 % de la hauteur de l'écran) |
| `--sans-aya` | télé : traduction rapide NLLB seule (moins juste), si le Mac manque de mémoire |
| `--ecran 1` | utiliser le 2ᵉ écran si le Mac en a plusieurs |

## Ce qu'il faut savoir (mesures du 3 décembre 2026, Bab al-Hara épisode 1, avec l'ancienne chaîne Whisper + Apple)

- **Synchronisation (mode différé, 15 s)** : sur les répliques mesurées, chaque sous-titre
  était prêt **3 à 6,5 s avant** le moment de l'afficher → affiché pile à l'heure.
  Mémoire utilisée par l'outil : ≈ 80 Mo (plus ≈ 1 Go pour le modèle Whisper).
- **Mode `--direct`** : le sous-titre arrive ≈ 8 s après le début de la réplique (9-10 s au pire).
- **Qualité** :
  - dialogues calmes entre deux personnages : bien compris, traduction correcte ;
  - scènes de marché, de foule, débit rapide ou musique forte : souvent confus, parfois absurde ;
  - en gros : un peu plus de la moitié des répliques utilisables, un quart approximatives,
    le reste faux. Les noms propres (Abou Issam, Abou Jawdat…) sont souvent déformés.
- **Plateformes protégées** (Netflix, Shahid…) : leur image sort **noire** quand une appli la
  filme (protection anti-copie, qu'on ne contourne pas : c'est interdit). L'outil le détecte
  tout seul : après ≈ 7 s d'image noire avec du son, il arrête le différé et passe en
  **direct** (message à l'écran). L'image et le son redeviennent normaux, les sous-titres
  continuent, en suivant la phrase pendant qu'elle est dite (≈ 1,5-2 s de décalage). *(Détection pas encore vérifiée sur un vrai
  Netflix/Shahid.)*
- Si YouTube propose déjà des sous-titres arabes automatiques (⚙️ › Sous-titres › Traduire
  automatiquement › Français), ils sont souvent meilleurs : à préférer quand ils existent.

## En cas de problème

- **Message « Autorisez SousTitres… »** : Réglages Système › Confidentialité et sécurité ›
  *Enregistrement de l'écran et de l'audio système* › activer **SousTitres** (dans les deux
  parties : écran et audio), puis relancer. Si c'est coché mais refusé : retirer SousTitres
  avec « − », le rajouter avec « + » (dossier `SousTitresSyrie`), relancer.
- **Message sur la traduction non installée** : Réglages Système › Général › Langue et région ›
  *Langues de traduction* › télécharger **Arabe** et **Français**.
- **Écran noir ou figé** : quitter (⌃⌥Q) et relancer ; ou utiliser `--direct`.
- **Traduction plus simple que d'habitude, ou message « … a un modèle chargé »** : un autre modèle d'IA
  occupe sans doute déjà la mémoire du Mac. Avec 16 Go, un seul gros modèle local tient à la fois. Les
  sous-titres continuent, mais avec la traduction simple (NLLB) au lieu d'Aya. Fermer l'autre modèle, puis
  relancer les sous-titres, rend la traduction précise. Si cet autre modèle tourne dans LM Studio, l'appli
  le détecte toute seule (sans rien y changer) et charge Aya dès qu'il est éjecté. Sans LM Studio, rien à faire.
  Les serveurs de l'appli (Cohere, NLLB, Aya) s'arrêtent toujours avec elle, même si elle est tuée ou plante.
- **Rien ne s'affiche** : regarder le dernier `journal-….txt` dans `~/SousTitresSyrie/journaux`.

## Comment ça marche (pour mémoire)

Son de toutes les applis (« tap » Core Audio, coupé à la source) → découpage aux pauses →
**Cohere Transcribe** dialectal (ou Whisper large-v3-turbo en mode `--sens auto`) → traduction
**Aya Expanse 8B** (secours : traduction Apple hors ligne) → sous-titre daté. En parallèle, l'écran est capté (ScreenCaptureKit), compressé
en H.264 et rejoué 15 s plus tard avec le son, sur une seule horloge (AVSampleBufferRenderSynchronizer).

Fichiers : l'appli est dans `/Applications/SousTitres.app` ; dans `~/SousTitresSyrie` : `sous-titres` (lanceur), `src/` (code), `modeles/` (≈ 3,4 Go),
`journaux/` (mesures et texte de chaque séance ; peut être vidé sans risque).
