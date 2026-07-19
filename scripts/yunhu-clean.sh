#!/bin/bash
# 云湖构建清理:删除全部构建产物与中间目录,但保留缓存。
#
# 清理范围:
#   bazel-bin / bazel-out / bazel-testlogs        —— 构建产物与中间产物
#   build-input/configuration-repository          —— 构建期生成的配置仓库(每次 build 重生成)
#   bazel 输出基目录的 symlinks(bazel-bin/out/testlogs 是指向上面的软链)
#   __pycache__                                   —— Make.py 的 python 缓存
#
# 不清理:
#   ~/telegram-bazel-cache  —— 远端/磁盘缓存(保留,下次增量复用)
#   build-input/bazel-8.4.2-darwin-x86_64         —— bazel 二进制本体
#
# 用法: scripts/yunhu-clean.sh

set -euo pipefail
cd "$(dirname "$0")/.."

# 停掉可能在跑的 bazel server,避免清理占用中的文件。
if pgrep -f "bazel.*build|bazel.*server" >/dev/null 2>&1; then
  echo "发现 bazel 进程,先停止 bazel server..."
  ./build-input/bazel-8.4.2-darwin-x86_64 shutdown 2>/dev/null || true
  pkill -f "swift-frontend" 2>/dev/null || true
  pkill -f "process-wrapper" 2>/dev/null || true
  sleep 2
fi

echo "清理构建产物(保留缓存 ~/telegram-bazel-cache)..."

rm -rf bazel-bin bazel-out bazel-testlogs
rm -rf build-input/configuration-repository
rm -rf build-system/Make/__pycache__

echo "完成。"
