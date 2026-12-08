#!/bin/zsh
# Type-checks all of Spine for iPhone's Swift, the app and the share
# extension, on a Mac whose Xcode lacks the iOS platform and so can't build.
# Prints every error and warning, then TYPECHECK PASSED or TYPECHECK FAILED;
# the exit code matches.
#
#   ios/tools/typecheck.sh [checkout]      # from the checkout's root by default
set -u
root=${1:-$PWD}
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
dev=$(xcode-select -p)
flags=(-typecheck -sdk "$sdk" -target arm64-apple-ios26.0 -swift-version 6
  -default-isolation MainActor
  -enable-upcoming-feature NonisolatedNonsendingByDefault
  -enable-upcoming-feature InferIsolatedConformances
  -plugin-path "$dev/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins"
  -plugin-path "$dev/Platforms/iPhoneOS.platform/Developer/usr/lib/swift/host/plugins")
broken=0
check() {
  local name=$1; shift
  print "== $name"
  local out
  out=$(xcrun swiftc $flags -module-name $name "$@" 2>&1)
  local code=$?
  print -r -- "$out" | grep -E "error:|warning:"
  (( code != 0 )) && broken=1
}
check Spine $root/ios/Spine/**/*.swift $root/ios/Shared/*.swift
check SpineShare -parse-as-library $root/ios/ShareExtension/*.swift $root/ios/Shared/*.swift
if (( broken )); then print "TYPECHECK FAILED"; exit 1; fi
print "TYPECHECK PASSED"
