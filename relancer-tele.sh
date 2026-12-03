#!/bin/bash
# Relance propre de « SousTitres Télé » après une modification du code (quitte, reconstruit, relance une seule fois).
# Quitter par l'identifiant d'appli : le nom contient un « é » que pkill ne retrouve pas toujours.
osascript -e 'quit app id "fr.local.soustitres.tele"' 2>/dev/null
for i in $(seq 30); do lsof -tiTCP:5006 -sTCP:LISTEN >/dev/null || break; sleep 0.5; done
# serveurs restés orphelins (ancienne instance tuée brutalement)
pkill -f "whisper-server.*--port 817[89]"; pkill -f "cohere-serveur.py"; pkill -f "nllb-serveur.py"; pkill -f "llama-server.*--port 8186"
sleep 1
"$(dirname "$0")/sous-titres" --construire 2>&1 | tail -1
open "/Applications/SousTitres Télé.app"
for i in $(seq 20); do lsof -tiTCP:5006 -sTCP:LISTEN >/dev/null && { echo "SousTitres Télé relancé"; exit 0; }; sleep 0.5; done
echo "SousTitres Télé ne répond pas : relancer à la main depuis le Dock"; exit 1
