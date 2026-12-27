#!/usr/bin/env bash
# 在构建/日更完整发布成功后推进 ZWRT 上游权威基线。
#
# 只有真正产出并发布了对应产物的 run 才能推进 refs/zwrt-next.last-built-ref；
# 派发失败或构建失败时基线保持不动，下一轮 auto-track 会自动重试。
# 三条设备线并发写同一文件，靠 fetch + rebase 重试收敛到同一个 SHA。
#
# 依赖环境变量：GH_TOKEN, GITHUB_REPOSITORY, RUNNER_TEMP
# 用法：advance-zwrt-baseline.sh <HEAD_SHA>
set -euo pipefail

SHA="${1:?HEAD_SHA 必填}"
STATE="refs/zwrt-next.last-built-ref"
WORK="${RUNNER_TEMP:-/tmp}/zwrt-baseline"

command -v gh >/dev/null || { echo "::error::缺少 gh CLI" >&2; exit 1; }
gh auth setup-git

rm -rf "$WORK"
git clone -q --depth 1 --branch main \
  "https://github.com/${GITHUB_REPOSITORY}.git" "$WORK"

cd "$WORK"
git config user.name "github-actions[bot]"
git config user.email "41898282+github-actions[bot]@users.noreply.github.com"

for i in 1 2 3 4 5; do
  git fetch -q origin main
  git checkout -q -B baseline-advance origin/main
  CUR="$(tr -d '[:space:]' < "$STATE" 2>/dev/null || true)"
  if [ "$CUR" = "$SHA" ]; then
    echo "基线已是 $SHA，无需推进"
    exit 0
  fi
  printf '%s\n' "$SHA" > "$STATE"
  git add "$STATE"
  git commit -q -m "chore: advance ZWRT next baseline to ${SHA} [skip ci]"
  if git push -q origin HEAD:main; then
    echo "基线已推进到 $SHA"
    exit 0
  fi
  echo "::warning::push 基线第 $i 次失败，rebase 后重试"
done

echo "::error::推进基线失败（5 次重试均冲突）" >&2
exit 1
