#!/usr/bin/env bash
# 把 build-apk-feed.sh 产出的 packages/<device>/ 推送到 gh-pages 分支（GitHub Pages）。
# 三设备并行构建时各自只写自己的 packages/<device>/，重试时重新取远端最新状态再落盘。
#
# 依赖环境变量：GITHUB_WORKSPACE, DEVICE, FEED_OUT, SOURCE_REF
set -euo pipefail

DEVICE="${DEVICE:?DEVICE 必填}"
FEED_OUT="${FEED_OUT:?FEED_OUT 必填}"
SRC="${FEED_OUT}/${DEVICE}"
[ -f "$SRC/packages.adb" ] || { echo "::error::缺少 ${SRC}/packages.adb" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git -C "$WORK" init -q -b gh-pages
git -C "$WORK" remote add origin "$(git -C "$GITHUB_WORKSPACE" remote get-url origin)"

# 每次都从远端最新 gh-pages 起点落盘，避免并发构建互相覆盖
for i in 1 2 3 4 5; do
  git -C "$WORK" fetch -q origin gh-pages 2>"$WORK/fetch.err" || {
    echo "::warning::fetch gh-pages 第 $i 次失败: $(sed 's#https://[^@]*@#https://***@#g' "$WORK/fetch.err" | tail -2 | tr '\n' ' ')"
    continue
  }
  git -C "$WORK" checkout -q -B gh-pages origin/gh-pages
  mkdir -p "$WORK/packages"
  rm -rf "$WORK/packages/$DEVICE"
  cp -a "$SRC" "$WORK/packages/$DEVICE"
  cp -f "$FEED_OUT/public-key.pem" "$WORK/public-key.pem"
  git -C "$WORK" add -A
  if git -C "$WORK" diff --cached --quiet; then
    echo "APK feed 无变化，跳过推送"
    exit 0
  fi
  git -C "$WORK" -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -q -m "chore(apk-feed): ${DEVICE} @ ${SOURCE_REF:-unknown}"
  if git -C "$WORK" push -q origin HEAD:refs/heads/gh-pages 2>"$WORK/push.err"; then
    echo "APK feed 已发布: https://kikoch.github.io/Openwrt-Actions/packages/${DEVICE}/packages.adb"
    exit 0
  fi
  echo "::warning::push 第 $i 次失败，重试: $(sed 's#https://[^@]*@#https://***@#g' "$WORK/push.err" | tail -2 | tr '\n' ' ')"
done

echo "::error::APK feed 推送失败（5 次重试）" >&2
exit 1
