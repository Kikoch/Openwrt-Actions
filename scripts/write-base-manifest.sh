#!/usr/bin/env bash
# 记录「基础固件底座」信息，供按天组件 APK 构建复用同一 kernel / toolchain / libc。
#
# 底座 = 本次基础固件构建实际使用的源码 commit（SOURCE_REF）。
# 日更组件 APK 必须 checkout 到这个 commit 作为源码底座，再只刷新用户态 feeds/
# 同步用户态包目录，才能保证 APK 的依赖链与设备上已装的 kernel/libc 兼容。
#
# 输出：$FEED_OUT/base/<device>.json，随 publish-apk-feed.sh 一起推到 gh-pages。
# 依赖环境变量：TOPDIR（默认 /workdir/openwrt）, DEVICE, FEED_OUT, SOURCE_REF
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
FEED_OUT="${FEED_OUT:?FEED_OUT 必填}"
SOURCE_REF="${SOURCE_REF:-unknown}"

OUT_DIR="${FEED_OUT}/base"
mkdir -p "$OUT_DIR"

# REVISION：OpenWrt 的 version.buildinfo 在 bin/targets/<target>/<subtarget>/
REVISION="$(find "$TOPDIR/bin/targets" -maxdepth 3 -name version.buildinfo -print -quit 2>/dev/null \
  | { IFS= read -r f && [ -n "$f" ] && tr -d '[:space:]' < "$f"; } || true)"
[ -n "$REVISION" ] || REVISION="unknown"

# KERNEL_RELEASE：优先从编译出的 utsrelease.h 取，退回从 kernel-*.apk 文件名解析
KERNEL_RELEASE="$(find "$TOPDIR/build_dir" -path '*/include/generated/utsrelease.h' -print -quit 2>/dev/null \
  | { IFS= read -r f && [ -n "$f" ] && sed -n 's/.*UTS_RELEASE "\(.*\)"/\1/p' "$f" | head -1; } || true)"
if [ -z "$KERNEL_RELEASE" ]; then
  KERNEL_APK="$(find "$TOPDIR/bin" -type f -name 'kernel-*.apk' -print -quit 2>/dev/null || true)"
  if [ -n "$KERNEL_APK" ]; then
    KERNEL_RELEASE="$(basename "$KERNEL_APK" | sed -E 's/^kernel-([^-]+-[^-]+)-.*$/\1/')"
  fi
fi
[ -n "$KERNEL_RELEASE" ] || KERNEL_RELEASE="unknown"

# 基础固件镜像内已装包清单（<profile>.manifest，格式 "name - version"）。
# libc / libgcc 等直接编进镜像、不产独立 APK，core_libs 从 index.raw.json
# 提取不到它们，必须用这份清单补齐底座已装包，否则日更兼容守门会误杀全量包。
MANIFEST_FILE="$(find "$TOPDIR/bin/targets" -maxdepth 3 -name '*.manifest' -print -quit 2>/dev/null || true)"

# LIBC_VERSION：优先从镜像 manifest 读取，退回 bin/packages/*/base/libc-*.apk
LIBC_VERSION="unknown"
if [ -n "$MANIFEST_FILE" ]; then
  LIBC_VERSION="$(awk -F' - ' '$1=="libc" {print $2; exit}' "$MANIFEST_FILE")"
fi
if [ -z "$LIBC_VERSION" ] || [ "$LIBC_VERSION" = "unknown" ]; then
  LIBC_APK="$(find "$TOPDIR/bin/packages" -type f -name 'libc-*.apk' -print -quit 2>/dev/null || true)"
  if [ -n "$LIBC_APK" ]; then
    LIBC_VERSION="$(basename "$LIBC_APK" | sed -E 's/^libc-(.*)\.apk$/\1/')"
  fi
fi
[ -n "$LIBC_VERSION" ] || LIBC_VERSION="unknown"

# 核心库清单（libustream / libopenssl / libc / libubox 等）由 build-apk-feed.sh
# 产出的 index.raw.json 提取；日更 APK 据此校验 soname 与版本约束是否与底座一致。
COMPAT="${GITHUB_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}/scripts/apk-compat.py"
RAW_INDEX="${FEED_OUT}/index.raw.json"

python3 - "$OUT_DIR/${DEVICE}.json" "$DEVICE" "$SOURCE_REF" "$REVISION" "$KERNEL_RELEASE" "$LIBC_VERSION" \
  "$RAW_INDEX" "$COMPAT" "${MANIFEST_FILE:-}" <<'PY'
import importlib.util, json, os, sys
path, device, ref, rev, krel, libc, raw_index, compat_path, manifest_file = sys.argv[1:10]
spec = importlib.util.spec_from_file_location("apk_compat", compat_path)
compat = importlib.util.module_from_spec(spec)
spec.loader.exec_module(compat)

core_libs = compat.extract_core_libs(raw_index) if os.path.isfile(raw_index) else {}
if not core_libs:
    print(f"::warning::未从 {raw_index} 提取到核心库清单，日更兼容性校验将退化", file=sys.stderr)

installed = []
if manifest_file and os.path.isfile(manifest_file):
    with open(manifest_file, encoding="utf-8") as f:
        installed = sorted({line.split(" - ", 1)[0].strip() for line in f if " - " in line})
if not installed:
    print(f"::warning::未找到镜像 manifest，底座已装包清单为空", file=sys.stderr)

data = {
    "device": device,
    "base_ref": ref,
    "revision": rev,
    "kernel_release": krel,
    "libc_version": libc,
    "core_libs": core_libs,
    "installed_packages": installed,
    "apk_feed": f"https://kikoch.github.io/PonWrt-Actions/packages/{device}/packages.adb",
}
with open(path, "w") as f:
    json.dump(data, f, ensure_ascii=False, indent=2, sort_keys=True)
    f.write("\n")
print(f"底座清单: {device} ref={ref} kernel={krel} libc={libc} core_libs={len(core_libs)} installed={len(installed)}")
PY
