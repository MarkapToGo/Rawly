#!/bin/zsh
# Builds for iOS and macOS and runs the engine tests, all at the same time. Prints only problems and the result.
cd "${0:A:h}/.." || exit 1
source scripts/xcode.sh
mkdir -p build
run() { local name=$1; shift; "$@" > "build/$name.log" 2>&1; print $? > "build/$name.status"; }
run mac xcodebuild -project Rawly.xcodeproj -scheme Rawly -destination 'platform=macOS' -derivedDataPath build/dd-mac CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual build &
run ios xcodebuild -project Rawly.xcodeproj -scheme Rawly -destination 'generic/platform=iOS' -derivedDataPath build/dd-ios CODE_SIGNING_ALLOWED=NO build &
# Optimized, because the picture tests compute a lot: many times faster than a debug build.
run test swift test -c release -Xswiftc -enable-testing --package-path Packages/RawlyEngine --scratch-path build/engine-release &
wait
failed=0
for name in mac ios test; do
  sed $'s/\e\\[[0-9;]*m//g' "build/$name.log" | grep -E "(error|warning): |recorded an issue|Test run with" | grep -v "appintentsmetadataprocessor" | sort -u | cut -c1-300
  code=$(<"build/$name.status"); print "$name: $([[ $code == 0 ]] && print ok || print FAILED)"; [[ $code == 0 ]] || failed=1
done
exit $failed
