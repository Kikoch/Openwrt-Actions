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

  # 下行 FTTR 接线（编译期 §7 注入）：缺任一项 ⇒ 内核不建 fttr0 / mini-olt，
  # 或 zte-fttrd 解析不到 UX3326 总线 / miniolt_power 返回 -ENODEV。
  # 断言的是 build_dir 的实际副本，注入脚本静默失效能在这里被抓住。
  for want in 'fttr_i2c: i2c-fttr-bob {' \
              'fttr_i2c_pins: fttr-i2c-pins {' \
              'zte,miniolt-enable;' \
              'zte,fttr-i2c = <&fttr_i2c>;' \
              'ux3326-reset-gpios = <&zx279201 6 GPIO_ACTIVE_LOW>;' \
              'zte,companion-miniolt;' \
              'zte,companion-fttr;'; do
    grep -qF "$want" "$DTS" || fail "DTS 缺 FTTR 接线: $want（下行光口不会工作）"
  done
  echo "  ✓ 下行 FTTR 接线: fttr0/UNI56 + mini-OLT/0x0701 + UX3326 i2c"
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
# 3. 配置层: Wi-Fi 双驱动互斥 + initramfs + Prism NPU 数据面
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
    fail "产物里没有 *initramfs*.itb —— 首刷的 loady 内存启动包缺失, 这套产物没法刷机"
    ls -l "$TARGET_DIR"
  else
    echo "=== initramfs 产物: $(basename "$INITRAMFS") ($(du -h "$INITRAMFS" | cut -f1)) ==="
    # loady 实测约 0.55 MiB/min（本机 U-Boot 网口只发不收, 只能串口灌）。
    # 超过 32 MiB 意味着单次要传一小时以上, 大概率中途断, 在这里提醒。
    SZ=$(stat -c %s "$INITRAMFS" 2>/dev/null || stat -f %z "$INITRAMFS")
    if [ "${SZ:-0}" -gt 33554432 ]; then
      echo "::warning::initramfs 体积 $((${SZ}/1048576)) MiB, loady 串口灌入预计超过 60 分钟"
    fi
  fi
fi

if [ "$FAIL" -ne 0 ]; then
  echo "FATAL: ZWRT G7615V2 专属断言未通过, 终止（不进入共用产物校验）"
  exit 1
fi

exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-firmware.sh" "$@"
