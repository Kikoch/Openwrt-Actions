#!/usr/bin/env bash
# 从 CONFIG_ALL_KMODS=y 编译产物中抽取全部 kmod-*.apk，生成同签名 packages.adb。
#
# 只在 all_kmods=yes 的构建中运行；kmod 与当次固件共享同一 APK_SIGNING_KEY
# 和同一内核 vermagic，因此每次编译都必须整目录替换，不能跨版本混用。
#
# 依赖环境变量：TOPDIR（默认 /workdir/openwrt）, DEVICE, KMOD_FEED_OUT
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
KMOD_FEED_OUT="${KMOD_FEED_OUT:?KMOD_FEED_OUT 必填}"
APK="${TOPDIR}/staging_dir/host/bin/apk"
SIGN_KEY="${TOPDIR}/private-key.pem"
PUB_KEY="${TOPDIR}/public-key.pem"

[ -x "$APK" ] || { echo "::error::找不到 host apk: $APK" >&2; exit 1; }
[ -s "$SIGN_KEY" ] || { echo "::error::找不到 APK 签名私钥: $SIGN_KEY" >&2; exit 1; }

DEST="${KMOD_FEED_OUT}/${DEVICE}"
rm -rf "$DEST"
mkdir -p "$DEST"

# CONFIG_ALL_KMODS 把全部内核模块编成 m，产物固定落在
# bin/targets/<target>/<subtarget>/packages/（不在 bin/packages/ 下）。
find "$TOPDIR/bin/targets" -type f -path '*/packages/kmod-*.apk' -print0 \
  | while IFS= read -r -d '' f; do cp -Lf "$f" "$DEST/"; done

COUNT=$(find "$DEST" -maxdepth 1 -type f -name 'kmod-*.apk' | wc -l)
[ "$COUNT" -gt 0 ] || { echo "::error::未找到任何 kmod-*.apk（确认已开启 CONFIG_ALL_KMODS=y）" >&2; exit 1; }

# 用与固件相同的私钥签索引
( cd "$DEST" && "$APK" mkndx \
    --root "$TOPDIR" --keys-dir "$TOPDIR" --allow-untrusted \
    --sign "$SIGN_KEY" \
    --output packages.adb ./*.apk )

# 复核：索引里的包全部是 kmod-*，且都带 kernel(=...) 依赖
"$APK" adbdump --format json "$DEST/packages.adb" > "${KMOD_FEED_OUT}/kmod.index.json"
python3 - "${KMOD_FEED_OUT}/kmod.index.json" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1]))
pkgs = data.get("packages", data) if isinstance(data, dict) else data
assert pkgs, "kmod 索引为空"
kdep = re.compile(r"(^|[, ])kernel($|[=<>~])")
versions = set()
for p in pkgs:
    assert p["name"].startswith("kmod-"), f"非 kmod 包混入: {p['name']}"
    deps = p.get("depends") or []
    if isinstance(deps, str):
        deps = [d.strip() for d in deps.split(",") if d.strip()]
    kd = [d for d in deps if kdep.search(d)]
    assert kd, f"kmod 缺少 kernel 依赖: {p['name']}"
    versions.update(kd)
print(f"kmod 索引校验通过: {len(pkgs)} 个 kmod，内核依赖: {', '.join(sorted(versions))}")
PY

# 记录同版本溯源信息，便于日后核对 vermagic
{
  echo "device=${DEVICE}"
  echo "revision=$(tr -d '[:space:]' < "$TOPDIR/bin/targets/zte/zx279133/version.buildinfo" 2>/dev/null || echo unknown)"
  echo "source_ref=${SOURCE_REF:-unknown}"
  echo "kmod_count=$COUNT"
} > "$DEST/feed.meta.txt"
cp "$PUB_KEY" "${KMOD_FEED_OUT}/public-key.pem"

echo "KMOD_FEED_COUNT=$COUNT" >> "$GITHUB_ENV"
echo "kmod feed 已生成: $DEST ($COUNT 个 kmod-*.apk)"
