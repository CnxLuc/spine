#!/bin/zsh
# Type-checks the UI tests (ios/SpineUITests) against XCTest with the target's
# settings, on a Mac whose Xcode lacks the iOS platform. Run it from the
# checkout's root. Prints any errors and warnings, then UITEST TYPECHECK PASSED
# or UITEST TYPECHECK FAILED; the exit code matches.
#
#   ios/tools/typecheck-ui-tests.sh
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
platform="$(xcode-select -p)/Platforms/iPhoneOS.platform/Developer"
out=$(xcrun swiftc -typecheck -sdk "$sdk" -target arm64-apple-ios26.0 -swift-version 6 \
  -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances \
  -F "$platform/Library/Frameworks" -I "$platform/usr/lib" ios/SpineUITests/*.swift 2>&1)
code=$?
print -r -- "$out" | grep -E "error:|warning:"
if (( code )); then print "UITEST TYPECHECK FAILED"; exit 1; fi
print "UITEST TYPECHECK PASSED"
