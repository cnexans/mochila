#!/usr/bin/env bash
# Creates the throwaway test AVD `lecturas_e2e` (docs/SPEC.md «Tests and Make targets») with avdmanager, from the
# same system image as Libreta's `libreta_e2e`, when it is missing. Never touches other AVDs or physical devices.
#
#   create-avd.sh            (ANDROID_HOME defaults to ~/Library/Android/sdk)
set -euo pipefail
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
avdmanager="$sdk/cmdline-tools/latest/bin/avdmanager"
avd_home="${ANDROID_AVD_HOME:-$HOME/.android/avd}"
name="lecturas_e2e"
if [ -f "$avd_home/$name.ini" ]; then echo "$name ya existe"; exit 0; fi
[ -x "$avdmanager" ] || avdmanager="$(command -v avdmanager || true)"
[ -n "$avdmanager" ] && [ -x "$avdmanager" ] || { echo "No está avdmanager (ni en $sdk/cmdline-tools ni en el PATH)" >&2; exit 1; }
export ANDROID_SDK_ROOT="$sdk" ANDROID_HOME="$sdk" SKIP_JDK_VERSION_CHECK=1
# A Homebrew avdmanager looks for the SDK beside its own files unless told where the SDK's tools are.
export AVDMANAGER_OPTS="${AVDMANAGER_OPTS:-} -Dcom.android.sdkmanager.toolsdir=$sdk/tools"
image="$(sed -n 's/^image.sysdir.1=//p' "$avd_home/libreta_e2e.avd/config.ini" 2>/dev/null | sed 's#/$##; s#/#;#g')"
[ -n "$image" ] || { echo "No encuentro la imagen de libreta_e2e; indicá IMAGE='system-images;android-34;google_apis;arm64-v8a'" >&2; image="${IMAGE:?}"; }
device="$(sed -n 's/^hw.device.name=//p' "$avd_home/libreta_e2e.avd/config.ini" 2>/dev/null || true)"
echo "Creando $name con $image${device:+ ($device)}"
echo no | "$avdmanager" create avd -n "$name" -k "$image" ${device:+-d "$device"}
# Same data partition and RAM as libreta_e2e (imports keep a free-space margin).
cfg="$avd_home/$name.avd/config.ini"
if [ -f "$cfg" ]; then
	grep -q '^disk.dataPartition.size=' "$cfg" && sed -i '' 's/^disk.dataPartition.size=.*/disk.dataPartition.size=6G/' "$cfg" || echo 'disk.dataPartition.size=6G' >>"$cfg"
	grep -q '^hw.ramSize=' "$cfg" && sed -i '' 's/^hw.ramSize=.*/hw.ramSize=4096/' "$cfg" || echo 'hw.ramSize=4096' >>"$cfg"
	sed -i '' 's#^image.sysdir.1=sdk/#image.sysdir.1=#' "$cfg"
	grep -q '^hw.keyboard=' "$cfg" && sed -i '' 's/^hw.keyboard=.*/hw.keyboard=yes/' "$cfg" || echo 'hw.keyboard=yes' >>"$cfg"
fi
