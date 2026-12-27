#!/usr/bin/env bash
# 把 build-apk-feed.sh 产出的 packages/<device>/ 推送到 gh-pages 分支（GitHub Pages）。
# 三设备并行构建时各自只写自己的 packages/<device>/，重试时重新取远端最新状态再落盘。
#
# 同时写 packages/<device>/source.json（记录已处理的上游 HEAD 与底座），
# 供 daily-*packages.yml 的「上游无变更就跳过」短路判定使用；仅三字段保证幂等。
#
# 依赖环境变量：GITHUB_WORKSPACE, DEVICE, FEED_OUT, SOURCE_REF,
#   UPSTREAM_HEAD（可选，默认 SOURCE_REF）, BASE_REF（可选）
set -euo pipefail

DEVICE="${DEVICE:?DEVICE 必填}"
FEED_OUT="${FEED_OUT:?FEED_OUT 必填}"
SRC="${FEED_OUT}/${DEVICE}"
[ -f "$SRC/packages.adb" ] || { echo "::error::缺少 ${SRC}/packages.adb" >&2; exit 1; }

UPSTREAM_HEAD="${UPSTREAM_HEAD:-${SOURCE_REF:-unknown}}"
BASE_REF="${BASE_REF:-unknown}"

WORK="$(mktemp -d)"
ERR_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK" "$ERR_DIR"' EXIT
git -C "$WORK" init -q -b gh-pages

# actions/checkout 把 GH_TOKEN 写进 $GITHUB_WORKSPACE/.git/config 的 extraheader，
# 本脚本另起临时仓库推 gh-pages，必须自行注入认证，否则 push 报
# "could not read Username for 'https://github.com'"。
TOKEN="${GH_TOKEN:-${GITHUB_TOKEN:-}}"
AUTH_HEADER=""
if [ -n "$TOKEN" ]; then
  AUTH_HEADER="$(printf 'x-access-token:%s' "$TOKEN" | base64 | tr -d '\n')"
  git -C "$WORK" config --local "http.https://github.com/.extraheader" \
    "AUTHORIZATION: basic $AUTH_HEADER"
fi
sanitize_err() {
  sed 's#https://[^@]*@#https://***@#g' "$1" \
    | { [ -n "$AUTH_HEADER" ] && sed "s#$AUTH_HEADER#***#g" || cat; } \
    | tail -2 | tr '\n' ' '
}

git -C "$WORK" remote add origin "$(git -C "$GITHUB_WORKSPACE" remote get-url origin)"

# 每次都从远端最新 gh-pages 起点落盘，避免并发构建互相覆盖
for i in 1 2 3 4 5; do
  git -C "$WORK" fetch -q origin gh-pages 2>"$ERR_DIR/fetch.err" || {
    echo "::warning::fetch gh-pages 第 $i 次失败: $(sanitize_err "$ERR_DIR/fetch.err")"
    continue
  }
  git -C "$WORK" checkout -q -B gh-pages origin/gh-pages
  mkdir -p "$WORK/packages"
  rm -rf "$WORK/packages/$DEVICE"
  cp -a "$SRC" "$WORK/packages/$DEVICE"
  python3 - "$WORK/packages/$DEVICE/source.json" "$DEVICE" "$BASE_REF" "$UPSTREAM_HEAD" <<'PY'
import json, sys
path, device, base_ref, upstream_head = sys.argv[1:5]
with open(path, "w") as f:
    json.dump({"device": device, "base_ref": base_ref, "upstream_head": upstream_head},
              f, ensure_ascii=False, indent=2, sort_keys=True)
    f.write("\n")
PY
  # write-base-manifest.sh 产出的底座清单必须一起发布，否则日更流在
  # "Load device base manifest" 读不到 base/<device>.json 会直接 skip=true。
  if [ -f "$FEED_OUT/base/${DEVICE}.json" ]; then
    mkdir -p "$WORK/base"
    cp -f "$FEED_OUT/base/${DEVICE}.json" "$WORK/base/${DEVICE}.json"
  fi
  cp -f "$FEED_OUT/public-key.pem" "$WORK/public-key.pem"
  git -C "$WORK" add -A
  if git -C "$WORK" diff --cached --quiet; then
    echo "APK feed 无变化，跳过推送"
    exit 0
  fi
  git -C "$WORK" -c user.name="github-actions[bot]" \
    -c user.email="41898282+github-actions[bot]@users.noreply.github.com" \
    commit -q -m "chore(apk-feed): ${DEVICE} @ ${SOURCE_REF:-unknown}"
  if git -C "$WORK" push -q origin HEAD:refs/heads/gh-pages 2>"$ERR_DIR/push.err"; then
    echo "APK feed 已发布: https://kikoch.github.io/PonWrt-Actions/packages/${DEVICE}/packages.adb"
    exit 0
  fi
  echo "::warning::push 第 $i 次失败，重试: $(sanitize_err "$ERR_DIR/push.err")"
done

echo "::error::APK feed 推送失败（5 次重试）" >&2
exit 1
