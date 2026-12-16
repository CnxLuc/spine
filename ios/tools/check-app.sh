#!/bin/zsh
# Checks a built Spine for what App Store Connect needs before it is uploaded:
# the reader, a privacy manifest in the app and in its share extension, iPhone
# and iPad support with all four iPad orientations, and the same version and
# build number in both.
#
#   ios/tools/check-app.sh <Spine.xcarchive or Spine.app> [build number]
#
# Prints each problem and exits with 1 if there is one.
set -uo pipefail

target=${1:?Usage: check-app.sh <Spine.xcarchive or Spine.app> [build number]}
expected=${2:-}
app=$target
[[ $target == *.xcarchive ]] && app=$target/Products/Applications/Spine.app
share=$app/PlugIns/SpineShare.appex
problems=0

problem() { print -u2 "✗ $*"; problems=$((problems + 1)); }
value() { plutil -extract "$2" raw -o - "$1/Info.plist" 2>/dev/null; }
family() { plutil -extract UIDeviceFamily json -o - "$1/Info.plist" 2>/dev/null | tr -d ' \n'; }

[[ -d $app ]] || { problem "No Spine.app at $app"; exit 1; }
[[ -d $share ]] || problem "No share extension at $share"

for file in Web/sync.html Web/sync.js Web/reader.html Web/reader.js Web/reader.css Web/prompts.json Web/fonts/Newsreader.ttf; do
  [[ -s $app/$file ]] || problem "Spine.app has no $file: the reader didn't reach the app"
done
for bundle in $app $share; do
  manifest=$bundle/PrivacyInfo.xcprivacy
  if [[ ! -f $manifest ]]; then
    problem "${bundle:t} has no PrivacyInfo.xcprivacy (ITMS-91053)"
  elif ! plutil -convert json -o - "$manifest" 2>/dev/null | grep -q '"NSPrivacyAccessedAPICategoryUserDefaults"'; then
    problem "${bundle:t}'s PrivacyInfo.xcprivacy doesn't declare why it uses UserDefaults (ITMS-91053)"
  fi
  [[ $(family $bundle) == "[1,2]" ]] || problem "${bundle:t} is built for device families $(family $bundle), not iPhone and iPad [1,2]"
done

ipad_orientations=$(plutil -extract 'UISupportedInterfaceOrientations~ipad' json -o - "$app/Info.plist" 2>/dev/null || true)
for orientation in UIInterfaceOrientationPortrait UIInterfaceOrientationPortraitUpsideDown UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight; do
  [[ $ipad_orientations == *\"$orientation\"* ]] || problem "Spine.app is missing $orientation in UISupportedInterfaceOrientations~ipad (ITMS-90474)"
done

[[ $(value $app ITSAppUsesNonExemptEncryption) == false ]] || problem "Spine.app doesn't say it uses no non-exempt encryption, so TestFlight would hold each build for export compliance"

version=$(value $app CFBundleShortVersionString)
build=$(value $app CFBundleVersion)
[[ $(value $share CFBundleShortVersionString) == $version ]] || problem "The share extension's version $(value $share CFBundleShortVersionString) differs from the app's $version"
[[ $(value $share CFBundleVersion) == $build ]] || problem "The share extension's build $(value $share CFBundleVersion) differs from the app's $build"
[[ -z $expected || $build == $expected ]] || problem "Spine.app is build $build, not $expected"

if (( problems )); then
  print -u2 "$problems problem(s) in $target"
  exit 1
fi
print "✓ Spine $version ($build) has its reader, both privacy manifests and supports iPhone and iPad"
