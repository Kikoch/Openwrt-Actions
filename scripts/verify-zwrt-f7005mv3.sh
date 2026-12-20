#!/bin/bash
# =====================================================================
# ZWRT ZXHN F7005MV3（机型） 线的产物校验入口
#
# 为什么要单独一个入口:
#   实现本来在 scripts/verify-firmware.sh, 而它被同时写进了多条 workflow 的
#   push paths。GitHub 的 paths 是 OR 语义 —— 只要 commit 里命中任意一个
#   文件就触发 —— 于是"改一次共用校验脚本"会把所有线一起拉起来, 每条
#   3 小时以上白跑。现在共用实现不进任何 paths, 各线引自己的入口文件。
#
# 本脚本在共用校验之前先做 ZWRT 专属的**源码层 + 分区红线 + 代理数据面**断言:
#   F7005MV3（机型） 的 kernel 起点是 0x700000（G7615V2 是 0x1700000），差一位就是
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
# 坑: F7005MV3（机型） **没有**独立的 image/boards/community/zte_f7005mv3.mk，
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
# 2b. 源码层: Mesh 包存在 + 必检清单口径一致
#
# 三条 ZWRT 线统一选入 zte-meshd / luci-app-zte-mesh（上游 2563fa1e）。
# F7005MV3（机型） 的 profile 定义在 image/pon-onus.mk 里、继承
# Device/zte-xgpon-onu-nand-ubi，DEVICE_PACKAGES **不含**这两个包，
# 所以只能由 configs/zwrt-f7005mv3/zwrt-f7005mv3-extra.config 显式带入。
# 本机 wifi=0：zte-meshd 的依赖是纯用户态（wifi-scripts / iwinfo /
# libubox / libubus / libblobmsg-json / ucode + ucode-mod-*），
# 不含 kmod、不拉 wpad、不拉 backports（wifi-scripts 只依赖 netifd 与
# ucode-mod-{nl80211,rtnl,ubus,uci,digest}），不会破坏下面的 Wi-Fi
# 反向断言。选入它的唯一目的是三线包集合可逐项对账。
# ---------------------------------------------------------------
MESHD_MK="$SRC/package/zte/zte-meshd/Makefile"
LUCI_MESH_MK="$SRC/package/zte/luci-app-zte-mesh/Makefile"
if [ -f "$MESHD_MK" ]; then
  echo "  ✓ package/zte/zte-meshd/Makefile 存在"
else
  fail "找不到 $MESHD_MK —— 上游 pin 可能回退了, zte-meshd 将进不了镜像"
fi
if [ -f "$LUCI_MESH_MK" ]; then
  echo "  ✓ package/zte/luci-app-zte-mesh/Makefile 存在"
else
  fail "找不到 $LUCI_MESH_MK —— luci-app-zte-mesh 源码缺失"
fi

# 必检清单与源码/配置的口径一致性：清单里必须有这两个包
REQ="${REQUIRED_PKGS:-}"
if [ -n "$REQ" ] && [ -f "$REQ" ]; then
  for pkg in zte-meshd luci-app-zte-mesh; do
    grep -qx "$pkg" "$REQ" \
      || fail "必检清单 $REQ 里没有 $pkg —— 配置选了但清单不校验, mesh 会悄悄丢"
  done
  echo "  ✓ 必检清单含 zte-meshd / luci-app-zte-mesh"
else
  echo "WARN: 未传入可读的 REQUIRED_PKGS(\$REQ='${REQ}'), 跳过清单一致性断言"
fi

# ---------------------------------------------------------------
# 2c. 源码层: 无 FTTR（本机没有 companion 下联光口）
#
# F7005MV3（机型） 的 DTS 里既没有 zx279201 companion 节点，也没有 UX3326 BoB，
# 更没有任何 companion-fttr/fttr-i2c/miniolt 标记（三机型 grep 对照见
# 交付报告）。zte-fttrd 的 DEPENDS 是 @TARGET_zte + kmod-zte-zx279201，
# 只检查"ZX279133 系"，不检查板级节点 —— 若被选中会拉起一个无硬件后端
# 的 daemon, 还会把 kmod-zte-zx279201 拖进来（本机没有 companion 交换
# 芯片, 这个 kmod 只是白占闪存）。所以这里做反向断言。
# ---------------------------------------------------------------
F7_DTS="$SRC/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-f7005mv3.dts"
if [ -f "$F7_DTS" ]; then
  for node in zte,companion-fttr zte,fttr-i2c ux3326-reset-gpios zte,miniolt-enable zte,companion-port; do
    if grep -qF "$node" "$F7_DTS"; then
      fail "F7005MV3（机型） 的 DTS 里出现 '$node' —— 本机没有 ZX279201 companion/UX3326, 板级描述被改错了"
    fi
  done
  echo "  ✓ F7005MV3（机型） DTS 无 companion/FTTR 节点"
else
  echo "WARN: 未找到 $F7_DTS, 跳过无 FTTR 节点断言"
fi

# ---------------------------------------------------------------
# 2d. 源码层: Prism 与 NPU TUN 的绑定关系（上游改动会破坏加速路径）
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
  # 上游 18b484bb 起 npu-tun 从 PROVIDES:=kmod-tun 的 drop-in 改成
  # 依赖 kmod-tun 的 metapackage；两种语义都要能识别，否则追新会误判为回归。
  if grep -qF 'PROVIDES:=kmod-tun' "$ZTE_MK"; then
    echo "  ✓ npu-tun 旧语义: PROVIDES:=kmod-tun（自替 tun.ko）"
  elif grep -qF 'DEPENDS:=@TARGET_zte +kmod-tun +kmod-zte-npu' "$ZTE_MK"; then
    echo "  ✓ npu-tun 新语义: metapackage 依赖 kmod-tun（NPU fastpath 在 tun.ko 内）"
  else
    fail "kmod-npu-tun 语义无法识别（既无 PROVIDES:=kmod-tun，也无 +kmod-tun +kmod-zte-npu 依赖）—— 上游改动需人工复核"
  fi
else
  echo "WARN: 找不到 $ZTE_MK, 跳过 npu-tun 语义断言"
fi

# ---------------------------------------------------------------
# 3. 配置层: 无 Wi-Fi（本机 wifi=0）+ initramfs + Prism NPU 数据面
#
# F7005MV3（机型） 是纯 PON 网关：/proc/capability 里 wifi=0，DTS 里没有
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
  # 覆盖面按"组件族"列全，任一 =y 都判死：
  #   闭源 mtwifi 栈: kmod-zte-mt7916-mtwifi / zte-mtwifi-support /
  #                   luci-app-zte-mtwifi（三者常一起被选中）
  #   原生 mt76 栈  : kmod-mt7915e / kmod-mt7916-firmware / zte-wlan-caldata
  #   完整 hostapd : wpad-openssl / wpad-mbedtls / wpad-wolfssl
  #   精简 hostapd : wpad-basic-mbedtls / wpad-basic-wolfssl
  for sym in \
    PACKAGE_kmod-zte-mt7916-mtwifi \
    PACKAGE_zte-mtwifi-support \
    PACKAGE_luci-app-zte-mtwifi \
    PACKAGE_kmod-mt7915e \
    PACKAGE_kmod-mt7916-firmware \
    PACKAGE_zte-wlan-caldata \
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

  # Mesh 正向 / FTTR 反向（配置层，与 G7615V2 同口径）。
  # 本机 profile 不带 mesh，全靠 extra.config；FTTR 则是本机完全没有的硬件。
  for mesh_pkg in zte-meshd luci-app-zte-mesh; do
    grep -qx "CONFIG_PACKAGE_${mesh_pkg}=y" "$SRC/.config" \
      || fail "CONFIG_PACKAGE_${mesh_pkg} 不是 =y —— 本机 profile 不带 mesh, 全靠 extra.config 显式带入"
  done
  for fttr_pkg in zte-fttrd luci-app-zte-fttr; do
    if grep -qx "CONFIG_PACKAGE_${fttr_pkg}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${fttr_pkg}=y —— 本机无 ZX279201 companion / UX3326 下联光口, 不装 FTTR"
    fi
  done
  echo "=== Mesh 选入 / FTTR 排除 (配置层) ✓ ==="

  if ! grep -qx 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$SRC/.config"; then
    fail "CONFIG_TARGET_ROOTFS_INITRAMFS 未开 —— 没有 initramfs.itb, 首刷流程第一步就断"
  fi
  if ! grep -qx 'CONFIG_PACKAGE_luci-app-prism=y' "$SRC/.config"; then
    fail "luci-app-prism 未开 —— 本线代理方案缺失（DEFAULT:=n, 必须显式勾选）"
  fi
  if ! grep -qx 'CONFIG_PACKAGE_kmod-npu-tun=y' "$SRC/.config"; then
    fail "kmod-npu-tun 未开 —— Mihomo TUN 走标准 tun.ko, 拿不到 XDP 直灌与硬件校验和卸载"
  fi
  if grep -qF 'DEPENDS:=@TARGET_zte +kmod-tun +kmod-zte-npu' "$ZTE_MK" 2>/dev/null; then
    # 新语义: kmod-tun 携带 NPU fastpath, 必须随 npu-tun 一起进产物。
    if ! grep -qx 'CONFIG_PACKAGE_kmod-tun=y' "$SRC/.config"; then
      fail "kmod-tun 未开 —— 上游 npu-tun 已改为依赖它的 metapackage, 缺它拿不到 NPU fastpath"
    fi
    echo "=== 代理数据面断言 (Prism + npu-tun + kmod-tun 新语义) ✓ ==="
  else
    # 旧语义: npu-tun 自替 tun.ko, 标准 kmod-tun 回流会脱速。
    if grep -qx 'CONFIG_PACKAGE_kmod-tun=y' "$SRC/.config"; then
      fail "标准 kmod-tun 回流 —— 与 npu-tun 互斥, 二者同选会让 TUN 加速失效"
    fi
    echo "=== 代理数据面断言 (Prism + npu-tun, 无标准 kmod-tun) ✓ ==="
  fi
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
  echo "FATAL: ZWRT F7005MV3（机型） 专属断言未通过, 终止（不进入共用产物校验）"
  exit 1
fi

exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-firmware.sh" "$@"
