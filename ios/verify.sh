#!/usr/bin/env bash
# Shared by the read-only checks and release job. Run from ios/ on a macOS runner.
set -euo pipefail

xcode-select -p
xcodebuild -version
xcodegen generate
test -d BuckMe.xcodeproj

xcrun simctl list devices available --json > "$RUNNER_TEMP/devices.json"
SIM_ID=$(python3 - "$RUNNER_TEMP/devices.json" <<'PY'
import json, re, sys
with open(sys.argv[1]) as file:
    devices = json.load(file)["devices"]
candidates = []
for runtime, group in devices.items():
    match = re.search(r"\.iOS-(\d+(?:-\d+)*)$", runtime)
    if not match:
        continue
    os_version = tuple(map(int, match[1].split("-")))
    for device in group:
        name = device["name"]
        if os_version < (17,) or not device["isAvailable"] or not name.startswith("iPhone"):
            continue
        number = re.search(r"iPhone (\d+)", name)
        candidates.append((os_version, name == "iPhone 16 Pro", int(number[1]) if number else 0,
                           "Pro" in name, device["udid"]))
if not candidates:
    sys.exit("当前 Xcode 没有可用的 iOS 17 或更高版本 iPhone 模拟器")
print(max(candidates)[-1])
PY
)
xcodebuild test -project BuckMe.xcodeproj -scheme BuckMeApp \
  -destination "platform=iOS Simulator,id=$SIM_ID" CODE_SIGNING_ALLOWED=NO \
  -parallel-testing-enabled NO -resultBundlePath "$RUNNER_TEMP/BuckMeTests.xcresult"
xcrun xcresulttool get test-results summary --path "$RUNNER_TEMP/BuckMeTests.xcresult" |
  jq -e '.passedTests > 0 and .failedTests == 0'

xcodebuild build -project BuckMe.xcodeproj -scheme BuckMeApp \
  -sdk iphoneos -configuration Release \
  CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  MARKETING_VERSION="${BUCKME_VERSION:-1.0.$GITHUB_RUN_NUMBER}" CURRENT_PROJECT_VERSION="$GITHUB_RUN_NUMBER" \
  CONFIGURATION_BUILD_DIR="$(pwd)/build/Release-iphoneos"
stage="$RUNNER_TEMP/buckme-stage"
app="$stage/Payload/BuckMeApp.app"
widget="$app/PlugIns/BuckMeWidget.appex"
mkdir -p "$stage/Payload"
ditto --norsrc build/Release-iphoneos/BuckMeApp.app "$app"
for bundle in "$widget" "$app"; do
  name=$(basename "$bundle")
  target=${name%.*}
  info="$bundle/Info.plist"
  plutil -lint "$info"
  test "$(plutil -extract CFBundleSupportedPlatforms.0 raw -o - "$info")" = iPhoneOS
  executable=$(plutil -extract CFBundleExecutable raw -o - "$info")
  test -x "$bundle/$executable"
  xcrun lipo "$bundle/$executable" -verify_arch arm64
  test ! -e "$bundle/embedded.mobileprovision"
  # A certificate-free ad-hoc seal carries the entitlements SideStore reads when re-signing.
  codesign --force --sign - --timestamp=none --entitlements "$target/$target.entitlements" "$bundle"
  codesign --display --entitlements - --xml "$bundle" > "$stage/$target.entitlements"
done
codesign --verify --deep --strict "$app"
COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent "$stage/Payload" "$GITHUB_WORKSPACE/BuckMe.ipa"
unzip -tq "$GITHUB_WORKSPACE/BuckMe.ipa"
