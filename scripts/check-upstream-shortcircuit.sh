#!/usr/bin/env bash
# 日更组件 APK 的「上游无变更就跳过」短路判定。
#
# 判据：gh-pages:packages/<device>/source.json 记录的 upstream_head 与当前上游
# UPSTREAM_REF 的 HEAD SHA 一致，且 base_ref 与设备当前底座一致 -> 无新的上游
# 提交需要编译，跳过整场 clone / feeds / 工具链 / 内核头文件开销。
#
# 任一信息读不到、底座变了、或 API 异常时一律不短路（保守继续构建），
# 避免漏发组件更新；首次发布前无 source.json 时也会正常构建。
#
# 依赖环境变量：UPSTREAM_REPO, UPSTREAM_REF, GITHUB_REPOSITORY, DEVICE, BASE_REF,
#   GH_TOKEN（可选）
# 输出：skip=true|false 写入 $GITHUB_OUTPUT；
#   UPSTREAM_HEAD=<sha> 写入 $GITHUB_ENV（供 publish-apk-feed.sh 记录）
set -euo pipefail

UPSTREAM_REPO="${UPSTREAM_REPO:?UPSTREAM_REPO 必填}"
UPSTREAM_REF="${UPSTREAM_REF:?UPSTREAM_REF 必填}"
GITHUB_REPOSITORY="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY 必填}"
DEVICE="${DEVICE:?DEVICE 必填}"
BASE_REF="${BASE_REF:?BASE_REF 必填}"
: "${GITHUB_OUTPUT:=/dev/null}"
: "${GITHUB_ENV:=/dev/null}"

emit() {
  printf 'skip=%s\n' "$1" >> "$GITHUB_OUTPUT"
  printf 'SKIP_BUILD=%s\n' "$1"
}

HEAD_SHA=""
if ! HEAD_SHA="$(gh api "repos/${UPSTREAM_REPO}/commits/${UPSTREAM_REF}" --jq '.sha' 2>/dev/null)"; then
  echo "::warning::无法读取 ${UPSTREAM_REPO}@${UPSTREAM_REF} HEAD，保守继续构建"
  emit false
  exit 0
fi
if ! [[ "$HEAD_SHA" =~ ^[0-9a-f]{40}$ ]]; then
  echo "::warning::上游 HEAD 非 40 位 SHA（$HEAD_SHA），保守继续构建"
  emit false
  exit 0
fi
printf 'UPSTREAM_HEAD=%s\n' "$HEAD_SHA" >> "$GITHUB_ENV"

SRC_URL="https://raw.githubusercontent.com/${GITHUB_REPOSITORY}/gh-pages/packages/${DEVICE}/source.json"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT
if ! curl -fsSL "$SRC_URL" -o "$TMP"; then
  echo "上游 HEAD: ${HEAD_SHA:0:12}；${DEVICE} 尚无已发布 feed 的 source.json，继续构建"
  emit false
  exit 0
fi

META="$(python3 - "$TMP" <<'PY' 2>/dev/null || true
import json, sys
try:
    d = json.load(open(sys.argv[1]))
    print(f"{d.get('upstream_head', '')}\t{d.get('base_ref', '')}")
except Exception:
    pass
PY
)"
if [ -z "$META" ]; then
  echo "::warning::${DEVICE} 的 source.json 无法解析，保守继续构建"
  emit false
  exit 0
fi

LAST_HEAD="${META%%$'\t'*}"
LAST_BASE="${META#*$'\t'}"

if [ "$LAST_BASE" != "$BASE_REF" ]; then
  LAST_BASE_SHORT="$(printf '%.12s' "${LAST_BASE:-none}")"
  echo "底座已变更（${LAST_BASE_SHORT} -> ${BASE_REF:0:12}），需按新底座重编"
  emit false
  exit 0
fi

if [ "$LAST_HEAD" = "$HEAD_SHA" ]; then
  echo "上游 ${UPSTREAM_REPO}@${UPSTREAM_REF} 无新提交（${HEAD_SHA:0:12}），跳过 ${DEVICE} 日更编译"
  emit true
  exit 0
fi

LAST_HEAD_SHORT="$(printf '%.12s' "${LAST_HEAD:-none}")"
echo "上游有新提交（${LAST_HEAD_SHORT} -> ${HEAD_SHA:0:12}），继续 ${DEVICE} 日更编译"
emit false
