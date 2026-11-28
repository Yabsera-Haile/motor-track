#!/usr/bin/env bash
# Builds the release APKs into dist/, the only way they should be built.
#
#   tools/release.sh            build a new release (version code must be above the last one)
#   tools/release.sh --rebuild  build the last release again (same version code allowed)
#
# Why: phones only install an update whose version code is higher than the one
# they have. Since 0.8.0 the APKs are built with --split-per-abi, which makes the
# version code 1000 x ABI + build number (armeabi-v7a 1014, arm64-v8a 2014 for
# 0.8.0+14). A build without --split-per-abi would be numbered just 15, which
# phones on 2014 refuse as a downgrade. So this script always splits, and checks
# the arm64 version code against tools/last-release-version-code.
#
# It also refuses to build from uncommitted code, with a Flutter version other
# than the one in .fvmrc, or without the signing key, and it checks every APK
# is signed with the team's key and contains the app code.
set -euo pipefail

# The team's upload key (CN=Motor Track). Every release must be signed with it.
CERT_SHA256=3c897929ae062dd94a47593dfcaabf79e95fa929a1979efc098cbc08cdfcf457

die() { echo "release: $*" >&2; exit 1; }

rebuild=false
case "${1:-}" in
  "") ;;
  --rebuild) rebuild=true ;;
  *) die "unknown option $1 (use --rebuild to build the last release again)" ;;
esac

root=$(git rev-parse --show-toplevel)
cd "$root"

# 1. Committed code only, so every APK matches a commit.
[ -z "$(git status --porcelain)" ] || die "commit or stash your changes first (git status is not clean)"

# 2. The pinned Flutter version.
want_flutter=$(sed -n 's/.*"flutter": *"\([^"]*\)".*/\1/p' .fvmrc)
have_flutter=$(cd app && flutter --version 2>/dev/null | sed -n 's/^Flutter \([0-9.]*\).*/\1/p' | head -1)
[ "$have_flutter" = "$want_flutter" ] || die "Flutter $want_flutter is pinned in .fvmrc, but this PC has ${have_flutter:-none}"

# 3. Files that stay on the build PC.
for f in app/android/key.properties app/android/app/upload-keystore.jks app/android/app/google-services.json app/env/prod.json; do
  [ -f "$f" ] || die "$f is missing (see the README, Building a release)"
done

# 4. Version: higher than the last release, and shown the same in Settings.
version=$(sed -n 's/^version: *\([^ ]*\).*/\1/p' app/pubspec.yaml)
name=${version%+*}
build=${version#*+}
[[ "$name" != "$version" && "$build" =~ ^[0-9]+$ ]] || die "pubspec.yaml version '$version' must look like 0.8.0+14"
grep -q "Motor Track $name " app/lib/ui/settings_screen.dart || die "settings_screen.dart doesn't show version $name"
code=$((2000 + build))   # arm64-v8a, the highest of the two phone ABIs
last=$(tr -dc '0-9' < tools/last-release-version-code)
if (( code < last )); then
  die "version code $code is below the last release ($last). Raise the build number in pubspec.yaml."
elif (( code == last )) && ! $rebuild; then
  die "version code $code was already released. Raise the build number in pubspec.yaml, or pass --rebuild to build it again."
fi

# 5. Build.
# Android SDK: ANDROID_HOME, else the default place on Windows (Git Bash).
sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
if [ -z "$sdk" ] && [ -n "${LOCALAPPDATA:-}" ]; then sdk="$(cygpath -u "$LOCALAPPDATA")/Android/Sdk"; fi
bt=$(ls -d "$sdk"/build-tools/* 2>/dev/null | sort -V | tail -1)
[ -n "$bt" ] || die "Android SDK build-tools not found; set ANDROID_HOME"
apksigner="$bt/apksigner"; [ -f "$apksigner" ] || apksigner="$bt/apksigner.bat"
aapt2="$bt/aapt2"; [ -f "$aapt2" ] || aapt2="$bt/aapt2.exe"
(cd app && flutter build apk --release --split-per-abi --dart-define-from-file=env/prod.json)

# 6. Check every APK, then copy it to dist/.
out=app/build/app/outputs/flutter-apk
mkdir -p dist
for abi in armeabi-v7a:1 arm64-v8a:2 x86_64:4; do
  a=${abi%:*}
  apk=$out/app-$a-release.apk
  [ -f "$apk" ] || die "$apk was not built"
  want=$(( ${abi#*:} * 1000 + build ))
  badging=$("$aapt2" dump badging "$apk")
  got=$(sed -n "s/.*versionCode='\([0-9]*\)'.*/\1/p" <<< "$badging" | head -1)
  [ "$got" = "$want" ] || die "$a has version code $got, expected $want"
  certs=$("$apksigner" verify --print-certs "$apk")
  [[ "$certs" == *"SHA-256 digest: $CERT_SHA256"* ]] || die "$a is not signed with the team's key"
  files=$(unzip -l "$apk")
  [[ "$files" == *"lib/$a/libapp.so"* ]] || die "$a has no app code (lib/$a/libapp.so); delete app/.dart_tool/flutter_build and build again"
  cp "$apk" "dist/motor-track-$name-$a-release.apk"
done
(cd dist && sha256sum motor-track-"$name"-*.apk > "motor-track-$name.sha256")

# 7. Record the release so the next one has to be higher.
if (( code > last )); then
  echo "$code" > tools/last-release-version-code
  echo "release: recorded $code in tools/last-release-version-code. Commit it with this release."
fi
echo "release: $name ($code) is in dist/. Phones: motor-track-$name-arm64-v8a-release.apk (older 32-bit phones: armeabi-v7a)."
