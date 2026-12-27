#!/usr/bin/env bash
# 判定上游 BASE_REF..HEAD_REF 是否包含「内核 / ABI / 平台」变更。
#
# 用途：把上游更新分流成两类，避免无谓整包升级：
#   - KERNEL_CHANGED=yes  -> 必须整包编译新固件（kernel 与 kmod 强绑定 vermagic）
#   - KERNEL_CHANGED=no   -> 只做组件 APK 日更，设备 apk upgrade 即可
#
# 判定依据：直接读上游 compare API 的文件列表（不 clone 源码），命中下列路径即判 yes。
#   内核源码 / 补丁 / 平台 DTS / Kconfig / 工具链 / 构建规则：
#     target/linux/ , include/version.mk , include/kernel* , package/kernel/ ,
#     toolchain/ , rules.mk , include/target.mk , config/Config-build.in
#   注意：feeds.conf.default 与 package/ 下普通用户态包变更**不**算内核变更，
#   它们由日更组件 APK 链路承接。
#
# 依赖环境变量：UPSTREAM_REPO (owner/repo), BASE_REF, HEAD_REF, GH_TOKEN
# 输出：KERNEL_CHANGED=yes|no 写入 $GITHUB_ENV，并打印命中路径（最多 40 条）
set -euo pipefail

UPSTREAM_REPO="${UPSTREAM_REPO:?UPSTREAM_REPO 必填}"
BASE_REF="${BASE_REF:?BASE_REF 必填}"
HEAD_REF="${HEAD_REF:?HEAD_REF 必填}"

KERNEL_RE='^(target/linux/|include/version\.mk$|include/kernel|package/kernel/|toolchain/|rules\.mk$|include/target\.mk$|config/Config-build\.in$)'

FILES="$(mktemp)"
trap 'rm -f "$FILES"' EXIT

gh api --paginate \
  "repos/${UPSTREAM_REPO}/compare/${BASE_REF}...${HEAD_REF}?per_page=100" \
  --jq '.files[]?.filename' > "$FILES" || {
    echo "::error::无法读取 ${UPSTREAM_REPO} compare ${BASE_REF}...${HEAD_REF}" >&2
    exit 1
  }

TOTAL=$(wc -l < "$FILES")
HITS="$(grep -E "$KERNEL_RE" "$FILES" | sort -u || true)"
HIT_COUNT=$(printf '%s' "$HITS" | grep -c . || true)

# GitHub compare API 的 files 数组最多 300 项且不支持按文件分页；
# 命中上限时保守判 yes（宁可多编一次固件，不可漏掉内核变更让设备装错 APK）。
if [ "$TOTAL" -ge 300 ]; then
  echo "::warning::compare 文件数达到 GitHub API 300 上限，保守按内核变更处理"
  KERNEL_CHANGED=yes
  echo "KERNEL_CHANGED=$KERNEL_CHANGED" >> "$GITHUB_ENV"
  printf 'KERNEL_CHANGED=%s\n' "$KERNEL_CHANGED"
  exit 0
fi

if [ "$HIT_COUNT" -gt 0 ]; then
  KERNEL_CHANGED=yes
  echo "内核/平台变更: $HIT_COUNT 个路径命中（总变更 $TOTAL 个文件）"
  printf '%s\n' "$HITS" | head -40 | sed 's/^/  /'
else
  KERNEL_CHANGED=no
  echo "仅用户态变更: $TOTAL 个文件，无内核/平台路径命中 -> 走 APK 日更"
fi

echo "KERNEL_CHANGED=$KERNEL_CHANGED" >> "$GITHUB_ENV"
printf 'KERNEL_CHANGED=%s\n' "$KERNEL_CHANGED"
