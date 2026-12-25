#!/usr/bin/env bash
# 在 macOS + Xcode 环境下将 QuickAssetSetter.xcodeproj 归档并导出 IPA
# 用法：
#   chmod +x build_ipa.sh
#   ./build_ipa.sh [DEVELOPMENT_TEAM_ID] [BUNDLE_ID]
# 示例：
#   ./build_ipa.sh ABCDE12345 cn.edatahub.assetsetter
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
TEAM="${1:-}"
BUNDLE_ID="${2:-cn.edatahub.assetsetter}"
PROJECT="$ROOT/QuickAssetSetter.xcodeproj"
SCHEME="QuickAssetSetter"
BUILD_DIR="$ROOT/build"
ARCHIVE="$BUILD_DIR/QuickAssetSetter.xcarchive"
EXPORT_DIR="$BUILD_DIR/ipa"
EXPORT_PLIST="$BUILD_DIR/ExportOptions.plist"

mkdir -p "$BUILD_DIR"

if [ -n "$TEAM" ]; then
    sed -i '' "s/DEVELOPMENT_TEAM = \"\";/DEVELOPMENT_TEAM = \"$TEAM\";/g" "$PROJECT/project.pbxproj"
    sed -i '' "s/PRODUCT_BUNDLE_IDENTIFIER = cn.edatahub.assetsetter;/PRODUCT_BUNDLE_IDENTIFIER = $BUNDLE_ID;/g" "$PROJECT/project.pbxproj"
    METHOD="app-store"
    SIGNING_STYLE="Automatic"
else
    METHOD="development"
    SIGNING_STYLE="Automatic"
fi

cat > "$EXPORT_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>$METHOD</string>
    <key>signingStyle</key>
    <string>$SIGNING_STYLE</string>
    <key>stripSwiftSymbols</key>
    <true/>
    <key>compileBitcode</key>
    <false/>
    <key>uploadSymbols</key>
    <false/>
</dict>
</plist>
EOF

xcodebuild -project "$PROJECT" -scheme "$SCHEME" -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" clean archive

xcodebuild -exportArchive -archivePath "$ARCHIVE" \
    -exportOptionsPlist "$EXPORT_PLIST" -exportPath "$EXPORT_DIR"

echo "IPA 已生成: $EXPORT_DIR/QuickAssetSetter.ipa"
