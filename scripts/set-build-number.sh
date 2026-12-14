#!/bin/bash
# 编译时把 CFBundleVersion 写成「当前提交在主线上的提交数」，各分支不再手改 build 号。
# 发版只从 main 发，所以线上 build 号单调递增；工作区有未提交改动时照样用当前提交数。
# 内嵌的扩展（灵动岛）也写成同一个号：不一致 TestFlight 会报 90473。
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"
n=$(git rev-list --count --first-parent HEAD 2>/dev/null || echo 1)
plist="${TARGET_BUILD_DIR}/${INFOPLIST_PATH}"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "$plist"
if [ -n "${DWARF_DSYM_FOLDER_PATH:-}" ] && [ -f "${DWARF_DSYM_FOLDER_PATH}/${DWARF_DSYM_FILE_NAME:-x}/Contents/Info.plist" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "${DWARF_DSYM_FOLDER_PATH}/${DWARF_DSYM_FILE_NAME}/Contents/Info.plist" || true
fi
# 内嵌的手表 App：build 号不跟着涨，手表上已装的旧版就不会被更新（系统按版本号判断）
for w in "${TARGET_BUILD_DIR}/${WRAPPER_NAME:-x}/Watch/"*.app; do
  [ -f "$w/Info.plist" ] || continue
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "$w/Info.plist"
  if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
    codesign -f -s "$EXPANDED_CODE_SIGN_IDENTITY" --preserve-metadata=identifier,entitlements,requirements,flags "$w"
  fi
done
for ex in "${TARGET_BUILD_DIR}/${WRAPPER_NAME:-x}/PlugIns/"*.appex; do
  [ -f "$ex/Info.plist" ] || continue
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $n" "$ex/Info.plist"
  # 改了 Info.plist 扩展原签名就失效：有签名身份时按原样重签
  if [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ] && [ "${CODE_SIGNING_ALLOWED:-YES}" = YES ]; then
    codesign -f -s "$EXPANDED_CODE_SIGN_IDENTITY" --preserve-metadata=identifier,entitlements,requirements,flags "$ex"
  fi
done
echo "build 号 = $n"
