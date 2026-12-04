# Sous-titres français en direct pour les séries arabes (syrien, libanais)

Des sous-titres **français**, en direct, sur la télé, pour les séries et émissions en **arabe levantin**
(syrien, libanais), et dans l'autre sens **français → arabe** pour une personne arabophone.
Né pour un couple franco-syrien qui voulait regarder les mêmes séries ensemble, sans mettre pause
toutes les deux minutes pour demander « qu'est-ce qu'il a dit ? ».

- **Tout tourne sur un Mac**, sans Internet, sans compte, gratuit. Le son ne quitte pas la maison.
- **Seulement du texte** : rien n'est enregistré ni copié, aucune protection anti-copie n'est contournée.
- **≈ 1,5 s de décalage** entre la parole et le sous-titre : moins de temps qu'il n'en faut pour
  refuser poliment la troisième assiette de kebbé que propose votre belle-mère (ce qui, de toute façon,
  ne marche jamais).

## À quoi ça sert (et à quoi ça ne sert pas)

C'est un outil pour **quand il n'existe aucune vraie traduction** :
- une série syrienne ou libanaise sur Shahid, YouTube ou une chaîne arabe, **sans sous-titres français** ;
- une émission en direct, un talk-show, un vieux feuilleton que personne n'a jamais sous-titré ;
- une vidéo YouTube en arabe dialectal (les sous-titres automatiques de YouTube comprennent mal le syrien) ;
- dans l'autre sens, **français → arabe** : une chaîne française, un film, un journal télévisé, pour la
  personne de la famille qui parle arabe.

Les séries où l'on parle les deux langues (Bab al-Hara, pendant le mandat français : les officiers parlent
français) sont prévues : en arabe → français, une réplique déjà en français n'a pas de sous-titre, puisqu'on
la comprend ; en français → arabe, c'est l'arabe qui n'est pas traduit.

**Si de vrais sous-titres existent, prenez-les.** Ils sont faits par des humains, qui ont vu l'épisode en
entier, connaissent les personnages et ont eu le temps de réfléchir. Ici, une machine traduit à la volée
ce qu'elle entend, en une seconde et demie : c'est très utile pour suivre l'histoire, ce n'est pas un
travail de traducteur.

*[English summary below.](#english-summary)*

## Comment ça marche

```
Box Android TV (Freebox…) ─ son de l'appli qui joue ─► Mac
Mac : détecteur de voix (Silero) → reconnaissance de l'arabe (Cohere Transcribe, version dialectale)
      → traduction (Aya Expanse 8B, secours NLLB) → texte français
Mac ─ texte ─► Box : le sous-titre s'affiche par-dessus la vidéo
```

| Étape | Outil | Temps |
|---|---|---|
| Son télé → Mac (Wi-Fi) | appli Android `tele/` | ≈ 0,02 s |
| Attendre la fin du bout de phrase | découpage aux pauses | 0,9 à 1,8 s |
| Arabe entendu → texte arabe | Cohere Transcribe Arabic affiné sur les dialectes | ≈ 0,2 s |
| Texte arabe → français | Aya Expanse 8B (llama.cpp) | ≈ 0,6 s |

Mesuré sur un MacBook Pro M1 Pro 16 Go et une Freebox Player POP, sur une chaîne syrienne :
un mot s'affiche en moyenne **1,3 à 1,5 s** après avoir été dit.

Il existe aussi un **mode Mac** (vidéo lue sur le Mac, YouTube…) : mêmes moteurs (Cohere, Aya, glossaire),
mais l'image et le son sont rejoués avec **15 s de différé**, ce qui laisse le temps de tout traduire et
donne des sous-titres **pile à l'heure**. Voir [docs/MODE-EMPLOI.md](docs/MODE-EMPLOI.md).

## Le décalage, honnêtement

Le sous-titre n'apparaît pas en même temps que la parole. Mesures en direct sur une chaîne syrienne
(MacBook Pro M1 Pro 16 Go, décembre 2026) :

| Mesure | Médiane | Cas lents (1 sur 10) |
|---|---|---|
| **Un mot dit → le même mot traduit à l'écran** | **1,3 à 1,5 s** | ≈ 1,8 à 2 s |
| Fin de la parole → sous-titre à l'écran | 0,8 à 0,9 s | ≈ 1,4 s |

D'où vient ce délai :

| Part | Temps | Pourquoi |
|---|---|---|
| Attendre la fin du bout de phrase | ≈ 1 s (0,9 à 1,8 s) | on ne peut pas traduire un mot pas encore prononcé ; des morceaux plus courts (≤ 1 s) donnent des bouts de 1-2 mots, mal traduits |
| Reconnaissance (Cohere) | ≈ 0,2 s | |
| Traduction (Aya) | ≈ 0,6 s | modèle de 8 milliards de paramètres sur la puce du Mac |
| Transport télé ↔ Mac | ≈ 0,02 s | négligeable |

Les dialogues très rapides, la musique ou les scènes de foule restent plus difficiles : la traduction y est
parfois confuse.

**Vous savez faire mieux ? Les contributions sont les bienvenues** (issues et pull requests). Pistes connues,
pas encore abouties ici :
- une reconnaissance **en flux** qui écrit pendant que la personne parle (essayé : Voxtral Realtime, trop lent
  sur un M1 Pro) ;
- traduire la phrase **avant qu'elle soit finie**, puis corriger (essayé : Aya n'a pas le temps de faire les deux) ;
- un traducteur plus petit mais aussi juste qu'Aya sur le syrien (essayés : Tiny Aya, Gemma, NLLB : plus rapides,
  moins justes) ;
- un Mac plus puissant (M3/M4 Pro ou Max) devrait déjà réduire la part reconnaissance + traduction.

## Ce qu'il faut

- Un **Mac Apple Silicon** (M1 ou plus récent), **16 Go de mémoire** conseillés, ≈ 30 Go libres
  pendant l'installation (≈ 15 Go ensuite).
- Pour la télé : une **box Android TV** (essayé sur Freebox Player POP) sur le même Wi-Fi, avec le
  débogage réseau (ADB) activé pour installer l'appli. Les applis qui interdisent la capture du son
  (Netflix…) ne fonctionnent pas.
- [Homebrew](https://brew.sh).

## Installer

```bash
git clone https://github.com/maxencev-72/sous-titres-arabe-francais.git ~/SousTitresSyrie
```

```bash
~/SousTitresSyrie/installer.sh --tele
```

Le script installe les outils (llama.cpp, whisper.cpp, transcribe.cpp), télécharge les modèles
(≈ 25 Go, une seule fois) et construit les applis Mac **SousTitres** et **SousTitres Télé**.
Le dossier doit être `~/SousTitresSyrie` (chemins fixes). Puis, pour la télé :

```bash
~/SousTitresSyrie/tele/construire.sh <adresse-IP-de-la-télé>:5555
```

## Utiliser sur le Mac (vidéo lue sur le Mac : YouTube, Shahid dans le navigateur…)

1. Lancer la vidéo, en plein écran de préférence.
2. Cliquer sur **SousTitres** (Dock ou Applications). Au premier lancement, macOS demande l'autorisation
   d'*enregistrer l'écran et l'audio système* : c'est ce qui permet d'entendre le son de la vidéo.
3. Après ≈ 20 s, l'image revient **avec 15 s de différé** et les sous-titres tombent pile au bon moment.
   Le sens (arabe → français ou français → arabe) se choisit par clic droit sur l'icône du Dock.
4. Arrêter : **⌃⌥Q**, ou re-cliquer sur l'icône du Dock.

Hors plein écran, le sous-titre se place au-dessus du Dock. Les plateformes protégées (Netflix…) donnent
une image noire quand on la filme : l'outil le voit et passe alors en direct, sans différé.

## Utiliser sur la télé

1. Sur le Mac : cliquer sur **SousTitres Télé** (dans Applications). Le Mac doit rester allumé,
   sur le même Wi-Fi. Les modèles se chargent en ≈ 20 s.
2. Sur la télé : ouvrir la tuile **SousTitres FR** et choisir **Arabe syrien → Français**,
   **Français → Arabe** ou **Éteindre**.
3. Revenir dans l'appli de la série.

Les sous-titres s'affichent comme ceux de YouTube : une bande sombre par ligne, et les lignes remontent
quand une nouvelle réplique arrive, la fin de la précédente restant au-dessus pour suivre la conversation.

Rien ne démarre tout seul : on allume quand on veut, on éteint depuis la tuile.

## Sécurité

- Les modèles tournent en local et n'écoutent que sur le Mac lui-même (127.0.0.1).
- La télé et le Mac sont **appairés** par un jeton secret, `jeton-appairage.txt`, créé au premier
  `tele/construire.sh` et intégré à l'appli télé. Il n'est jamais publié (`.gitignore`).
  Défi-réponse HMAC-SHA256 à la connexion, puis chaque message est signé avec une clé propre à la
  séance et porte un numéro qui augmente toujours : un autre appareil du Wi-Fi ne peut ni recevoir
  le son, ni afficher du texte sur la télé, ni renvoyer un ancien message qu'il aurait intercepté.
- Changer de jeton : supprimer `jeton-appairage.txt`, relancer `tele/construire.sh`, puis
  `./sous-titres --construire`.

## Régler

- **`reglages-tele.txt`** (pris en compte en 3 s, sans relancer) : hauteur des sous-titres
  (`position`), découpage (`max`, `min`, `pause`), moteur de reconnaissance (`asr=cohere` ou `whisper`).
- **`glossaire.txt`** (pris en compte en 3 s) : mots que la traduction rate (plats, prénoms d'une série…),
  une ligne par mot : `بشاميل|بشامال = béchamel`. Quand le mot est entendu, Aya reçoit l'indice.
- Journaux de chaque séance : `journaux/` (utile pour comprendre une mauvaise traduction).

Le détail des réglages et de tous les essais (moteurs comparés, chiffres) est dans
[docs/MODE-EMPLOI.md](docs/MODE-EMPLOI.md).

## Limites connues

- Les scènes de foule, la musique forte ou un débit très rapide donnent encore des phrases confuses.
- Aya invente parfois un peu sur les bouts de phrase très courts, et ajoute parfois un « Hé, » de trop
  (elle a sans doute pris l'habitude de dire oui chaque fois qu'on lui demande de traduire).
- Un prénom rare peut être traduit par son sens : l'ajouter au glossaire. Sinon, Nour devient « lumière »
  et la scène prend une tournure mystique inattendue.
- Les expressions syriennes sont un sport de combat : تقبرني (« que tu m'enterres ») veut dire « mon chéri ».
  L'outil le sait ; personne ne vous menace.
- Le mode télé n'a été essayé que sur une Freebox Player POP.
- Le détecteur de langue a été réglé sur une chaîne syrienne (aucune réplique prise à tort pour du français)
  et des voix françaises de synthèse ; pas encore sur un vrai épisode de Bab al-Hara, où les officiers
  ont souvent l'accent.

## Modèles utilisés et licences

Le **code** de ce dépôt est sous licence MIT. Les **modèles** ne sont pas dans le dépôt : l'installateur
les télécharge depuis Hugging Face, chacun sous sa propre licence.

| Modèle | Rôle | Licence |
|---|---|---|
| [oddadmix/cohere-transcribe-arabic-07-2026-dialectal](https://huggingface.co/oddadmix/cohere-transcribe-arabic-07-2026-dialectal) | reconnaissance de l'arabe dialectal | Apache 2.0 |
| [CohereLabs Cohere Transcribe Arabic](https://huggingface.co/handy-computer/cohere-transcribe-arabic-07-2026-gguf) (GGUF) | modèle de base | Apache 2.0 |
| [Silero VAD](https://huggingface.co/handy-computer/silero-vad-v6.2-gguf) | détecteur de voix | MIT |
| [VoxLingua107 ECAPA](https://huggingface.co/handy-computer/lang-id-voxlingua107-ecapa-gguf) (SpeechBrain) | détecteur de langue (arabe ou français) | Apache 2.0 |
| [Aya Expanse 8B](https://huggingface.co/bartowski/aya-expanse-8b-GGUF) (Cohere Labs) | traduction | **CC-BY-NC 4.0 (non commercial)** |
| [NLLB-200 600M](https://huggingface.co/JustFrederik/nllb-200-distilled-600M-ct2-int8) (Meta) | traduction de secours | **CC-BY-NC 4.0 (non commercial)** |
| [Whisper large-v3-turbo](https://huggingface.co/ggerganov/whisper.cpp) (OpenAI) | mode Mac, secours | MIT |

À cause d'Aya et de NLLB, l'ensemble est réservé à un **usage personnel, non commercial**.

Outils : [llama.cpp](https://github.com/ggml-org/llama.cpp), [whisper.cpp](https://github.com/ggml-org/whisper.cpp),
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp).

## English summary

Live **French subtitles for Levantine Arabic (Syrian, Lebanese) TV**, and French → Arabic the other way,
running entirely on an Apple Silicon Mac (offline, free). An Android TV box sends the audio of the
playing app to the Mac over Wi-Fi; the Mac runs Silero VAD → Cohere Transcribe Arabic (dialect fine-tune)
→ Aya Expanse 8B translation, and sends the text back as an overlay. TV and Mac are paired with a
shared secret (HMAC-signed handshake and messages). A Mac-only mode replays the screen 15 s late
so subtitles are perfectly in sync. About 1.5 s from speech to subtitle
on an M1 Pro. Text only, no DRM circumvention. Install with `installer.sh` (clone into `~/SousTitresSyrie`).
Code under MIT; Aya and NLLB models are CC-BY-NC, so personal non-commercial use only.
Documentation is in French.
