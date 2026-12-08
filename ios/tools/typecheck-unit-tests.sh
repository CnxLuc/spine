#!/bin/zsh
# Type-checks the unit tests (ios/SpineTests) on a Mac whose Xcode lacks the
# iOS platform. It builds Spine as a module for testing, as Xcode does for
# @testable import, then checks the tests against it and XCTest with the test
# target's settings. Run it from the checkout's root. Prints any errors and
# warnings, then UNIT TEST TYPECHECK PASSED or UNIT TEST TYPECHECK FAILED; the
# exit code matches.
#
#   ios/tools/typecheck-unit-tests.sh
set -u
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
dev=$(xcode-select -p)
platform="$dev/Platforms/iPhoneOS.platform/Developer"
module=$(mktemp -d)
trap 'rm -rf $module' EXIT
common=(-sdk "$sdk" -target arm64-apple-ios26.0 -swift-version 6
  -enable-upcoming-feature NonisolatedNonsendingByDefault
  -enable-upcoming-feature InferIsolatedConformances
  -plugin-path "$dev/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/host/plugins"
  -plugin-path "$platform/usr/lib/swift/host/plugins")
out=$(xcrun swiftc $common -default-isolation MainActor -enable-testing -emit-module \
  -emit-module-path $module/Spine.swiftmodule -module-name Spine ios/Spine/**/*.swift ios/Shared/*.swift 2>&1)
if (( $? )); then print -r -- "$out" | grep -E "error:"; print "UNIT TEST TYPECHECK FAILED"; exit 1; fi
out=$(xcrun swiftc $common -typecheck -default-isolation nonisolated -I $module \
  -F "$platform/Library/Frameworks" -I "$platform/usr/lib" -module-name SpineTests ios/SpineTests/*.swift 2>&1)
code=$?
print -r -- "$out" | grep -E "error:|warning:"
if (( code )); then print "UNIT TEST TYPECHECK FAILED"; exit 1; fi
print "UNIT TEST TYPECHECK PASSED"
