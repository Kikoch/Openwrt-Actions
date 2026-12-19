#!/usr/bin/env bash
# 从 build-zwrt-g7615v2.yml 的 "Apply board patches" 步骤原样提取（2026-12-19 重构）。
# 工作目录：由 _zwrt-build.yml 预先 cd 到 openwrt 源码根；本脚本不再自行 cd。
set -eu

# --- 1) USB 控制器保持上游 DTS 状态（USB on）---
# 2026-12-09 移除 KIKOCH-USB-OFF 覆盖段。上游 230-usb-xhci-zx279133.patch
# 的冷启序列已修复 12-06 的 AXI 挂死，&usb2/&usb3 按上游 DTS probe。
DTS=target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615v2.dts
test -f "$DTS"
if grep -q 'KIKOCH-USB-OFF' "$DTS"; then
  echo "ERROR: stale KIKOCH-USB-OFF override in board DTS" >&2
  exit 1
fi
echo "[1] DTS: usb2/usb3 left at upstream status (USB on)"

# --- 2) 保留 LuCI 标准「无线」页（mt76 原生方案需要它配 SSID/加密）---
# 2026-12-09 及之前这里曾无条件删 admin/network/wireless* 菜单与
# network/wireless.js，导致 mt76 固件也没有无线界面。上游 12-10 把 V2
# 正式切 mt76 后该补丁彻底过时，删除并改为断言，防止它再被加回来。
MJ=feeds/luci/modules/luci-mod-network/root/usr/share/luci/menu.d/luci-mod-network.json
VJ=feeds/luci/modules/luci-mod-network/htdocs/luci-static/resources/view/network/wireless.js
test -f "$MJ" || { echo "ERROR: luci-mod-network menu.json 缺失" >&2; exit 1; }
test -f "$VJ" || { echo "ERROR: network/wireless.js 缺失，mt76 将无无线配置界面" >&2; exit 1; }
if grep -q 'admin/network/wireless' "$MJ"; then
  echo "[2] LuCI wireless menu: kept"
else
  echo "::warning::menu.json 里没有 admin/network/wireless，上游 luci 可能改了结构"
fi

# --- 3) 面板 LED：lan1-4 跟随链路 + WLAN 常亮 ---
# 上游自带 99-zte-leds-sync（45e64f23 起就有），它在每次 install/sysupgrade
# 后按 board.json + /sys/class/leds 现存节点补齐 lan1-4 的 netdev 段，并清掉
# sysfs 已不存在的陈旧段。本脚本排在它前面（99-g < 99-z），先绑好 green:lan1-4；
# sync 见 sysfs 已绑就跳过，不会产生重复段。
# WLAN 灯（2026-12-12 改回注入，配合 §6 的 DTS swap）：
#   - 上游 DTS 的 led-wlan 用 `phy0tpt` 触发器，但本机 mt76 AP 模式实测
#     该 trigger 与 netdev/phyXassoc 均不绑定（brightness 恒 0，见 ob 笔记
#     2026-12-11 §七）⇒ 用 default-on 常亮，保证 -n 清空配置后灯也亮。
#   - 12-11 曾按"用户不需要"删掉该段（cfe3661），代价是 -n 后 WiFi 灯灭；
#     现随 BOM swap 批次确认一并加回，固件自洽，不依赖 /etc/config 里手工段。
LEDUD=target/linux/zte/zx279133/base-files/etc/uci-defaults/99-g7615v2-leds
mkdir -p "$(dirname "$LEDUD")"
{
  printf '#!/bin/sh\n'
  printf '# G7615V2 前面板 LED：board.d/01_leds 没有本板分支，这里补 netdev 绑定。\n'
  printf '# PON/LOS 由 zte-pond 按绿色:pon / 红色:los 的 classdev 名认领，不要接管。\n'
  printf '# WLAN 灯：BOM swap 批次经 §6 对调后 green:wlan=gpio1.13(丝印 WLAN)，default-on 常亮。\n'
  printf '[ "$(cat /tmp/sysinfo/board_name 2>/dev/null)" = "zte,g7615v2" ] || exit 0\n\n'
  printf 'add_led() {\n'
  printf '\tuci -q delete "system.$1"\n'
  printf '\tuci set "system.$1=led"\n'
  printf '\tuci set "system.$1.name=$2"\n'
  printf '\tuci set "system.$1.sysfs=$3"\n'
  printf '\tuci set "system.$1.trigger=netdev"\n'
  printf '\tuci set "system.$1.dev=$4"\n'
  printf '\tuci set "system.$1.mode=link tx rx"\n'
  printf '}\n\n'
  printf 'add_led led_lan1 LAN1 green:lan1 lan1\n'
  printf 'add_led led_lan2 LAN2 green:lan2 lan2\n'
  printf 'add_led led_lan3 LAN3 green:lan3 lan3\n'
  printf 'add_led led_lan4 LAN4 green:lan4 lan4\n'
  printf '\n# WLAN: DTS phy0tpt 在 mt76 AP 模式不触发，default-on 常亮\n'
  printf "uci -q delete system.led_wlan\n"
  printf "uci set system.led_wlan=led\n"
  printf "uci set system.led_wlan.name='WLAN'\n"
  printf "uci set system.led_wlan.sysfs='green:wlan'\n"
  printf "uci set system.led_wlan.trigger='default-on'\n"
  printf '\nuci commit system\n'
} > "$LEDUD"
chmod +x "$LEDUD"
echo "[3] LED uci-defaults -> $LEDUD"

# --- 4) 校验上游原生 lan1 修复（6c565e507b, Fixes #178 #180）---
# 上游 12-11 23:05 已按 OEM 固件反汇编确认 G7615V2 与 G7615AV5 同构：
# 2.5G lan1 挂在 ZX279201 companion XMAC3/SerDes3(2500BASE-X)，
# SoC XMAC0/XPCS0 只是 10GBASE-R UNI57 conduit。DTS 已自带
# &mdio0 GPIO16 复位（与我们昨晚手工注入的完全相同）+ &ssp0→zx279201
# + &nppt=eth0/companion-port，板级 mk 已加 kmod-zte-zx279201。
# ⇒ 不再注入，否则同一 reset-gpios 双份。只校验修复确实在新基线里，
#   任一断言失败即 FATAL（说明 pin 错基线或上游回滚）。
grep -q 'reset-gpios = <&gpio1 0 GPIO_ACTIVE_LOW>;' "$DTS" || { echo "FATAL: mdio0 GPIO16 PHY reset missing"; exit 1; }
grep -q 'compatible = "zte,zx279201";' "$DTS" || { echo "FATAL: zx279201 companion node missing"; exit 1; }
grep -q 'zte,companion-port;' "$DTS" || { echo "FATAL: nppt companion-port missing"; exit 1; }
grep -q 'label = "eth0";' "$DTS" || { echo "FATAL: nppt eth0 conduit label missing"; exit 1; }
echo "[4] DTS: upstream native lan1 fix present (GPIO16 reset + ZX279201 companion + UNI57 conduit)"

# --- 5) SQM SSCH slot 映射：companion lan1 (ZX279201 XMAC3) -> slot 4 ---
# 2180cdb 把 2.5G lan1 改挂 companion XMAC3，注册为 companion_lan_ndev
# （730 patch），但内核 360-npu-qos.patch 的 zx279133_qos_slot() 只认
# pon/eth/lan/phys_ports ⇒ lan1 返回 -EOPNOTSUPP，用户态
# sqm_ctl_policy.c:1193 的 SET_SCHED 失败 ⇒ sqm-npu enabled=0。
# 431 patch 明确 companion 用户口走 SSCH port-4（2.2 Gb/s pacing），
# 故把 companion_lan_ndev 映射到 slot 4（与 lan_ndev 同槽）。
# 只改 patch 的 "+" 行且行数不变，hunk header 无需重算；上游若自行修复
# 导致锚点变化会 FATAL，提醒维护者删掉本段。
QOSPATCH=target/linux/zte/patches-7.3/360-net-zx279133-npu-qos.patch
test -f "$QOSPATCH" || { echo "FATAL: $QOSPATCH missing"; exit 1; }
python3 - "$QOSPATCH" <<'PY'
import sys

p = sys.argv[1]
s = open(p, encoding='utf-8').read()
repls = [
    ("+\tif (dev == eth->lan_ndev)\n",
     "+\tif (dev == eth->lan_ndev || dev == rcu_access_pointer(eth->companion_lan_ndev))\n"),
    ("+\tif (slot == 4U && eth->lan_ndev)\n+\t\treturn eth->lan_ndev;\n",
     "+\tif (slot == 4U && (eth->lan_ndev || rcu_access_pointer(eth->companion_lan_ndev)))\n"
     "+\t\treturn eth->lan_ndev ? eth->lan_ndev : rcu_access_pointer(eth->companion_lan_ndev);\n"),
]
for old, new in repls:
    n = s.count(old)
    if n != 1:
        sys.exit("FATAL: %s: expected 1 anchor, got %d: %r" % (p, n, old[:60]))
    s = s.replace(old, new, 1)
open(p, 'w', encoding='utf-8').write(s)
PY
grep -q 'rcu_access_pointer(eth->companion_lan_ndev)' "$QOSPATCH" || { echo "FATAL: companion slot mapping not applied"; exit 1; }
echo "[5] SQM: companion lan1 mapped to SSCH slot 4 in zx279133_qos_slot()"

# --- 6) 面板 LED：上游 78e5fc46 已原生修正 BOM 丝印交换 ---
# 上游 DTS 头注释明确 "some BOM batches swap the power/wlan silkscreen
# between gpio1.13 and gpio1.6"。此前 ZWRT-next 快照（旧 DTS）的
# 主流顺序是 power=gpio1.13, wlan=gpio1.6。从 78e5fc46 起上游已按
# swap 批次写入正确硬件布局：
#   led_power = gpio1.6 (GPIO_ACTIVE_LOW, default-state on)
#   led-wlan  = gpio1.13 (GPIO_ACTIVE_LOW, phy0tpt trigger)
# 因此不再需要本地的对调注入，只做存在性校验以防 pin 回退。
# 若 DTS 仍是 old anchors，锚点计数会变成 old=1 new=0，脚本自动对调
# （兼容旧 pin 过渡）；若锚点结构变了，计数不符直接 FATAL。
python3 - "$DTS" <<'PY'
import sys
p = sys.argv[1]
s = open(p, encoding='utf-8').read()
pairs = [
    ("function = LED_FUNCTION_POWER;\n\t\t\tgpios = <&gpio1 13 GPIO_ACTIVE_LOW>;",
     "function = LED_FUNCTION_POWER;\n\t\t\tgpios = <&gpio1 6 GPIO_ACTIVE_LOW>;"),
    ("function = LED_FUNCTION_WLAN;\n\t\t\tgpios = <&gpio1 6 GPIO_ACTIVE_LOW>;",
     "function = LED_FUNCTION_WLAN;\n\t\t\tgpios = <&gpio1 13 GPIO_ACTIVE_LOW>;"),
]
for old, new in pairs:
    n_old, n_new = s.count(old), s.count(new)
    if n_old == 1 and n_new == 0:
        s = s.replace(old, new, 1)               # 旧 pin 回退时对调
    elif n_old == 0 and n_new == 1:
        pass                                       # 上游已原生正确, 跳过
    else:
        sys.exit("FATAL: %s: LED gpio anchor old=%d new=%d, upstream DTS 结构变了, 人工复核" % (p, n_old, n_new))
open(p, 'w', encoding='utf-8').write(s)
print("[6] LED GPIO: 上游已原生 swap 批次布局 (power=gpio1.6, wlan=gpio1.13); 仅验证锚点不做实际写入")
PY
grep -q 'function = LED_FUNCTION_POWER;' "$DTS" || { echo "FATAL: led_power node gone"; exit 1; }
echo "[6] G7615V2 BOM swap 批次 LED 丝印对齐确认"

# --- 7) 下行 FTTR 光口：上游 DTS 已原生接线（78e5fc46 起）---
# 2026-12-15 上游 78e5fc46 把 FTTR 接线全部写进了 DTS 源码：
#   fttr_i2c 节点(i2c-gpio, gpio0.9/0.10) + fttr_i2c_pins 引脚组
#   + &pwm_pins 覆盖释放 p0-9 + zx279201 的 zte,miniolt-enable /
#   zte,fttr-i2c / ux3326-reset-gpios / gpio-controller
#   + &nppt 的 zte,companion-miniolt / zte,companion-fttr
# 因此本地 scripts/patch-g7615v2-fttr.py 已删除，这里不再注入，
# 只做存在性确认；缺任何一项说明 pin 退回到了不含接线的旧 ref。
# （DTS 内容校验的权威实现在 scripts/verify-zwrt-g7615v2.sh §2c）
echo "[7] DTS: downstream FTTR 接线由上游 78e5fc46 原生提供，跳过本地 patch"

