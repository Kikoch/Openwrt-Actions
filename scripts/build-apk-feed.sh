#!/usr/bin/env bash
# 从本次编译产物中抽取「纯用户态、不关联内核」的 APK，生成同签名 packages.adb。
#
# 只扫描 openwrt/bin/packages/*/*.apk（用户态 feeds），不扫
# bin/targets/*/packages（kmod 内核模块目录）；再按 adb 索引依赖关系做二次过滤，
# 剔除任何依赖 kmod-* / kernel 的包、核心包，以及受保护基础库（libopenssl /
# libustream 等）本身或其版本/soname 与设备底座不兼容的包。
# 兼容性规则见 scripts/apk-compat.py（单一真相源）。
#
# 依赖环境变量：TOPDIR（默认 /workdir/openwrt）, DEVICE, FEED_OUT,
#   BASE_MANIFEST（可选：gh-pages:base/<device>.json 本地路径，日更链路传入）
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
FEED_OUT="${FEED_OUT:?FEED_OUT 必填}"
APK="${TOPDIR}/staging_dir/host/bin/apk"
SIGN_KEY="${TOPDIR}/private-key.pem"
PUB_KEY="${TOPDIR}/public-key.pem"
COMPAT="${GITHUB_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}/scripts/apk-compat.py"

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

# 3. 剔除核心包、kmod/kernel 依赖、受保护基础库及其不兼容依赖
python3 - "${FEED_OUT}/index.raw.json" "$DEST" "${FEED_OUT}/excluded.txt" \
  "${BASE_MANIFEST:-}" "$COMPAT" <<'PY'
import importlib.util, json, os, sys

idx_path, dest, out_path, manifest_path, compat_path = sys.argv[1:6]
spec = importlib.util.spec_from_file_location("apk_compat", compat_path)
compat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compat)

data = json.load(open(idx_path))
pkgs = data.get("packages", data) if isinstance(data, dict) else data
base_libs, base_sonames = compat.load_core_libs(manifest_path)

excluded = []
keep = []
for p in pkgs:
    ok, why = compat.classify_package(p, base_libs, base_sonames)
    if not ok:
        excluded.append((p["name"], why))
        continue
    keep.append(f"{p['name']}-{p['version']}.apk")

with open(out_path, "w") as f:
    for name, why in excluded:
        f.write(f"{name}\t{why}\n")

if not keep:
    reasons = {}
    for _, why in excluded:
        key = why.split(":", 1)[0]
        reasons[key] = reasons.get(key, 0) + 1
    sample = "; ".join(f"{n}:{w}" for n, w in excluded[:20])
    raise SystemExit(f"::error::兼容过滤后 0 个 APK（总 {len(pkgs)}），剔除原因分布: {reasons}；"
                     f"前 20 条明细: {sample}；请检查 base manifest")

for fn in keep:
    if not os.path.isfile(os.path.join(dest, fn)):
        raise SystemExit(f"APK 文件与索引不匹配: {fn}")

# 只保留 allowed 集合内的 apk
allowed = set(keep)
for fn in os.listdir(dest):
    if fn.endswith(".apk") and fn not in allowed:
        os.unlink(os.path.join(dest, fn))

print(f"索引 {len(pkgs)} 包 -> 保留 {len(keep)} 个兼容用户态 APK，剔除 {len(excluded)} 个"
      f"（底座核心库校验: {'启用' if base_libs else '无 manifest，仅按版本约束过滤'}）")
PY

# 4. 用固定签名私钥重建最终 packages.adb
( cd "$DEST" && "$APK" mkndx \
    --root "$TOPDIR" --keys-dir "$TOPDIR" --allow-untrusted \
    --sign "$SIGN_KEY" \
    --output packages.adb ./*.apk )

# 5. 复核：索引非空、无 kmod/kernel 依赖、无受保护基础库或不兼容依赖
"$APK" adbdump --format json "$DEST/packages.adb" > "${FEED_OUT}/index.final.json"
python3 - "${FEED_OUT}/index.final.json" "${BASE_MANIFEST:-}" "$COMPAT" <<'PY'
import importlib.util, json, sys
final_path, manifest_path, compat_path = sys.argv[1:4]
spec = importlib.util.spec_from_file_location("apk_compat", compat_path)
compat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compat)

data = json.load(open(final_path))
pkgs = data.get("packages", data) if isinstance(data, dict) else data
assert pkgs, "最终 APK 索引为空"
base_libs, base_sonames = compat.load_core_libs(manifest_path)
for p in pkgs:
    ok, why = compat.classify_package(p, base_libs, base_sonames)
    assert ok, f"兼容性复核失败: {p['name']} -> {why}"
print(f"最终索引校验通过: {len(pkgs)} 个兼容用户态 APK")
PY

cp "$PUB_KEY" "${FEED_OUT}/public-key.pem"
echo "FEED_PKG_COUNT=$(find "$DEST" -maxdepth 1 -type f -name '*.apk' | wc -l)" >> "$GITHUB_ENV"
echo "总收集 $COUNT_ALL 个用户态 apk -> 最终 $(find "$DEST" -maxdepth 1 -type f -name '*.apk' | wc -l) 个"
