#!/bin/bash
# =====================================================================
# ZWRT ZXHN G7615V2 线的产物校验入口
#
# 为什么要单独一个入口:
#   实现本来在 scripts/verify-firmware.sh, 而它被同时写进了多条 workflow 的
#   push paths。GitHub 的 paths 是 OR 语义 —— 只要 commit 里命中任意一个
#   文件就触发 —— 于是"改一次共用校验脚本"会把所有线一起拉起来, 每条
#   3 小时以上白跑。现在共用实现不进任何 paths, 各线引自己的入口文件。
#
# 本脚本在共用校验之前先做 ZWRT 专属的**源码层 + 分区红线 + 代理数据面**断言:
#   G7615V2 的分区布局一旦错位, 后果不是"起不来"而是"把原厂校准区写掉"
#   (parameter tags 的光校准、wlan 的 MT7916 caldata、尾部 BBT)。
#   那类损失不可逆, 所以必须在构建阶段就拦死, 不能等到刷完发现。
#   代理层: Prism 必须配 kmod-npu-tun 且标准 kmod-tun 不能回流, 否则
#   Mihomo 的 TUN 走不到 ndo_xdp_xmit, NPU 硬件加速等于白买。
#
# 参数全部由 workflow 通过环境变量传给 verify-firmware.sh, 见该文件顶部说明。
# =====================================================================

FAIL=0
fail() { printf 'FATAL: %s\n' "$*"; printf '::error::%s\n' "$*"; FAIL=1; }

SRC="${SRC_DIR:-openwrt}"

# ---------------------------------------------------------------
# 1. 源码层: DTS 分区红线
#
# 期望布局（kind 参照 docs/ttl-flash-g7615v2.md 与设备实测 /proc/mtd）:
#   u-boot 0x00000000 0x00300000  | others 0x00300000 0x00200000
#   tagpar 0x00500000 0x00200000  | wlan   0x00700000 0x00200000
#   usercfg 0x00900000 0x00800000 | preplug 0x01100000 0x00600000
#   kernel 0x01700000 0x01000000 (16 MiB)
#   ubi    0x02700000 0x0d800000 (216 MiB)
#   bbt    0x0ff00000 0x00100000 (1 MiB)
#   合计 = 0x10000000 = 256 MiB，正好装进物理容量。
# ---------------------------------------------------------------
DTS="$(find "$SRC/build_dir" -name 'zx279133-zte-g7615v2.dts' 2>/dev/null | head -1)"

if [ -z "$DTS" ]; then
  # build_dir 布局变动不该把好构建判死, 但必须留下痕迹
  echo "WARN: 未在 build_dir 找到解压后的 zx279133-zte-g7615v2.dts, 跳过 DTS 分区断言"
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
  check_reg kernel  "0x01700000 0x01000000" "16 MiB 裸 FIT 槽，与原厂 kernel1 起点对齐"
  check_reg ubi     "0x02700000 0x0d800000" "216 MiB 共享 UBI"
  check_reg bbt_reserved "0x0ff00000 0x00100000" "尾部 1 MiB 硬件坏块表，只读保留"

  # 原厂 48 MiB kernel1 布局是错的那种：写成 0x03000000 会一路压到 0x04700000,
  # 与 216 MiB UBI 的起点冲突，直接产出一个自相矛盾的镜像。
  if grep -qF 'reg = <0x01700000 0x03000000>' "$DTS"; then
    fail "DTS 里 kernel 分区写成了原厂 48 MiB（0x03000000）—— 与 ubi@0x02700000 重叠"
  fi

  # 前六分区（只读保护区）偏移必须一个不差，否则 BOSA 光校准/MAC/caldata 全丢
  for pair in \
    "0x00000000 0x00300000:u-boot" \
    "0x00300000 0x00200000:others" \
    "0x00500000 0x00200000:parameter tags" \
    "0x00700000 0x00200000:wlan" \
    "0x00900000 0x00800000:usercfg" \
    "0x01100000 0x00600000:preplugin"
  do
    reg="${pair%%:*}"; lbl="${pair##*:}"
    if ! grep -qF "reg = <$reg>" "$DTS"; then
      fail "只读分区 '$lbl' 的 reg 不是 <$reg> —— 原厂校准数据位置会被写坏"
    fi
  done
  echo "=== 前六只读分区偏移全部吻合 ✓ ==="

  # LED swap：本机 BOM 把 power/wlan 丝印与 GPIO 接反, 编译期 §6 对调。
  # 校验"实际参与编译的 build_dir 副本"而非仓库源, 否则注入段失效也能过。
  # 期望: led_power=gpio1.6(default on), led-wlan=gpio1.13。
  python3 - "$DTS" <<'PY'
import re, sys
s = open(sys.argv[1], encoding='utf-8').read()
def gpio_of(fn):
    m = re.search(r'function\s*=\s*' + fn + r';\s*\n\s*gpios\s*=\s*<&gpio1\s+(\d+)\s+GPIO_ACTIVE_LOW>', s)
    return m.group(1) if m else None
p, w = gpio_of('LED_FUNCTION_POWER'), gpio_of('LED_FUNCTION_WLAN')
if p != '6' or w != '13':
    print('FATAL: LED swap 未生效: power=gpio1.%s wlan=gpio1.%s (期望 6 / 13)' % (p, w))
    print('::error::LED swap 未生效, 面板电源/WLAN 灯位会与丝印相反')
    sys.exit(1)
print('  ✓ LED swap: power=gpio1.6(丝印电源) wlan=gpio1.13(丝印WLAN)')
PY
  [ "$?" -eq 0 ] || FAIL=1
fi

# ---------------------------------------------------------------
# 2. 源码层: profile 的 KERNEL_SIZE 与设备绑定
# ---------------------------------------------------------------
MK="$SRC/target/linux/zte/image/boards/community/zte_g7615v2.mk"
if [ -f "$MK" ]; then
  grep -qE '^\s*KERNEL_SIZE\s*:=\s*16384k' "$MK" \
    || fail "zte_g7615v2.mk 的 KERNEL_SIZE 不是 16384k —— 16 MiB 裸 FIT 槽对不上"
  grep -qE 'DEVICE_DTS\s*:=\s*zx279133-zte-g7615v2' "$MK" \
    || fail "zte_g7615v2.mk 的 DEVICE_DTS 不是 zx279133-zte-g7615v2"
  grep -qF 'zte,g7615v2' "$MK" \
    || fail "zte_g7615v2.mk 的 SUPPORTED_DEVICES 缺 zte,g7615v2"
else
  fail "找不到 $MK —— ZWRT 源码树结构变了, 或 clone 到了错误的分支"
fi

# ---------------------------------------------------------------
# 2b. 源码层: Mesh 包存在性
#
# 2026-12-24 实机裁定弃 prplmesh（auto-adopt 隐患），改用 AV5 同款 zmesh
# 六包，由 extra.config 显式带入。目录级断言防止 pin 回退到不含 zmesh 的
# 旧 ref（defconfig 会静默丢弃符号，只能等编完在产物层才发现）。
# ---------------------------------------------------------------
for dir in package/fxfall/zmesh/zmesh package/fxfall/zmesh/luci-app-zmesh \
           package/fxfall/zmesh-agent/zmesh-agent; do
  if [ -d "$SRC/$dir" ]; then
    echo "  ✓ 包目录 $dir 存在"
  else
    fail "包目录 $dir 不存在 —— 上游可能改名或重构了 zmesh 包路径"
  fi
done

# ---------------------------------------------------------------
# 2c. 源码层: FTTR 下行 OLT 的前置条件
#
# 用户裁定 V2 也启用 FTTR（zte-fttrd + luci-app-zte-fttr）。这条链路由
# 三部分共同成立，任何一部分缺失都在编译阶段就拦死：
#
#   1) DTS 原生 FTTR 接线：从上游 78e5fc46 起，zx279133-zte-g7615v2.dts
#      已内置全部 9 项（头注释硬件声明 + port@2 mini-OLT 通道骨架 +
#      6 处 DT 属性 + fttr_i2c 节点 + pwm_pins 覆盖 + reset 按键绑定）。
#      不再依赖本地 patch。任何一项缺失都说明 pin 退回到了旧 ref。
#
#   2) 包：package/zte/zte-fttrd 与 package/zte/luci-app-zte-fttr 必须
#      存在于源码树。zte_g7615v2.mk 的 DEVICE_PACKAGES **不带**这两个包
#      （带它们的是 AV5 的 mk），所以必须由 extra.config 显式选入 ——
#      这里"mk 里没有"是**正确**状态，不是缺陷，故只告知不判死。
#
# 校验方式: 先在 build_dir 中找（编译后的副本），找不到则退到源码树原始文件。
# ---------------------------------------------------------------
DTS_F="$SRC/target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615v2.dts"
FOUND_DTS=""
for candidate in \
  "$(find "$SRC/build_dir" -name 'zx279133-zte-g7615v2.dts' 2>/dev/null | head -1)" \
  "$DTS_F"; do
  [ -f "$candidate" ] && { FOUND_DTS="$candidate"; break; }
done

if [ -z "$FOUND_DTS" ]; then
  echo "WARN: 未找到 zx279133-zte-g7615v2.dts（源码树结构变了?）, 跳过 FTTR 断言"
else
  # 2c-1: companion 骨架必须存在（所有 FTTR 节点的前提）
  grep -qF 'compatible = "zte,zx279201";' "$FOUND_DTS" \
    || fail "DTS 里 zx279201 companion 节点不见了 —— 下联光口无从接线"
  grep -qF 'zte,companion-lan = <&zx201_lan>;' "$FOUND_DTS" \
    || fail "DTS 里 &nppt 的 zte,companion-lan 不见了"
  grep -qF 'zte,companion-port;' "$FOUND_DTS" \
    || fail "DTS 里 &nppt 的 zte,companion-port 不见了 —— companion 框架未启用"

  # 2c-2: 上游原生 FTTR 接线 6 项（全部应为 1）
  FTTR_MISSING=""
  for prop in \
    'zte,companion-fttr;' \
    'zte,companion-miniolt;' \
    'zte,miniolt-enable;' \
    'zte,fttr-i2c = <&fttr_i2c>;' \
    'ux3326-reset-gpios = <&zx279201 6 GPIO_ACTIVE_LOW>;' \
    'gpio-controller;'
  do
    grep -qF "$prop" "$FOUND_DTS" || FTTR_MISSING="$FTTR_MISSING [$prop]"
  done
  if [ -n "$FTTR_MISSING" ]; then
    fail "DTS 缺 FTTR 原生节点:$FTTR_MISSING —— 上游 78e5fc46 起应自带, pin 可能回退了旧 ref"
  fi

  # 2c-3: fttr_i2c 节点必须存在（UX3326 BoB 总线）
  grep -qF 'fttr_i2c: i2c-fttr-bob {' "$FOUND_DTS" \
    || fail "DTS 里缺 fttr_i2c (i2c-gpio) 节点 —— UX3326 BoB 总线无法解析"

  # 2c-4: pwm_pins 覆盖释放 p0-9（供电独立索引代码段联合）
  grep -qF '&pwm_pins {' "$FOUND_DTS" \
    || fail "DTS 里缺 &pwm_pins 覆盖 —— FTTR I2C 总线的 p0-9 被 PWM 占用"

  # 2c-5: reset 按键绑定（KEY_RESTART + gpio1_9）
  grep -qF 'linux,code = <KEY_RESTART>;' "$FOUND_DTS" \
    || echo "WARN: DTS 缺 KEY_RESTART reset 按键绑定 —— 是 78e5fc46 才加的新功能"
  echo "  ✓ FTTR 原生接线完整 — 上游 DTS 已包含全部 9 项 FTTR 节点（companion 骨架 + 6 处属性 + fttr_i2c + pwm_pins + reset）"
fi

# 2c-6: FTTR 包源码必须存在（V2 由 extra.config 选入，mk 不带 —— 这是正确状态）
FTTRD_MK="$SRC/package/zte/zte-fttrd/Makefile"
LUCI_FTTR_MK="$SRC/package/zte/luci-app-zte-fttr/Makefile"
if [ -f "$FTTRD_MK" ]; then
  echo "  ✓ package/zte/zte-fttrd/Makefile 存在"
else
  fail "找不到 $FTTRD_MK —— 上游 pin 回退会丢掉 FTTR daemon 源码"
fi
if [ -f "$LUCI_FTTR_MK" ]; then
  echo "  ✓ package/zte/luci-app-zte-fttr/Makefile 存在"
else
  fail "找不到 $LUCI_FTTR_MK —— FTTR 无 LuCI 前端"
fi

# 2c-7: 告知性检查 —— board.mk 不带 FTTR 包是**设计如此**（由 extra.config 选入）
if [ -f "$MK" ]; then
  if grep -qE 'zte-fttrd|luci-app-zte-fttr' "$MK"; then
    echo "  注: zte_g7615v2.mk 的 DEVICE_PACKAGES 直接带了 FTTR 包（与 AV5 同构），本线 extra.config 里的显式钉变成冗余但无害"
  else
    echo "  ✓ zte_g7615v2.mk 不带 FTTR 包（符合预期: 由 extra.config 显式选入）"
  fi
else
  echo "WARN: 找不到 $MK, 跳过 profile 层告知性检查（第 2 段已报 FATAL）"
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
# 3. 配置层: Wi-Fi 双驱动互斥 + Mesh/FTTR 断言 + initramfs + Prism NPU 数据面
# ---------------------------------------------------------------
if [ -f "$SRC/.config" ]; then
  if grep -qx 'CONFIG_PACKAGE_kmod-mt7915e=y' "$SRC/.config" \
     && grep -qx 'CONFIG_PACKAGE_kmod-zte-mt7916-mtwifi=y' "$SRC/.config"; then
    fail "mt76 与 mtwifi 两个驱动同时开了 —— README 明确二者互斥, 必然编不过或运行冲突"
  fi
  # 内核 7.3 下 backports-6.18.55 编不过 (wireless_nlevent_flush 签名变更,
  # ZWRT issue #44)。mtwifi 路线用 in-tree cfg80211.ko，绝不能让这两个符号回来。
  if grep -qx 'CONFIG_PACKAGE_kmod-zte-mt7916-mtwifi=y' "$SRC/.config"; then
    for sym in kmod-mac80211 kmod-cfg80211; do
      if grep -qx "CONFIG_PACKAGE_${sym}=y" "$SRC/.config"; then
        fail "mtwifi 路线下 $sym 被选中 —— 会拉入 backports-6.18.55, 内核 7.3 编译必挂"
      fi
    done
    echo "=== Wi-Fi 路线断言 (mtwifi + in-tree cfg80211, 无 backports) ✓ ==="
  fi

  # Mesh 包显式检查: 2026-12-24 起 V2 用 zmesh 五主包, 禁 prplmesh 两包,
  # .config 里必须为 =y，否则产物校验也会被必检清单拦住。
  for mesh_pkg in zmeshd zmeshd-ir zmesh-ctl zmesh-agent luci-app-zmesh; do
    if ! grep -qx "CONFIG_PACKAGE_${mesh_pkg}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${mesh_pkg} 不是 =y —— V2 必须由 extra.config 显式带入"
    fi
  done
  for forbid_mesh in prplmesh prplmesh-helper; do
    if grep -qx "CONFIG_PACKAGE_${forbid_mesh}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${forbid_mesh}=y —— 已退役的 prplmesh 栈被带回（auto-adopt 隐患）"
    fi
  done
  echo "=== Mesh 包断言 (zmesh 五主包 =y, prplmesh 未选中) ✓ ==="

  # OC 与 IPTV 套件正向断言（与 extra.config / required-packages.txt 对齐）
  for extra_pkg in luci-app-zte-oc luci-app-zte-iptv zte-iptv-omcproxy zte-iptv-msd; do
    if ! grep -qx "CONFIG_PACKAGE_${extra_pkg}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${extra_pkg} 不是 =y —— 与实机方案脱节, 必须由 extra.config 显式带入"
    fi
  done
  echo "=== OC + IPTV 套件断言 (四包在 .config 中为 =y) ✓ ==="

  # FTTR 正向断言: V2 启用 zte-fttrd / luci-app-zte-fttr（用户裁定）
  for fttr_pkg in zte-fttrd luci-app-zte-fttr; do
    if ! grep -qx "CONFIG_PACKAGE_${fttr_pkg}=y" "$SRC/.config"; then
      fail "CONFIG_PACKAGE_${fttr_pkg} 不是 =y —— V2 启用 FTTR, board mk 不自带此包, 必须由 extra.config 显式带入"
    fi
  done
  echo "=== FTTR 正向断言 (zte-fttrd + luci-app-zte-fttr 在 .config 中为 =y) ✓ ==="

  if ! grep -qx 'CONFIG_TARGET_ROOTFS_INITRAMFS=y' "$SRC/.config"; then
    fail "CONFIG_TARGET_ROOTFS_INITRAMFS 未开 —— 没有 initramfs.itb, 首刷流程第一步就断"
  fi
  # Prism 是本线代理方案；勾上它却没勾 npu-tun = 默认软转发, 与选型目的相悖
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
    fail "产物里没有 *initramfs*.itb —— 首刷的 tftpboot 内存启动包缺失, 这套产物没法刷机"
    ls -l "$TARGET_DIR"
  else
    echo "=== initramfs 产物: $(basename "$INITRAMFS") ($(du -h "$INITRAMFS" | cut -f1)) ==="
    # ZWRT U-Boot 支持 tftpboot 0x88000000 + initrd_high=0x8f800000；
    # 超过 32 MiB 时 TFTP 加载耗时明显变长，提醒预留超时。
    SZ=$(stat -c %s "$INITRAMFS" 2>/dev/null || stat -f %z "$INITRAMFS")
    if [ "${SZ:-0}" -gt 33554432 ]; then
      echo "::warning::initramfs 体积 $((${SZ}/1048576)) MiB, tftpboot 加载时间较长, 请确认网络与超时设置"
    fi
  fi
fi

if [ "$FAIL" -ne 0 ]; then
  echo "FATAL: ZWRT G7615V2 专属断言未通过, 终止（不进入共用产物校验）"
  exit 1
fi

exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-firmware.sh" "$@"
