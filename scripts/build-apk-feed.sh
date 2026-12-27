#!/usr/bin/env bash
# 从本次编译产物中抽取「纯用户态、不关联内核」的 APK，生成同签名 packages.adb。
#
# 只扫描 openwrt/bin/packages/*/*.apk（用户态 feeds），不扫
# bin/targets/*/packages（kmod 内核模块目录）；再按 adb 索引依赖关系做二次过滤，
# 剔除任何依赖 kmod-* / kernel 的包以及 base-files/libc/libgcc/kernel 核心包。
#
# 依赖环境变量：TOPDIR（默认 /workdir/openwrt）, DEVICE, FEED_OUT
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
FEED_OUT="${FEED_OUT:?FEED_OUT 必填}"
APK="${TOPDIR}/staging_dir/host/bin/apk"
SIGN_KEY="${TOPDIR}/private-key.pem"
PUB_KEY="${TOPDIR}/public-key.pem"

[ -x "$APK" ] || { echo "::error::找不到 host apk: $APK" >&2; exit 1; }
[ -s "$SIGN_KEY" ] || { echo "::error::找不到 APK 签名私钥: $SIGN_KEY" >&2; exit 1; }

DEST="${FEED_OUT}/${DEVICE}"
rm -rf "$DEST"
mkdir -p "$DEST"

# 1. 收集所有用户态 apk（cp -L 展开 feeds 目录里的软链）
find "$TOPDIR/bin/packages" -type f -name '*.apk' -print0 2>/dev/null \
  | while IFS= read -r -d '' f; do cp -Lf "$f" "$DEST/"; done

COUNT_ALL=$(find "$DEST" -maxdepth 1 -type f -name '*.apk' | wc -l)
[ "$COUNT_ALL" -gt 0 ] || { echo "::error::未找到任何用户态 apk" >&2; exit 1; }

# 2. 先生成未签名索引以读取每个包的精确依赖
( cd "$DEST" && "$APK" mkndx \
    --root "$TOPDIR" --keys-dir "$TOPDIR" --allow-untrusted \
    --output packages.adb ./*.apk )

"$APK" adbdump --format json "$DEST/packages.adb" > "${FEED_OUT}/index.raw.json"

# 3. 剔除核心包 + 任何带 kmod/kernel 依赖的包
python3 - "${FEED_OUT}/index.raw.json" "$DEST" "${FEED_OUT}/excluded.txt" <<'PY'
import json, os, re, sys

idx_path, dest, out_path = sys.argv[1:4]
data = json.load(open(idx_path))
pkgs = data.get("packages", data) if isinstance(data, dict) else data

CORE = {"base-files", "libc", "libgcc", "kernel", "libgcc-s1"}
KDEP = re.compile(r"(^|[, ])(kmod-|kernel($|[=<>~]))")

excluded = []
keep = []
for p in pkgs:
    name = p["name"]
    deps = p.get("depends") or []
    if isinstance(deps, str):
        deps = [d.strip() for d in deps.split(",") if d.strip()]
    if name in CORE or name.startswith("kmod-") or name.startswith("kernel"):
        excluded.append((name, "core/kernel"))
        continue
    bad = [d for d in deps if KDEP.search(d)]
    if bad:
        excluded.append((name, "depends:" + ",".join(bad)))
        continue
    keep.append(f"{name}-{p['version']}.apk")

with open(out_path, "w") as f:
    for name, why in excluded:
        f.write(f"{name}\t{why}\n")

for fn in keep:
    if not os.path.isfile(os.path.join(dest, fn)):
        raise SystemExit(f"APK 文件与索引不匹配: {fn}")

# 只保留 allowed 集合内的 apk
allowed = set(keep)
for fn in os.listdir(dest):
    if fn.endswith(".apk") and fn not in allowed:
        os.unlink(os.path.join(dest, fn))

print(f"索引 {len(pkgs)} 包 -> 保留 {len(keep)} 个纯用户态 APK，剔除 {len(excluded)} 个")
PY

# 4. 用固定签名私钥重建最终 packages.adb
( cd "$DEST" && "$APK" mkndx \
    --root "$TOPDIR" --keys-dir "$TOPDIR" --allow-untrusted \
    --sign "$SIGN_KEY" \
    --output packages.adb ./*.apk )

# 5. 复核：索引非空、无 kmod/kernel 依赖
"$APK" adbdump --format json "$DEST/packages.adb" > "${FEED_OUT}/index.final.json"
python3 - "${FEED_OUT}/index.final.json" <<'PY'
import json, re, sys
data = json.load(open(sys.argv[1]))
pkgs = data.get("packages", data) if isinstance(data, dict) else data
assert pkgs, "最终 APK 索引为空"
kdep = re.compile(r"(^|[, ])(kmod-|kernel($|[=<>~]))")
for p in pkgs:
    deps = p.get("depends") or []
    if isinstance(deps, str):
        deps = [d.strip() for d in deps.split(",") if d.strip()]
    assert not p["name"].startswith("kmod-"), f"kmod 混入: {p['name']}"
    assert not any(kdep.search(d) for d in deps), f"内核依赖混入: {p['name']} -> {deps}"
print(f"最终索引校验通过: {len(pkgs)} 个纯用户态 APK")
PY

cp "$PUB_KEY" "${FEED_OUT}/public-key.pem"
echo "FEED_PKG_COUNT=$(find "$DEST" -maxdepth 1 -type f -name '*.apk' | wc -l)" >> "$GITHUB_ENV"
echo "总收集 $COUNT_ALL 个用户态 apk -> 最终 $(find "$DEST" -maxdepth 1 -type f -name '*.apk' | wc -l) 个"
