#!/bin/bash
# 云湖客户端一键打包(无证书 ad-hoc 构建)。
#
# 直接调 bazel 二进制,绕开 Make.py 的 SHA 校验 bug(本机 Intel 黑苹果,
# versions.json 的 bazel checksum 是 arm64 的,Make.py 会删掉 x86_64 版本)。
# 产物为 ad-hoc 签名 IPA(entitlements 仅 application-identifier + get-task-allow),
# 供 LiveContainer 重签侧载。
#
# 用法:
#   scripts/yunhu-build.sh                # 默认 debug_arm64,产物拷到桌面
#   scripts/yunhu-build.sh debug_arm64    # 显式指定配置
#   scripts/yunhu-build.sh --no-desktop   # 不拷到桌面,只构建
#
# 缓存:--disk_cache 指向 ~/telegram-bazel-cache,不清。

set -euo pipefail

cd "$(dirname "$0")/.."

# ---- 配置 ----
CONFIG="debug_arm64"
COPY_TO_DESKTOP=true
for arg in "$@"; do
  case "$arg" in
    --no-desktop) COPY_TO_DESKTOP=false ;;
    debug_arm64|debug_sim_arm64|release_arm64) CONFIG="$arg" ;;
    *) echo "未知参数: $arg (支持 debug_arm64 / debug_sim_arm64 / release_arm64 / --no-desktop)"; exit 1 ;;
  esac
done

case "$CONFIG" in
  debug_arm64)      ARCH="arm64"        ;;
  debug_sim_arm64)  ARCH="sim_arm64"     ;;
  release_arm64)    ARCH="arm64"        ;;
  *) echo "未知配置: $CONFIG (支持 debug_arm64 / debug_sim_arm64 / release_arm64)"; exit 1 ;;
esac

BAZEL="./build-input/bazel-8.4.2-darwin-x86_64"
CACHE_DIR="${HOME}/telegram-bazel-cache"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
OUTPUT_IPA="bazel-bin/Telegram/Telegram.ipa"

echo "=========================================="
echo " 云湖打包  配置=$CONFIG  arch=$ARCH  buildNumber=$BUILD_NUMBER"
echo "=========================================="

# 环境:需要 DEVELOPER_DIR(已在 ~/.zshrc 设置,但 bash 默认不 source,此处兜底)。
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

# 生成 build-input/configuration-repository(无证书模式)。
# 复刻 Make.py 的 resolve_configuration 最小逻辑:写 WORKSPACE/MODULE.bazel/BUILD +
# variables.bzl(从 appstore-configuration.json 读字段)。provisioning 留空(无证书)。
# yunhu-clean.sh 会删掉它,每次 build 前重生成。
CONFIG_REPO="build-input/configuration-repository"
CONFIG_JSON="build-system/appstore-configuration.json"
mkdir -p "$CONFIG_REPO/provisioning"
: > "$CONFIG_REPO/WORKSPACE"
printf 'module(\n    name = "build_configuration",\n)\n' > "$CONFIG_REPO/MODULE.bazel"
: > "$CONFIG_REPO/BUILD"
python3 - "$CONFIG_JSON" "$CONFIG_REPO/variables.bzl" << 'PYEOF'
import json, sys
cfg = json.load(open(sys.argv[1]))
# 无证书 ad-hoc:aps_environment 留空(Telegram/BUILD 里 disableProvisioningProfiles 时不校验)。
out = [
    f'telegram_bazel_path = "./build-input/bazel-8.4.2-darwin-x86_64"',
    f'telegram_use_xcode_managed_codesigning = False',
    f'telegram_bundle_id = "{cfg["bundle_id"]}"',
    f'telegram_api_id = "{cfg["api_id"]}"',
    f'telegram_api_hash = "{cfg["api_hash"]}"',
    f'telegram_team_id = "{cfg["team_id"]}"',
    f'telegram_app_center_id = "{cfg["app_center_id"]}"',
    f'telegram_is_internal_build = "{cfg["is_internal_build"]}"',
    f'telegram_is_appstore_build = "{cfg["is_appstore_build"]}"',
    f'telegram_appstore_id = "{cfg["appstore_id"]}"',
    f'telegram_app_specific_url_scheme = "{cfg["app_specific_url_scheme"]}"',
    f'telegram_premium_iap_product_id = "{cfg["premium_iap_product_id"]}"',
    f'telegram_aps_environment = ""',
    f'telegram_enable_siri = {str(cfg["enable_siri"]) if cfg["enable_siri"] else "False"}',
    f'telegram_enable_icloud = {str(cfg["enable_icloud"]) if cfg["enable_icloud"] else "False"}',
    f'telegram_enable_watch = True',
]
open(sys.argv[2], 'w').write('\n'.join(out) + '\n')
PYEOF

# 应用 rules_apple 本地 patch(无证书 ad-hoc 构建:device 构建且无
# provisioning_profile 时不再 fail,允许产出未签名 IPA 供 LiveContainer 重签)。
# 幂等:已 apply 则 git apply --check 失败,跳过。
PATCH="build-system/patches/rules_apple/ad-hoc-codesign.patch"
RULES_APPLE="build-system/bazel-rules/rules_apple"
if git -C "$RULES_APPLE" apply --check "$PWD/$PATCH" 2>/dev/null; then
  git -C "$RULES_APPLE" apply "$PWD/$PATCH"
  echo "已应用 rules_apple ad-hoc patch"
fi

"$BAZEL" build \
  --disk_cache="$CACHE_DIR" \
  -c dbg --ios_multi_cpus="$ARCH" --watchos_cpus=arm64_32 \
  --features=swift.use_global_module_cache --verbose_failures \
  --curses=no --show_timestamps \
  --@build_bazel_rules_swift//swift:copt="-j" \
  --@build_bazel_rules_swift//swift:copt="4" \
  --define=buildNumber="$BUILD_NUMBER" \
  --//Telegram:disableProvisioningProfiles \
  --jobs=6 --local_ram_resources=1024 \
  //Telegram:Telegram

echo ""
echo "构建完成: $OUTPUT_IPA"

if [[ "$COPY_TO_DESKTOP" == "true" ]]; then
  TS=$(date +%Y%m%d_%H%M%S)
  DEST="${HOME}/Desktop/云湖-${CONFIG}-${TS}.ipa"
  cp "$OUTPUT_IPA" "$DEST"
  # 保留最近 5 个桌面 IPA,其余清理。
  ls -t "${HOME}/Desktop"/云湖-*.ipa 2>/dev/null | tail -n +6 | while read -r f; do rm -f "$f"; done
  echo "已拷贝到桌面: $DEST"

  # 拷贝到 SMB 共享(smb://192.168.0.107/MacDebug)的 ipa 文件夹,供设备直接取。
  SMB_IPA="/Volumes/MacDebug/ipa"
  if [[ -d "$SMB_IPA" ]]; then
    cp "$OUTPUT_IPA" "$SMB_IPA/云湖-${CONFIG}-${TS}.ipa"
    echo "已拷贝到 SMB: $SMB_IPA/云湖-${CONFIG}-${TS}.ipa"
  else
    echo "SMB 未挂载($SMB_IPA 不存在),跳过 SMB 拷贝"
  fi
fi
