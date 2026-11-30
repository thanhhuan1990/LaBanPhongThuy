#!/bin/bash
# Build bản iOS release (.ipa) để upload lên App Store Connect.
# Chạy trên máy Mac có Xcode + CocoaPods: ./scripts/release_ios.sh
set -euo pipefail
cd "$(dirname "$0")/.."

if grep -q "TODO_ADMOB_IOS_APP_ID" ios/Runner/Info.plist; then
  echo "❌ Chưa điền AdMob App ID iOS (GADApplicationIdentifier) trong ios/Runner/Info.plist" >&2
  exit 1
fi

version=$(grep "^version:" pubspec.yaml | awk '{print $2}')

flutter clean
flutter pub get
(cd ios && pod install --repo-update || pod update)
flutter build ipa --release

ipa=$(ls build/ios/ipa/*.ipa | head -1)
cp "$ipa" ~/Downloads/LaBanPhongThuy-"$version".ipa
echo "✅ ~/Downloads/LaBanPhongThuy-$version.ipa — upload bằng Transporter hoặc: open build/ios/archive/Runner.xcarchive"
