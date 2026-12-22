#!/bin/zsh
# Builds Spine and puts it on the iPhone or iPad plugged into this Mac.
#
#   ios/tools/install-on-iphone.sh
#
# Before the first run:
#   1. Xcode > Settings > Accounts: add your Apple Account (a free one works).
#   2. Plug the iPhone in, unlock it and tap Trust.
#   3. On the iPhone: Settings > Privacy & Security > Developer Mode, turn it
#      on and let it restart.
#
# The first time Spine opens on the phone, iOS asks you to trust the
# developer: Settings > General > VPN & Device Management > your Apple
# Account > Trust. With a free account, iOS keeps the app for 7 days; run
# this again to renew it.
#
# Options, as environment variables:
#   TEAM=ABCDE12345           the team to sign with, if you have more than one
#   SPINE_ID=com.you.spine    other identifiers, if com.cnxluc.spine is taken
#   DEVICE=<identifier>       which iPhone or iPad, if more than one is connected
set -euo pipefail

here=${0:A:h}
ios=${here:h}
spine_id=${SPINE_ID:-com.cnxluc.spine}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

say() { print -P "%F{cyan}▸%f $*"; }
fail() { print -P "%F{red}✗%f $*" >&2; exit 1; }

# The team: the one asked for, or the only one Xcode knows.
team=${TEAM:-}
if [[ -z $team ]]; then
  defaults export com.apple.dt.Xcode "$work/xcode.plist" 2>/dev/null || true
  if [[ -f $work/xcode.plist ]]; then
    # Xcode's settings hold dates and data, which JSON can't, so read the
    # plist as it is.
    team=$(python3 - "$work/xcode.plist" <<'EOF'
import plistlib, sys
try:
    with open(sys.argv[1], 'rb') as file:
        data = plistlib.load(file)
except Exception:
    sys.exit()
teams = []
for entries in (data.get('IDEProvisioningTeamByIdentifier') or {}).values():
    for entry in entries:
        if entry.get('teamID') and entry['teamID'] not in teams:
            teams.append(entry['teamID'])
print(teams[0] if len(teams) == 1 else ' '.join(teams))
EOF
)
  fi
fi
[[ -z $team ]] && fail "Xcode has no team for your Apple Account yet. Add the account in Xcode > Settings > Accounts, open ios/Spine.xcodeproj and choose your team under Signing & Capabilities once, then run this again."
[[ $team == *" "* ]] && fail "Xcode knows several teams ($team). Choose one: TEAM=<one of them> $0"
say "Signing with team $team"

# The iPhone or iPad: the one asked for, or the only one connected.
device=${DEVICE:-}
device_kind="device"
if [[ -z $device ]]; then
  xcrun devicectl list devices --json-output "$work/devices.json" >/dev/null 2>&1 || true
  found=$(python3 - "$work/devices.json" <<'EOF'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))['result']['devices']
except Exception:
    sys.exit()
paired = [d for d in devices
          if d.get('hardwareProperties', {}).get('deviceType') in ('iPhone', 'iPad')
          and d.get('connectionProperties', {}).get('pairingState') == 'paired']
if len(paired) == 1:
    print(f"{paired[0]['identifier']}|{paired[0].get('hardwareProperties', {}).get('deviceType', 'device')}")
elif len(paired) > 1:
    print(' '.join(d['identifier'] for d in paired))
EOF
)
  if [[ $found == *"|"* ]]; then
    device=${found%%|*}
    device_kind=${found#*|}
  else
    device=$found
  fi
fi
[[ -z $device ]] && fail "No paired iPhone or iPad found. Plug it in, unlock it, tap Trust, and turn on Developer Mode."
[[ $device == *" "* ]] && fail "Several devices are connected. Choose one: DEVICE=<identifier> $0"
say "Installing on $device_kind $device"

# A free account can't sign Associated Domains, which opens Spine links in the
# app, so this build does without: the share extension's entitlements are the
# app's others.
say "Building Spine (this takes a minute or two the first time)"
xcodebuild \
  -project "$ios/Spine.xcodeproj" \
  -scheme Spine \
  -configuration Release \
  -destination "id=$device" \
  -derivedDataPath "$ios/build/device" \
  -allowProvisioningUpdates \
  -allowProvisioningDeviceRegistration \
  DEVELOPMENT_TEAM="$team" \
  SPINE_ID="$spine_id" \
  CODE_SIGN_ENTITLEMENTS=ShareExtension/SpineShare.entitlements \
  build 2>&1 | tee "$work/build.log" | grep -E "error:|warning: .*(provision|sign)|BUILD (SUCCEEDED|FAILED)" || true
mkdir -p "$ios/build/device" && cp "$work/build.log" "$ios/build/device/last-build.log"
grep -q "BUILD SUCCEEDED" "$work/build.log" || {
  if grep -q "doesn't match the entitlements file's value for the com.apple.security.application-groups" "$work/build.log"; then
    fail "Apple hasn't registered Spine's App Group for your team yet. In Xcode, open ios/Spine.xcodeproj; for the Spine and SpineShare targets, under Signing & Capabilities, choose your team and tick group.$spine_id under App Groups. Then run this again."
  fi
  if grep -qiE "not available|already in use|cannot be registered|failed to register" "$work/build.log"; then
    fail "Apple won't give out the identifier $spine_id. Run again with your own, for example: SPINE_ID=com.${USER}.spine $0"
  fi
  fail "The build failed. The log is in $ios/build/device/last-build.log"
}

app="$ios/build/device/Build/Products/Release-iphoneos/Spine.app"
say "Copying Spine to the $device_kind"
xcrun devicectl device install app --device "$device" "$app" >/dev/null
say "Opening Spine"
if ! xcrun devicectl device process launch --device "$device" "$spine_id" >/dev/null 2>&1; then
  print "  If the $device_kind says the developer isn't trusted: Settings > General > VPN & Device Management > your Apple Account > Trust, then open Spine."
fi
print -P "%F{green}✓%f Spine is on your $device_kind."
