#!/bin/bash
# Installe tout ce dont SousTitres a besoin sur un Mac Apple Silicon (M1 ou plus récent, 16 Go de mémoire conseillés).
# ≈ 25 Go à télécharger (une seule fois), ≈ 15 Go sur le disque une fois terminé. Peut être relancé sans risque :
# chaque étape déjà faite est sautée.
#   ./installer.sh            → tout installer
#   ./installer.sh --tele     → en plus, les outils pour construire l'appli de la télé (Android TV)
set -e
D="$(cd "$(dirname "$0")" && pwd)"
if [ "$D" != "$HOME/SousTitresSyrie" ]; then
  echo "Le dossier doit être ~/SousTitresSyrie (les chemins sont fixes). Par exemple :"
  echo "  git clone https://github.com/maxencev-72/sous-titres-arabe-francais.git ~/SousTitresSyrie"
  exit 1
fi
[ "$(uname -m)" = "arm64" ] || { echo "Il faut un Mac Apple Silicon (M1, M2, M3, M4…)."; exit 1; }
command -v brew >/dev/null || { echo "Installer d'abord Homebrew : https://brew.sh"; exit 1; }
cd "$D"; mkdir -p modeles journaux asr-essais/silero asr-essais/cohere-arabic/gguf asr-essais/cohere-dialectal asr-essais/langid

echo "== 1/6 Outils (llama.cpp, whisper.cpp, cmake, uv, python 3.11)"
brew install llama.cpp whisper-cpp cmake uv python@3.11
if [ "$1" = "--tele" ]; then
  brew install openjdk@17 android-platform-tools
  brew install --cask android-commandlinetools
  # la licence du SDK Android s'affiche : la lire et l'accepter soi-même
  sdkmanager --sdk_root=/opt/homebrew/share/android-commandlinetools "platforms;android-34" "build-tools;34.0.0"
fi

echo "== 2/6 Environnements Python"
[ -x asr-essais/venv-convert/bin/python ] || {
  uv venv -q -p 3.12 asr-essais/venv-convert
  uv pip install -q -p asr-essais/venv-convert/bin/python torch gguf safetensors sentencepiece numpy huggingface_hub; }
[ -x nllb-env/bin/python ] || {
  /opt/homebrew/opt/python@3.11/bin/python3.11 -m venv nllb-env
  nllb-env/bin/pip install -q ctranslate2 sentencepiece; }
PY=asr-essais/venv-convert/bin/python
telecharger() {   # telecharger <dépôt Hugging Face> <dossier> [fichiers…]
  local depot="$1" dossier="$2"; shift 2
  "$PY" -I -c 'import sys; from huggingface_hub import snapshot_download as s
a = sys.argv[3:] or None
s(sys.argv[1], local_dir=sys.argv[2], allow_patterns=a)' "$depot" "$dossier" "$@"
}

echo "== 3/6 transcribe.cpp (moteur de Cohere Transcribe, compilé pour la puce du Mac)"
if [ ! -f asr-essais/transcribe.cpp/build/src/libtranscribe.dylib ]; then
  [ -d asr-essais/transcribe.cpp ] || git clone -q https://github.com/handy-computer/transcribe.cpp.git asr-essais/transcribe.cpp
  (cd asr-essais/transcribe.cpp && git checkout -q f88d1ce661eca0d85a7dfb80be8a6c9edb63375f \
    && cmake -B build -DCMAKE_BUILD_TYPE=Release -DTRANSCRIBE_BUILD_SHARED=ON -DTRANSCRIBE_BUILD_TOOLS=ON -DTRANSCRIBE_BUILD_TESTS=OFF >/dev/null \
    && cmake --build build -j 6 >/dev/null)
fi
[ -x asr-essais/venv-transcribe/bin/python3 ] || {
  uv venv -q -p 3.12 asr-essais/venv-transcribe
  uv pip install -q -p asr-essais/venv-transcribe/bin/python numpy
  uv pip install -q -p asr-essais/venv-transcribe/bin/python --no-deps ./asr-essais/transcribe.cpp/bindings/python; }

echo "== 4/6 Modèles de reconnaissance vocale"
# Détecteur de voix Silero (MIT)
[ -f asr-essais/silero/silero-vad-v6.2-F32.gguf ] || telecharger handy-computer/silero-vad-v6.2-gguf asr-essais/silero silero-vad-v6.2-F32.gguf
# Cohere Transcribe Arabic (Apache 2.0) : sert de gabarit à la conversion et de modèle « base »
G=asr-essais/cohere-arabic/gguf/cohere-transcribe-arabic-07-2026-Q8_0.gguf
[ -f "$G" ] || telecharger handy-computer/cohere-transcribe-arabic-07-2026-gguf asr-essais/cohere-arabic/gguf cohere-transcribe-arabic-07-2026-Q8_0.gguf
# Version affinée sur les dialectes arabes (oddadmix, Apache 2.0) : téléchargée (8 Go), convertie, puis allégée en 8 bits
Q=asr-essais/cohere-dialectal/cohere-dialectal-v1-Q8_0.gguf
if [ ! -f "$Q" ]; then
  telecharger oddadmix/cohere-transcribe-arabic-07-2026-dialectal asr-essais/cohere-dialectal/src
  (cd asr-essais && venv-convert/bin/python -I ../scripts/convert_cohere_ft.py cohere-dialectal/src \
      cohere-arabic/gguf/cohere-transcribe-arabic-07-2026-Q8_0.gguf cohere-dialectal/cohere-dialectal-v1-BF16.gguf)
  asr-essais/transcribe.cpp/build/bin/transcribe-quantize asr-essais/cohere-dialectal/cohere-dialectal-v1-BF16.gguf "$Q" --quant Q8_0
  rm -f asr-essais/cohere-dialectal/cohere-dialectal-v1-BF16.gguf asr-essais/cohere-dialectal/src/model.safetensors
fi
# Détecteur de langue VoxLingua107 (Apache 2.0, 27 Mo) : une réplique déjà dans la langue de l'écran n'est pas traduite
L=asr-essais/langid/lang-id-voxlingua107-ecapa-Q8_0.gguf
[ -f "$L" ] || telecharger handy-computer/lang-id-voxlingua107-ecapa-gguf asr-essais/langid lang-id-voxlingua107-ecapa-Q8_0.gguf
# Whisper (MIT) : utilisé par le mode Mac et en secours (asr=whisper)
[ -f modeles/ggml-large-v3-turbo-q8_0.bin ] || curl -L --fail -o modeles/ggml-large-v3-turbo-q8_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q8_0.bin
[ -f modeles/ggml-silero-v5.1.2.bin ] || curl -L --fail -o modeles/ggml-silero-v5.1.2.bin \
  https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin

echo "== 5/6 Modèles de traduction (licence non commerciale : usage personnel uniquement)"
# Aya Expanse 8B (Cohere Labs, CC-BY-NC 4.0), traducteur principal
[ -f modeles/aya-expanse-8b-Q4_K_M.gguf ] || telecharger bartowski/aya-expanse-8b-GGUF modeles aya-expanse-8b-Q4_K_M.gguf
# NLLB-200 600M (Meta, CC-BY-NC 4.0), traducteur de secours
[ -f modeles/nllb-600M-ct2/model.bin ] || {
  telecharger JustFrederik/nllb-200-distilled-600M-ct2-int8 modeles/nllb-600M-ct2
  telecharger facebook/nllb-200-distilled-600M modeles/nllb-600M-ct2 sentencepiece.bpe.model; }

echo "== 6/6 Construction des applis Mac (SousTitres et SousTitres Télé, dans /Applications)"
./sous-titres --construire
if [ "$1" = "--tele" ]; then
  echo "Pour l'appli de la télé : activer le débogage réseau (ADB) sur la box, puis"
  echo "  tele/construire.sh <adresse-IP-de-la-télé>:5555"
fi
echo "Installation terminée. Mode d'emploi : README.md"
