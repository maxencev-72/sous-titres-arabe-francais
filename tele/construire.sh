#!/bin/bash
# Construit et installe l'appli télé « SousTitres FR » (Freebox / Android TV) : ./construire.sh [IP:5555]
set -e
cd "$(dirname "$0")"
SDK=/opt/homebrew/share/android-commandlinetools; BT=$SDK/build-tools/34.0.0; JAR=$SDK/platforms/android-34/android.jar
export JAVA_HOME=/opt/homebrew/opt/openjdk@17; export PATH="$JAVA_HOME/bin:$PATH"
rm -rf build && mkdir -p build/res build/classes build/dex
$BT/aapt2 compile --dir res -o build/res/res.zip
$BT/aapt2 link -I $JAR --manifest AndroidManifest.xml -o build/base.apk build/res/res.zip --java build/gen --auto-add-overlay
javac -nowarn -Xlint:-options -source 8 -target 8 -bootclasspath $JAR -classpath $JAR -d build/classes $(find src build/gen -name '*.java')
$BT/d8 --min-api 26 --lib $JAR --output build/dex $(find build/classes -name '*.class')
cp build/base.apk build/non-aligne.apk && (cd build/dex && zip -q ../non-aligne.apk classes.dex)
$BT/zipalign -f 4 build/non-aligne.apk build/aligne.apk
[ -f cle.jks ] || keytool -genkeypair -keystore cle.jks -storepass soustitres -keypass soustitres -alias st -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=SousTitres" >/dev/null 2>&1
$BT/apksigner sign --ks cle.jks --ks-pass pass:soustitres --out SousTitresFR.apk build/aligne.apk
echo "APK prête : $(pwd)/SousTitresFR.apk"
if [ -n "$1" ]; then
  adb -s "$1" install -r SousTitresFR.apk
  adb -s "$1" shell appops set fr.local.soustitres SYSTEM_ALERT_WINDOW allow
  adb -s "$1" shell pm grant fr.local.soustitres android.permission.RECORD_AUDIO
  adb -s "$1" shell appops set fr.local.soustitres PROJECT_MEDIA allow
  echo "Installée sur $1 (sous-titres éteints : cliquer sur la tuile SousTitres FR pour les allumer)"
fi
