#!/bin/bash
# =====================================================================
# ZWRT ZXHN F7005MV3 线的产物校验入口
#
# 为什么要单独一个入口:
#   实现本来在 scripts/verify-firmware.sh, 而它被同时写进了多条 workflow 的
#   push paths。GitHub 的 paths 是 OR 语义 —— 只要 commit 里命中任意一个
#   文件就触发 —— 于是"改一次共用校验脚本"会把所有线一起拉起来, 每条
#   3 小时以上白跑。现在共用实现不进任何 paths, 各线引自己的入口文件。
#
# 本脚本在共用校验之前先做 ZWRT 专属的**源码层 + 分区红线 + 代理数据面**断言:
#   F7005MV3 的 kernel 起点是 0x700000（G7615V2 是 0x1700000），差一位就是
#   把固件写到 parameter tags 的光校准区上，BOSA 校准和 MAC/SN 一起报废。
#   这类损失不可逆，所以必须在构建阶段拦死，不能等刷完发现。
#
# 参数全部由 workflow 通过环境变量传给 verify-firmware.sh, 见该文件顶部说明。
# =====================================================================

FAIL=0
fail() { printf 'FATAL: %s\n' "$*"; printf '::error::%s\n' "$*"; FAIL=1; }

SRC="${SRC_DIR:-openwrt}"

# ---------------------------------------------------------------
# 1. 源码层: DTS 分区红线
#
# 期望布局（源自设备实测 /proc/mtd 与 ZWRT DTS，2026-12-04 现场核对）:
#   u-boot  0x00000000 0x00300000 | others 0x00300000 0x00200000
#   tagpar  0x00500000 0x00200000 | kernel 0x00700000 0x01000000 (16 MiB)
#   ubi     0x01700000 0x0e900000 (233 MiB)
#   合计 = 0x10000000 = 256 MiB，正好装进物理容量。
#   注意: 本机**没有** wlan / usercfg / preplugin / bbt_reserved 段，
#   抄 G7615V2 的布局会直接错位。
# ---------------------------------------------------------------
DTS="$(find "$SRC/build_dir" -name 'zx279133-zte-f7005mv3.dts' 2>/dev/null | head -1)"
[ -z "$DTS" ] && DTS="$SRC/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-f7005mv3.dts"

if [ ! -f "$DTS" ]; then
  fail "找不到 zx279133-zte-f7005mv3.dts（源码树结构变了，或 clone 到了错误的分支）"
else
  echo "=== DTS 分区断言: $DTS ==="
  grep -nE 'partition@|label = |reg = <0x0' "$DTS" || true

  check_reg() {  # $1=标签 $2=期望 reg 字符串 $3=说明
    if ! grep -qF "reg = <$2>" "$DTS"; then
      fail "分区 '$1' 的 reg 不是 <$2>（$3）—— 会写到原厂校准区或越界"
    else
      echo "  ✓ $1 @ $2"
    fi
  }
  check_reg u-boot          "0x00000000 0x00300000" "3 MiB 引导，secure boot 熔断，绝对禁写"
  check_reg others          "0x00300000 0x00200000" "BootImageNum / 设备标识"
  check_reg "parameter tags" "0x00500000 0x00200000" "MAC/SN/LOID + BOSA 光校准，擦错无软件修复"
  check_reg kernel          "0x00700000 0x01000000" "16 MiB 裸 FIT 槽"
  check_reg ubi             "0x01700000 0x0e900000" "233 MiB 共享 UBI"

  # 跨机型防呆: G7615V2 的布局（kernel 0x1700000 / ubi 0x2700000 / 0d800000）
  # 一旦被套进来，就是拿别的机器的偏移去写本机闪存。
  if grep -qF 'reg = <0x01700000 0x01000000>' "$DTS"; then
    fail "DTS 里 kernel 起点写成了 0x01700000（G7615V2 的布局）—— 本机 kernel 在 0x00700000"
  fi
  if grep -qF 'reg = <0x02700000 0x0d800000>' "$DTS"; then
    fail "DTS 里 ubi 写成了 0x02700000/0x0d800000（G7615V2 的布局）—— 本机是 0x01700000/0x0e900000"
  fi
  if grep -qE 'label = "(wlan|usercfg|preplugin|bbt_reserved)"' "$DTS"; then
    fail "DTS 里出现了 wlan/usercfg/preplugin/bbt_reserved 分区 —— 本机没有这些段，抄错布局了"
  fi
  echo "=== 分区红线断言通过 ✓ ==="
fi

# ---------------------------------------------------------------
# 2. 源码层: profile 定义与 KERNEL_SIZE
#
# 坑: F7005MV3 **没有**独立的 image/boards/community/zte_f7005mv3.mk，
# 它定义在 image/pon-onus.mk 里，继承 Device/zte-xgpon-onu-nand-ubi
# （基础 KERNEL_SIZE := 8192k），再在设备块内覆盖成 16384k。
# 所以只能按 device 块范围取值，不能全文件 grep。若上游改成独立 mk，
# 这里要跟着换路径 —— 找不到就 FATAL，不能静默跳过。
# ---------------------------------------------------------------
ONS="$SRC/target/linux/zte/image/pon-onus.mk"
MK="$SRC/target/linux/zte/image/boards/community/zte_f7005mv3.mk"

if [ -f "$MK" ]; then
  echo "=== profile: ${MK}（上游已改成独立 board mk）==="
  BLK="$(sed -n '/define Device\/zte_f7005mv3/,/^endef/p' "$MK")"
else
  echo "=== profile: ${ONS}（设备块内定义）==="
  [ -f "$ONS" ] || fail "找不到 $ONS —— ZWRT 源码树结构变了"
  BLK="$(sed -n '/define Device\/zte_f7005mv3/,/^endef/p' "$ONS" 2>/dev/null)"
fi

if [ -z "$BLK" ]; then
  fail "没有找到 define Device/zte_f7005mv3 块 —— 产物里不会有本机镜像"
else
  printf '%s\n' "$BLK"
  printf '%s\n' "$BLK" | grep -qE '^\s*KERNEL_SIZE\s*:=\s*16384k' \
    || fail "zte_f7005mv3 的 KERNEL_SIZE 不是 16384k —— 16 MiB 裸 FIT 槽对不上"
  printf '%s\n' "$BLK" | grep -qE 'DEVICE_DTS\s*:=\s*zx279133-zte-f7005mv3' \
    || fail "zte_f7005mv3 的 DEVICE_DTS 不是 zx279133-zte-f7005mv3"
  printf '%s\n' "$BLK" | grep -qF 'zte,f7005mv3' \
    || fail "zte_f7005mv3 的 SUPPORTED_DEVICES 缺 zte,f7005mv3（sysupgrade 会拒刷）"
  echo "=== profile 断言通过 ✓ ==="
fi

# ---------------------------------------------------------------
# 2b. 源码层: Prism 与 NPU TUN 的绑定关系（上游改动会破坏加速路径）
# ---------------------------------------------------------------
PRISM_MK="$SRC/package/fxfall/luci-app-prism/Makefile"
if [ -f "$PRISM_MK" ]; then
  grep -qF 'kmod-npu-tun' "$PRISM_MK" \
    || fail "Prism 的 DEPENDS 里没有 kmod-npu-tun —— 上游改过绑定, 代理将失去 NPU 直通"
  grep -qF 'kmod-tun' "$PRISM_MK" \
    || echo "WARN: Prism Makefile 里看不到 kmod-tun 互斥声明, 请人工复核"
else
  echo "WARN: 找不到 $PRISM_MK —— 上游可能挪了 Prism 目录"
fi
ZTE_MK="$SRC/package/kernel/linux/modules/zte.mk"
if [ -f "$ZTE_MK" ]; then
  grep -qF 'PROVIDES:=kmod-tun' "$ZTE_MK" \
    || fail "kmod-npu-tun 不再 PROVIDES kmod-tun —— 它已不是 tun.ko 的 drop-in 替换, 加速路径失效"
else
  echo "WARN: 找不到 $ZTE_MK, 跳过 npu-tun PROVIDES 断言"
fi

# ---------------------------------------------------------------
# 3. 配置层: 无 Wi-Fi（本机 wifi=0）+ initramfs + Prism NPU 数据面
#
# F7005MV3 是纯 PON 网关：/proc/capability 里 wifi=0，DTS 里没有
# wlan/wlan-1 分区，板子上没有 MT7916。所以这里断的是**反向**条件——
# 任何 Wi-Fi 组件被打开都算错：
#   - mtwifi 驱动装上去没有任何作用，只占内存
#   - wpad 会让 procd 拉起 hostapd/wpa_supplicant 去扫不存在的射频
#   - kmod-mt7915e 更糟：会拉 backports-6.18.55，内核 7.3 编译必挂
#     （wireless_nlevent_flush() 签名变更，ZWRT issue #44）
# 正向断言在 workflow 的 Prepare config 里，这里是第二道闸。
# ---------------------------------------------------------------
if [ -f "$SRC/.config" ]; then
  echo "=== Wi-Fi 应为空（本机无射频）==="
  for sym in \
    PACKAGE_kmod-zte-mt7916-mtwifi \
    PACKAGE_zte-mtwifi-support \
    PACKAGE_kmod-mt7915e \
    PACKAGE_kmod-mt7916-firmware \
    PACKAGE_wpad-openssl \
    PACKAGE_wpad-basic-mbedtls \
    PACKAGE_wpad-basic-wolfssl \
    PACKAGE_wpad-mbedtls \
    PACKAGE_wpad-wolfssl
  do
    if grep -qx "CONFIG_${sym}=y" "$SRC/.config"; then
      fail "CONFIG_${sym}=y —— 本机 wifi=0，不该有任何 Wi-Fi 组件"
    fi
  done
  # 光有 "is not set" 还不够：kmod-cfg80211/mac80211 若被别的包装进来，
  # 同样会把 backports-6.18.55 拖进构建链，内核 7.3 下必挂。
  for sym in kmod-mac80211 kmod-cfg80211 hostapd-common; do
    if grep -qx "CONFIG_PACKAGE_${sym}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${sym}=y —— 本机无 Wi-Fi，这类组件不该出现（会拉 backports 或起空 hostapd）"
    fi
  done
  if [ "$FAIL" -eq 0 ]; then
    echo "=== Wi-Fi 反向断言通过 ✓ ==="
  else
    echo "=== Wi-Fi 断言失败，见上方 FATAL ==="
  fi

  if ! grep -qx 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$SRC/.config"; then
    fail "CONFIG_TARGET_ROOTFS_INITRAMFS 未开 —— 没有 initramfs.itb, 首刷流程第一步就断"
  fi
  if ! grep -qx 'CONFIG_PACKAGE_luci-app-prism=y' "$SRC/.config"; then
    fail "luci-app-prism 未开 —— 本线代理方案缺失（DEFAULT:=n, 必须显式勾选）"
  fi
  if ! grep -qx 'CONFIG_PACKAGE_kmod-npu-tun=y' "$SRC/.config"; then
    fail "kmod-npu-tun 未开 —— Mihomo TUN 走标准 tun.ko, 拿不到 XDP 直灌与硬件校验和卸载"
  fi
  if grep -qx 'CONFIG_PACKAGE_kmod-tun=y' "$SRC/.config"; then
    fail "标准 kmod-tun 回流 —— 与 npu-tun 互斥, 二者同选会让 TUN 加速失效"
  fi
  echo "=== 代理数据面断言 (Prism + npu-tun, 无标准 kmod-tun) ✓ ==="
fi

# ---------------------------------------------------------------
# 4. 产物层: 必须有 initramfs 产物（首刷靠它, 不是可选项）
# ---------------------------------------------------------------
TARGET_DIR="$(ls -d "$SRC"/bin/targets/*/* 2>/dev/null | head -1)"
if [ -n "$TARGET_DIR" ]; then
  INITRAMFS="$(find "$TARGET_DIR" -maxdepth 1 -type f -name '*initramfs*.itb' 2>/dev/null | head -1)"
  if [ -z "$INITRAMFS" ]; then
    fail "产物里没有 *initramfs*.itb —— 首刷的内存启动包缺失, 这套产物没法刷机"
    ls -l "$TARGET_DIR"
  else
    echo "=== initramfs 产物: $(basename "$INITRAMFS") ($(du -h "$INITRAMFS" | cut -f1)) ==="
    # 本机 U-Boot 网口可用（2026-12-04 实测 tftpboot 42 MB 一次性成功），
    # 不像 G7615V2 只能串口 loady，所以这里不做体积告警。
  fi
fi

if [ "$FAIL" -ne 0 ]; then
  echo "FATAL: ZWRT F7005MV3 专属断言未通过, 终止（不进入共用产物校验）"
  exit 1
fi

exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-firmware.sh" "$@"
