#!/bin/bash
# =====================================================================
# ZWRT ZXHN G7615AV5 线的产物校验入口
#
# 为什么要单独一个入口:
#   实现本来在 scripts/verify-firmware.sh, 而它被同时写进了多条 workflow 的
#   push paths。GitHub 的 paths 是 OR 语义 —— 只要 commit 里命中任意一个
#   文件就触发 —— 于是"改一次共用校验脚本"会把所有线一起拉起来, 每条
#   3 小时以上白跑。现在共用实现不进任何 paths, 各线引自己的入口文件。
#
# 本脚本在共用校验之前先做 ZWRT G7615AV5 专属的**源码层断言**:
#   G7615AV5 的 mesh + FTTR 是 AV5 独占能力（同 Target 的其他设备没有
#   ZX279201 companion mini-OLT 硬件 DTS 节点）。一旦上游重构或
#   不小心去掉了 DEVICE_PACKAGES, 产物里缺包编译不会报错, 仅刷机后
#   发现没有 mesh / 没有 FTTR 下行。所以必须在构建阶段拦死。
#   板级 companion-fttr 的 DTS 属性让 zte-fttrd 能绑定硬件, 掉了
#   zte-fttrd 编进也没用 —— 内核不创建 "fttr0" 与 "mini-olt" 接口。
#
# 参数全部由 workflow 通过环境变量传给 verify-firmware.sh, 见该文件顶部说明。
# =====================================================================

FAIL=0
fail() { printf 'FATAL: %s\n' "$*"; printf '::error::%s\n' "$*"; FAIL=1; }

SRC="${SRC_DIR:-openwrt}"

# ---------------------------------------------------------------
# 1. 源码层: board.mk DEVICE_PACKAGES 含 mesh + FTTR 四个包
#
# G7615AV5 独占能力：F7005MV3（机型） / G7615V2 / F7615UV3b 同 Target 的
# board.mk DEVICE_PACKAGES 均不含以下四个包。
# ---------------------------------------------------------------
MK="$SRC/target/linux/zte/image/boards/community/zte_g7615av5.mk"
if [ -f "$MK" ]; then
  for pkg in zte-fttrd luci-app-zte-fttr zte-meshd luci-app-zte-mesh; do
    if ! grep -qF "$pkg" "$MK"; then
      fail "zte_g7615av5.mk 的 DEVICE_PACKAGES 里没有 $pkg —— 上游可能重构去掉了这个包, AV5 专属 mesh/FTTR 能力缺失"
    else
      echo "  ✓ DEVICE_PACKAGES 含 $pkg"
    fi
  done
  grep -qE '^\s*KERNEL_SIZE\s*:=\s*16384k' "$MK" \
    || fail "zte_g7615av5.mk 的 KERNEL_SIZE 不是 16384k —— 16 MiB 裸 FIT 槽对不上"
  grep -qE 'DEVICE_DTS\s*:=\s*zx279133-zte-g7615av5' "$MK" \
    || fail "zte_g7615av5.mk 的 DEVICE_DTS 不是 zx279133-zte-g7615av5"
else
  fail "找不到 $MK —— ZWRT 源码树结构变了, 或 clone 到了错误的分支"
fi

# ---------------------------------------------------------------
# 2. 源码层: 四个包目录存在（若上游改名要让断言给出清晰报错）
# ---------------------------------------------------------------
for dir in package/zte/zte-fttrd package/zte/luci-app-zte-fttr \
           package/zte/zte-meshd package/zte/luci-app-zte-mesh; do
  if [ -d "$SRC/$dir" ]; then
    echo "  ✓ 包目录 $dir 存在"
  else
    fail "包目录 $dir 不存在 —— 上游可能改名或重构了包路径"
  fi
done

# ---------------------------------------------------------------
# 3. 源码层: DTS 中 FTTR 板级节点断言
#
# zte-fttrd 依赖 ZX279201 companion 的 mini-OLT 硬件: 编译阶段 DTS
# 里的三个属性决定了内核能否创建 fttr0 / mini-olt 接口, 掉一个就
# 白编。与分区红线不同 —— 分区错位写坏校准区（不可逆）,
# FTTR 硬件节点掉了不只是"不工作", 整个 zte-fttrd 初始化会在
# ubus 注册阶段阻塞到超时（见 package/zte/zte-fttrd/src 源码）。
# ---------------------------------------------------------------
DTS="$SRC/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615av5.dts"
if [ -f "$DTS" ]; then
  for prop in "zte,miniolt-enable" "zte,fttr-i2c" "zte,companion-miniolt" "zte,companion-fttr"; do
    if grep -qF "$prop" "$DTS"; then
      echo "  ✓ DTS 含 $prop"
    else
      fail "DTS 中缺少 $prop —— FTTR mini-OLT 硬件节点不完整, zte-fttrd 无法绑定物理 UX3326"
    fi
  done
  # ZX279201 DTS 节点应该存在, 且它的 zte,fttr-i2c 指向 &fttr_i2c
  if grep -qF 'ux3326-reset-gpios' "$DTS"; then
    echo "  ✓ DTS 含 ux3326-reset-gpios（UX3326 光模块复位线）"
  else
    fail "DTS 中缺少 ux3326-reset-gpios —— zte-fttrd 无法复位 FTTR 下行光模块"
  fi
else
  fail "找不到 $DTS —— 上游可能改了 DTS 路径"
fi

# ---------------------------------------------------------------
# 4. 配置层: mesh + FTTR 包必须已选中（.config 存在时执行）
# ---------------------------------------------------------------
if [ -f "$SRC/.config" ]; then
  for pkg in zte-meshd luci-app-zte-mesh zte-fttrd luci-app-zte-fttr; do
    if grep -qx "CONFIG_PACKAGE_${pkg}=y" "$SRC/.config"; then
      echo "  ✓ CONFIG_PACKAGE_${pkg}=y"
    else
      fail "CONFIG_PACKAGE_${pkg} 未选中 —— extra.config 或 board.mk DEVICE_PACKAGES 未生效, defconfig 可能把它收敛掉了"
    fi
  done

  # FTTR 的依赖链: DEPENDS 带 kmod-i2c-gpio, 但 kmod-zte-zx279201 已经在
  # board.mk DEVICE_PACKAGES 且 config 里应该被选中 —— 同上核验以防
  # DEPENDS 解算时因为 kmod-zte-zx279201 没被默认选中而展开失败。
  if grep -qx 'CONFIG_PACKAGE_kmod-zte-zx279201=y' "$SRC/.config"; then
    echo "  ✓ CONFIG_PACKAGE_kmod-zte-zx279201=y（fttrd DEPENDS 链根）"
  else
    fail "CONFIG_PACKAGE_kmod-zte-zx279201 未选中 —— fttrd 的 DEPENDS 不会自动拉入它, 必须由 DEVICE_PACKAGES 带"

  fi

  # meshd 是纯用户态, 无 kmod 依赖; 但 mesh 需要 802.11 可用,
  # 而 mt76 已在 V2 脚本里断言 wpad-openssl / kmod-mt7915e, 这里不再重复。
  # 仅核对 iwinfo 包（meshd 的 DEPENDS 之一）:
  if grep -qx 'CONFIG_PACKAGE_iwinfo=y' "$SRC/.config"; then
    echo "  ✓ CONFIG_PACKAGE_iwinfo=y（zte-meshd DEPENDS）"
  else
    fail "CONFIG_PACKAGE_iwinfo 未选中 —— zte-meshd 依赖 iwinfo, 编译期可能解算失败"
  fi

  # initramfs: AV5 首刷链路与 V2 完全一致
  if ! grep -qx 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$SRC/.config"; then
    fail "CONFIG_TARGET_ROOTFS_INITRAMFS 未开 —— 没有 initramfs.itb, 首刷流程第一步就断"
  fi

  echo "=== 配置层 mesh + FTTR 断言 ✓ ==="
fi

# ---------------------------------------------------------------
# 5. 产物层: 必须有 initramfs 产物（首刷靠它, 不是可选项）
# ---------------------------------------------------------------
TARGET_DIR="$(ls -d "$SRC"/bin/targets/*/* 2>/dev/null | head -1)"
if [ -n "$TARGET_DIR" ]; then
  INITRAMFS="$(find "$TARGET_DIR" -maxdepth 1 -type f -name '*initramfs*.itb' 2>/dev/null | head -1)"
  if [ -z "$INITRAMFS" ]; then
    fail "产物里没有 *initramfs*.itb —— 首刷的 loady 内存启动包缺失, 这套产物没法刷机"
    ls -l "$TARGET_DIR"
  else
    echo "=== initramfs 产物: $(basename "$INITRAMFS") ($(du -h "$INITRAMFS" | cut -f1)) ==="
    SZ=$(stat -c %s "$INITRAMFS" 2>/dev/null || stat -f %z "$INITRAMFS")
    if [ "${SZ:-0}" -gt 33554432 ]; then
      echo "::warning::initramfs 体积 $((${SZ}/1048576)) MiB, loady 串口灌入预计超过 60 分钟"
    fi
  fi
fi

# ---------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------
if [ "$FAIL" -ne 0 ]; then
  echo "FATAL: ZWRT G7615AV5 专属断言未通过, 终止（不进入共用产物校验）"
  exit 1
fi

# SRC_ONLY=1 用于本地 dry-run：只做源码层断言即退出，不进共用产物校验。
# CI 中不设此变量，正常委托 verify-firmware.sh。
if [ "${SRC_ONLY:-0}" != "1" ]; then
  exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-firmware.sh" "$@"
fi
