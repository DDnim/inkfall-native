#!/bin/bash
# 从已提交的代码打一个能分发的 DMG：build/release/Inkfall-<版本>.dmg（＋ .sha256）。
# 版本号写在 project.yml 的 MARKETING_VERSION。只打包，不发布；发布见 README「发版」。
#
# 在 /private/tmp 下克隆再构建：Swift 会把源码的绝对路径编进二进制，
# 在家目录里构建就会把这台 Mac 的用户名一起发出去。
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
fail() { echo "package: $*" >&2; exit 1; }

[ -z "$(git status --porcelain)" ] || fail "有没提交的改动，先提交"
version="$(sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml)"
[ -n "$version" ] || fail "project.yml 里没有 MARKETING_VERSION"
identity="Inkfall Dev Signing"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

work="$(mktemp -d /private/tmp/inkfall-package.XXXXXX)"
trap 'rm -rf "$work"' EXIT
git clone -q --no-hardlinks . "$work/src"
cd "$work/src"
xcodegen generate -q
echo "构建 ${version}（Release，arm64）…"
xcodebuild -project InkfallNative.xcodeproj -scheme InkfallNative -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$work/dd" \
  ARCHS=arm64 CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  build >"$work/build.log" 2>&1 || { tail -40 "$work/build.log" >&2; fail "构建失败"; }

app="$work/dmg/Inkfall.app"
mkdir -p "$work/dmg"
ditto "$work/dd/Build/Products/Release/Inkfall.app" "$app"

# 许可证跟着 App 走（自己的 AGPL，加上编进来的依赖）
licenses="$app/Contents/Resources/Licenses"
mkdir -p "$licenses"
cp LICENSE "$licenses/Inkfall.txt"
for dep in "$work"/dd/SourcePackages/checkouts/*/; do
  file="$(find "$dep" -maxdepth 1 -iname 'LICENSE*' | head -1)"
  [ -n "$file" ] || fail "$(basename "$dep") 没有许可证文件"
  cp "$file" "$licenses/$(basename "$dep").txt"
done
strip -S -x "$app/Contents/MacOS/Inkfall"
codesign --force --options runtime --timestamp=none --sign "$identity" \
  --entitlements App/Inkfall.entitlements "$app"

# 发出去之前要成立的事
codesign --verify --strict "$app" || fail "签名不对"
# 先存成变量再比：grep -q 提前退出会让 pipefail 误判
signed="$(codesign -d --entitlements - "$app" 2>/dev/null)"
[[ "$signed" == *com.apple.security.device.audio-input* ]] || fail "少了麦克风的 entitlement"
built="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")"
[ "$built" = "$version" ] || fail "App 里的版本是 ${built}，不是 $version"
if grep -rqaF -e "$(id -un)" -e "$(id -F)" "$app"; then fail "App 里有这台 Mac 的用户名"; fi

cp scripts/first-open.txt "$work/dmg/README.txt"
ln -s /Applications "$work/dmg/Applications"
out="$root/build/release"
mkdir -p "$out"
dmg="$out/Inkfall-$version.dmg"
rm -f "$dmg"
hdiutil create -quiet -volname "Inkfall $version" -srcfolder "$work/dmg" -fs HFS+ -format UDZO "$dmg"
hdiutil verify -quiet "$dmg" || fail "DMG 校验不过"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" | tee "$(basename "$dmg").sha256")
echo "$dmg"
