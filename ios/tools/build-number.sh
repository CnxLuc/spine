#!/bin/zsh
# Prints a build number for an upload: the date and time in UTC, such as
# 20261203.729 for 07:29 on 3 December 2026. App Store Connect needs a higher
# number for every upload of version 1.0. Its two parts are whole numbers
# without leading zeros, so they compare the way the time does.
#
#   ios/tools/build-number.sh
set -euo pipefail
stamp=$(date -u +%Y%m%d.%H%M)
print "${stamp%%.*}.$((10#${stamp#*.}))"
