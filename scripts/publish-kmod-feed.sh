#!/usr/bin/env bash
# 把 build-kmod-feed.sh 产出的 kmod 索引推送到 gh-pages 分支的 kmod/<device>/。
# kmod 与当次内核 vermagic 强绑定，每次编译都整目录原子替换，避免新旧混装。
#
# 依赖环境变量：GITHUB_WORKSPACE, DEVICE, KMOD_FEED_OUT, SOURCE_REF
set -euo pipefail

DEVICE="${DEVICE:?DEVICE 必填}"
KMOD_FEED_OUT="${KMOD_FEED_OUT:?KMOD_FEED_OUT 必填}"
SRC="${KMOD_FEED_OUT}/${DEVICE}"
[ -f "$SRC/packages.adb" ] || { echo "::error::缺少 ${SRC}/packages.adb" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git -C "$WORK" init -q -b gh-pages
git -C "$WORK" remote add origin "$(git -C "$GITHUB_WORKSPACE" remote get-url origin)"

for i in 1 2 3 4 5; do
  git -C "$WORK" fetch -q origin gh-pages 2>"$WORK/fetch.err" || {
    echo "::warning::fetch gh-pages 第 $i 次失败: $(sed 's#https://[^@]*@#https://***@#g' "$WORK/fetch.err" | tail -2 | tr '\n' ' ')"
    continue
  }
  git -C "$WORK" checkout -q -B gh-pages origin/gh-pages
  mkdir -p "$WORK/kmod"
  rm -rf "$WORK/kmod/$DEVICE"
  cp -a "$SRC" "$WORK/kmod/$DEVICE"
  cp -f "$KMOD_FEED_OUT/public-key.pem" "$WORK/public-key.pem"
  git -C "$WORK" add -A
  if git -C "$WORK" diff --cached --quiet; then
    echo "kmod feed 无变化，跳过推送"
    exit 0
  fi
  git -C "$WORK" -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -q -m "chore(kmod-feed): ${DEVICE} @ ${SOURCE_REF:-unknown}"
  if git -C "$WORK" push -q origin HEAD:refs/heads/gh-pages 2>"$WORK/push.err"; then
    echo "kmod feed 已发布: https://kikoch.github.io/Openwrt-Actions/kmod/${DEVICE}/packages.adb"
    exit 0
  fi
  echo "::warning::push 第 $i 次失败，重试: $(sed 's#https://[^@]*@#https://***@#g' "$WORK/push.err" | tail -2 | tr '\n' ' ')"
done

echo "::error::kmod feed 推送失败（5 次重试）" >&2
exit 1
