#!/bin/bash
# Construit et installe l'appli télé « SousTitres FR » (Freebox / Android TV) : ./construire.sh [IP:5555]
set -e
cd "$(dirname "$0")"
SDK=/opt/homebrew/share/android-commandlinetools; BT=$SDK/build-tools/34.0.0; JAR=$SDK/platforms/android-34/android.jar
export JAVA_HOME=/opt/homebrew/opt/openjdk@17; export PATH="$JAVA_HOME/bin:$PATH"
rm -rf build && mkdir -p build/res build/classes build/dex
$BT/aapt2 compile --dir res -o build/res/res.zip
$BT/aapt2 link -I $JAR --manifest AndroidManifest.xml -o build/base.apk build/res/res.zip --java build/gen --auto-add-overlay
# Appairage : jeton secret partagé avec le Mac (créé une fois, jamais publié). Le Mac lit le même fichier.
JETON_F=../jeton-appairage.txt
[ -s "$JETON_F" ] || { (umask 077; openssl rand -hex 32 > "$JETON_F"); echo "Nouveau jeton d'appairage : $(cd .. && pwd)/jeton-appairage.txt"; }
JETON=$(tr -dc '0-9a-f' < "$JETON_F")
[ ${#JETON} -ge 32 ] || { echo "jeton-appairage.txt invalide"; exit 1; }
mkdir -p build/gen/fr/local/soustitres
printf 'package fr.local.soustitres;\n// généré par construire.sh — ne pas publier\nfinal class Jeton { static final String JETON = "%s"; }\n' "$JETON" > build/gen/fr/local/soustitres/Jeton.java
javac -nowarn -Xlint:-options -source 8 -target 8 -bootclasspath $JAR -classpath $JAR -d build/classes $(find src build/gen -name '*.java')
$BT/d8 --min-api 26 --lib $JAR --output build/dex $(find build/classes -name '*.class')
cp build/base.apk build/non-aligne.apk && (cd build/dex && zip -q ../non-aligne.apk classes.dex)
$BT/zipalign -f 4 build/non-aligne.apk build/aligne.apk
# mot de passe de la clé de signature : tiré au hasard à la création, gardé dans cle-mdp.txt (jamais publié)
[ -f cle.jks ] || { (umask 077; openssl rand -hex 16 > cle-mdp.txt); }
[ -s cle-mdp.txt ] || { echo "cle-mdp.txt manquant (mot de passe de cle.jks)"; exit 1; }
export MDP=$(cat cle-mdp.txt)
[ -f cle.jks ] || keytool -genkeypair -keystore cle.jks -storepass:env MDP -keypass:env MDP -alias st -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=SousTitres" >/dev/null 2>&1
$BT/apksigner sign --ks cle.jks --ks-pass env:MDP --out SousTitresFR.apk build/aligne.apk
echo "APK prête : $(pwd)/SousTitresFR.apk"
if [ -n "$1" ]; then
  adb -s "$1" install -r SousTitresFR.apk
  adb -s "$1" shell appops set fr.local.soustitres SYSTEM_ALERT_WINDOW allow
  adb -s "$1" shell pm grant fr.local.soustitres android.permission.RECORD_AUDIO
  adb -s "$1" shell appops set fr.local.soustitres PROJECT_MEDIA allow
  echo "Installée sur $1 (sous-titres éteints : cliquer sur la tuile SousTitres FR pour les allumer)"
fi
