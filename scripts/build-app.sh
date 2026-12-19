#!/bin/zsh
# 构建「KuUu companion.app」（中文系统显示为「KuUu 远程伴侣」，「UUDisplay Signing」证书签名）。
# 用法：scripts/build-app.sh [--install]；CI 可通过 VERSION / RELEASE_VERSION 传入标签版本。
# 对外名称已改，内部标识：Bundle ID com.r0n9.kuuudisplay（辅助功能授权按它识别）、
# 可执行文件 UUDisplay / UUDisplayWatchdog、配置目录与日志文件名保持不变
# 固定证书签名后，签名要求不随每次构建变化，升级后「辅助功能」等授权可保留（ad-hoc 签名每次都会失效）
# --install：复制到 /Applications 并启动
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.2.0}"
# 对外发布标识包含 fork 维护者；macOS 标准版本字段使用纯数字。
RELEASE_VERSION="${RELEASE_VERSION:-${VERSION}-r0n9}"
if [[ ! "$VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ||
      ! "$RELEASE_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$' ||
      "${RELEASE_VERSION%%[-+]*}" != "$VERSION" ]]; then
  echo '❌ VERSION 必须是 x.y.z，RELEASE_VERSION 必须使用同一版本，可附加维护者、预发布或构建标识' >&2
  exit 2
fi
APP_NAME="KuUu companion"
APP="build/$APP_NAME.app"
LEGACY_APP="/Applications/UUDisplay.app"   # 改名前的安装位置
SIGN_IDENTITY="${SIGN_IDENTITY:-UUDisplay Signing}"
SIGN_KEYCHAIN="${SIGN_KEYCHAIN:-}"

# SIGN_IDENTITY=- 表示 ad-hoc 签名（没有证书时从源码构建用；每次构建后辅助功能授权会失效）
# 不用 -v：自签证书未加入系统信任设置时仍可用于 codesign，只要出现在签名身份列表中即可。
CODESIGN_KEYCHAIN_ARGS=()
FIND_IDENTITY_ARGS=(-p codesigning)
if [[ -n "$SIGN_KEYCHAIN" ]]; then
  CODESIGN_KEYCHAIN_ARGS=(--keychain "$SIGN_KEYCHAIN")
  FIND_IDENTITY_ARGS+=("$SIGN_KEYCHAIN")
fi
if [[ "$SIGN_IDENTITY" != "-" ]] && ! security find-identity "${FIND_IDENTITY_ARGS[@]}" | grep -Fq "\"$SIGN_IDENTITY\""; then
  echo "❌ 钥匙串中找不到代码签名证书「$SIGN_IDENTITY」；没有证书可用 SIGN_IDENTITY=- 改为 ad-hoc 签名" >&2
  exit 1
fi

swift build -c release --build-system native --product UUDisplay
BIN="$(swift build -c release --build-system native --show-bin-path)/UUDisplay"

rm -rf "$APP" "build/UUyc companion.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/UUDisplay"
# 看门狗用独立文件名，避免 killall/pkill UUDisplay 时连同看门狗一起结束
cp "$BIN" "$APP/Contents/MacOS/UUDisplayWatchdog"
# PermissionFlow 资源包（本地化文案等），放 Contents/Resources 供 PermissionFlowResources 查找
cp -R "$(dirname "$BIN")/PermissionFlow_PermissionFlow.bundle" "$APP/Contents/Resources/"
# 功能导览配图（TourKit 从 Bundle.main 的 Resources 根目录按文件名查找）
cp Assets/Tour/*.png "$APP/Contents/Resources/"
# App 图标与菜单栏模板图（见 Assets/AppIcon/README.md）
cp Assets/AppIcon/AppIcon.icns Assets/AppIcon/MenuBarIconTemplate.png Assets/AppIcon/MenuBarIconTemplate@2x.png "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.r0n9.kuuudisplay</string>
  <key>CFBundleDevelopmentRegion</key><string>zh_CN</string>
  <key>CFBundleLocalizations</key><array><string>zh-Hans</string><string>en</string></array>
  <key>CFBundleName</key><string>KuUu companion</string>
  <key>CFBundleDisplayName</key><string>KuUu companion</string>
  <key>LSHasLocalizedDisplayName</key><true/>
  <key>CFBundleExecutable</key><string>UUDisplay</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>UUDisplayReleaseVersion</key><string>${RELEASE_VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
# 看门狗 LaunchAgent 由 App 运行时写入 ~/Library/LaunchAgents 并用 launchctl 加载（见 WatchdogAgent）
# 本地化名称：中文系统显示「KuUu 远程伴侣」，其他语言显示「KuUu companion」
mkdir -p "$APP/Contents/Resources/zh-Hans.lproj" "$APP/Contents/Resources/en.lproj"
printf '"CFBundleDisplayName" = "KuUu 远程伴侣";\n"CFBundleName" = "KuUu 远程伴侣";\n' > "$APP/Contents/Resources/zh-Hans.lproj/InfoPlist.strings"
printf '"CFBundleDisplayName" = "KuUu companion";\n"CFBundleName" = "KuUu companion";\n' > "$APP/Contents/Resources/en.lproj/InfoPlist.strings"

# 先签内嵌的看门狗可执行文件，再签整个 App
codesign --force --sign "$SIGN_IDENTITY" "${CODESIGN_KEYCHAIN_ARGS[@]}" --identifier com.r0n9.kuuudisplay.watchdog "$APP/Contents/MacOS/UUDisplayWatchdog"
codesign --force --sign "$SIGN_IDENTITY" "${CODESIGN_KEYCHAIN_ARGS[@]}" --identifier com.r0n9.kuuudisplay "$APP"
codesign --verify --strict --deep "$APP"
echo "签名要求：$(codesign -d -r- "$APP" 2>&1 | tr '\n' ' ')"
echo "✅ 已生成 $APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x UUDisplay 2>/dev/null && sleep 1 || true
  pkill -x UUDisplayWatchdog 2>/dev/null || true
  rm -rf "$LEGACY_APP" "/Applications/UUyc companion.app" "/Applications/$APP_NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$APP_NAME.app"
  echo "✅ 已安装到 /Applications 并启动"
fi
