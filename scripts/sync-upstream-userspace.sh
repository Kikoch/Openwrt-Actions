#!/usr/bin/env bash
# 在「基础固件底座」源码树上，仅同步上游 BASE_REF..HEAD_REF 的用户态包变更。
#
# 前提：TOPDIR 已 checkout 到 BASE_REF（与设备当前固件的 kernel/toolchain/libc 一致）。
# 本脚本只把 ^package/ 下、排除 ^package/kernel/ 的变更同步进来；
# 任何内核/平台路径都不碰，feeds 由调用方 ./scripts/feeds update -a 跟随上游 HEAD。
#
# 这样产出的用户态 APK 与上游最新一致，又不破坏设备已装内核的 ABI 依赖链。
#
# 依赖环境变量：UPSTREAM_REPO, BASE_REF, HEAD_REF, TOPDIR（默认 /workdir/openwrt）
# 输出：USERSPACE_SYNCED=<文件数> 写入 $GITHUB_ENV
set -euo pipefail

UPSTREAM_REPO="${UPSTREAM_REPO:?UPSTREAM_REPO 必填}"
BASE_REF="${BASE_REF:?BASE_REF 必填}"
HEAD_REF="${HEAD_REF:?HEAD_REF 必填}"
TOPDIR="${TOPDIR:-/workdir/openwrt}"

TMP="$(mktemp)"
trap 'rm -f "$TMP" "$TMP.all" "$TMP.removed" "$TMP.updated"' EXIT

gh api --paginate \
  "repos/${UPSTREAM_REPO}/compare/${BASE_REF}...${HEAD_REF}?per_page=100" \
  --jq '.files[]? | "\(.status)\t\(.filename)"' > "$TMP.all"

ALL_COUNT=$(wc -l < "$TMP.all")
# GitHub compare API 的 files 数组最多 300 项且不支持按文件分页；
# 达到上限说明可能漏掉后面的用户态包，必须中止，不能产出残缺 APK feed。
if [ "$ALL_COUNT" -ge 300 ]; then
  echo "::error::compare 文件数达到 GitHub API 300 上限（$ALL_COUNT），无法保证用户态包同步完整，中止" >&2
  exit 1
fi

awk -F '\t' '$2 ~ /^package\// && $2 !~ /^package\/kernel\//' "$TMP.all" > "$TMP"

COUNT=$(wc -l < "$TMP")
if [ "$COUNT" -eq 0 ]; then
  echo "无用户态 package/ 变更（组件更新全部来自 feeds）"
else
  echo "同步 $COUNT 个用户态包文件变更（BASE ${BASE_REF:0:12} -> HEAD ${HEAD_REF:0:12}）"
  cd "$TOPDIR"
  git fetch -q origin "$HEAD_REF"
  # 用 FETCH_HEAD 而非 "$HEAD_REF"：HEAD_REF 可能是分支名（next/master），
  # 本地无同名分支时 `git checkout next -- path` 会失败；FETCH_HEAD 对分支/SHA/tag 均有效。
  # 路径含空格/特殊字符时用 -z 流处理；这里先把 removed 与 updated 分开
  : > "$TMP.removed"
  : > "$TMP.updated"
  while IFS="$(printf '\t')" read -r status path; do
    [ -z "$path" ] && continue
    case "$status" in
      removed) printf '%s\n' "$path" >> "$TMP.removed" ;;
      *)       printf '%s\n' "$path" >> "$TMP.updated" ;;
    esac
  done < "$TMP"
  if [ -s "$TMP.updated" ]; then
    xargs -a "$TMP.updated" git checkout -q FETCH_HEAD --
  fi
  if [ -s "$TMP.removed" ]; then
    while IFS= read -r path; do
      [ -z "$path" ] && continue
      rm -rf -- "$path"
    done < "$TMP.removed"
  fi
  echo "用户态包目录已同步；内核/平台目录保持 $BASE_REF 不变"
fi

echo "USERSPACE_SYNCED=$COUNT" >> "$GITHUB_ENV"
