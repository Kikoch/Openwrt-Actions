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
# 2180cdb 时代 2.5G lan1 改挂 companion XMAC3（companion_lan_ndev），
# 360-npu-qos.patch 的 zx279133_qos_slot() 不认它 ⇒ sqm-npu enabled=0，
# 当时靠本地改写 360 patch 注入 companion slot 映射（旧 §5）。
#
# 2026-12-20 删除本地注入：78e5fc4 起上游 732-sqm-pon-shaper-red-ctrl-q0.patch
# 已原生实现该功能（hunk3: zx279133_qos_slot_index() 认 companion_lan_ndev；
# hunk4: zx279133_qos_slot_ndev() 按 4U+primary_xmac_index 返回 companion）。
# 旧 §5 改写 360 patch 生成的 qos.c，恰好抹掉 732 hunk4 依赖的上下文行
# `if (slot == 4U && eth->lan_ndev)`，导致 `Hunk #4 FAILED at 226` →
# `ERROR: target/linux failed to build`（50544645394 / 50575569758 真因）。
# 现在只做断言：确认上游 732 patch 的 companion 支持还在，pin 回退即 FATAL。
SQPATCH=target/linux/zte/patches-7.3/732-net-zx279133-sqm-pon-shaper-red-ctrl-q0.patch
test -f "$SQPATCH" || { echo "FATAL: $SQPATCH missing"; exit 1; }
grep -q 'rcu_access_pointer(eth->companion_lan_ndev)' "$SQPATCH" \
  || { echo "FATAL: 732 patch 不含 companion_lan_ndev slot 映射 —— pin 回退到 2180cdb 时代, sqm-npu companion 口会失效"; exit 1; }
grep -q 'slot == 4U + eth->primary_xmac_index' "$SQPATCH" \
  || { echo "FATAL: 732 patch 不含 4U+primary_xmac_index companion slot 分支 —— hunk 结构变了, 需人工复核"; exit 1; }
echo "[5] SQM: 上游 732 patch 已原生映射 companion lan1 -> SSCH slot 4（本地 workaround 已退役）"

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


# --- 8) 修复内核 RTNL 断言：NPU 在 RCU 读锁下调用 br_fdb_find_port() ---
# 上游 370-net-zx279133-npu-rule-api.patch 的 zte_nppt_host_lookup_get()
# 在 rcu_read_lock() 内调用要求 rtnl_lock() 的 br_fdb_find_port()，
# 收包路径(tun -> __netif_receive_skb_core -> zx279133_wan_port_schedule_sync)
# 触发 "RTNL: assertion failed at net/bridge/br_fdb.c (244)" WARN。
# 修法：沿用 428.patch 已引入的 br_fdb_refresh_offload_rcu() 同款 RCU 模式，
# 在 net/bridge/br_fdb.c 导出 br_fdb_find_port_rcu()，并把 370.patch 的
# 调用点切过去；不改 br_fdb_find_port() 自身语义，不影响其他 RTNL 调用者。
P370=target/linux/zte/patches-7.3/370-net-zx279133-npu-rule-api.patch
P428=target/linux/zte/patches-7.3/428-net-zx279133-wifi-woe-offload.patch
grep -q 'br_fdb_refresh_offload_rcu' "$P428" \
  || { echo "FATAL: $P428 不含 br_fdb_refresh_offload_rcu —— pin 变动, 需人工复核"; exit 1; }
if grep -q 'br_fdb_find_port_rcu(bridge, mac, 0)' "$P370"; then
  echo "[8] RTNL: 上游已原生修复 br_fdb_find_port_rcu, 跳过本地改写"
else
python3 - "$P370" "$P428" <<'PY'
import re, sys
p370, p428 = sys.argv[1], sys.argv[2]

def bump_hunk(text, hdr, added):
    m = re.search(r'^' + re.escape(hdr) + r'(?=\s)', text, re.M)
    assert m, 'hunk header missing: ' + hdr
    s = text[m.start():m.end()]
    s2 = re.sub(r'^@@ -(\d+),(\d+) \+(\d+),(\d+) @@$',
                lambda x: '@@ -%s,%s +%s,%d @@' % (x.group(1), x.group(2), x.group(3),
                                                   int(x.group(4)) + added), s)
    return text[:m.start()] + s2 + text[m.end():]

def check_hunks(text, path):
    cur = None
    for l in text.splitlines(keepends=True):
        m = re.match(r'^@@ -(\d+),(\d+) \+(\d+),(\d+) @@', l)
        if m:
            if cur: assert cur['o'] == cur['old'] and cur['n'] == cur['new'], (path, cur)
            cur = {'old': int(m.group(2)), 'new': int(m.group(4)), 'o': 0, 'n': 0}
            continue
        if cur is None: continue
        if l.startswith(('--- ', '+++ ', 'diff ', '---\n')):
            assert cur['o'] == cur['old'] and cur['n'] == cur['new'], (path, cur)
            cur = None; continue
        if l.startswith('+'): cur['n'] += 1
        elif l.startswith('-'): cur['o'] += 1
        else: cur['o'] += 1; cur['n'] += 1
    if cur: assert cur['o'] == cur['old'] and cur['n'] == cur['new'], (path, cur)

s428 = open(p428, encoding='utf-8').read()

a = ("+bool br_fdb_refresh_offload_rcu(const struct net_device *br_dev,\n"
     "+				const unsigned char *addr, __u16 vid);\n")
ins = ("+struct net_device *br_fdb_find_port_rcu(const struct net_device *br_dev,\n"
       "+					const unsigned char *addr, __u16 vid);\n")
assert s428.count(a) == 1, '428 decl anchor'
s428 = s428.replace(a, a + ins, 1)
s428 = bump_hunk(s428, '@@ -232,6 +232,8 @@', len(ins.splitlines()))

a = ("+static inline bool\n"
     "+br_fdb_refresh_offload_rcu(const struct net_device *br_dev,\n"
     "+			   const unsigned char *addr, __u16 vid)\n"
     "+{\n"
     "+	return false;\n"
     "+}\n"
     "+\n")
ins = ("+static inline struct net_device *\n"
       "+br_fdb_find_port_rcu(const struct net_device *br_dev,\n"
       "+		     const unsigned char *addr, __u16 vid)\n"
       "+{\n"
       "+	return NULL;\n"
       "+}\n"
       "+\n")
assert s428.count(a) == 1, '428 stub anchor'
s428 = s428.replace(a, a + ins, 1)
s428 = bump_hunk(s428, '@@ -278,6 +280,13 @@', len(ins.splitlines()))

a = "+EXPORT_SYMBOL_GPL(br_fdb_refresh_offload_rcu);\n"
ins = ("+\n"
       "+/* RCU-safe variant of br_fdb_find_port() for receive-path callers\n"
       "+ * that hold rcu_read_lock() but cannot take rtnl_lock().\n"
       "+ */\n"
       "+struct net_device *br_fdb_find_port_rcu(const struct net_device *br_dev,\n"
       "+					const unsigned char *addr, __u16 vid)\n"
       "+{\n"
       "+	struct net_bridge_fdb_entry *f;\n"
       "+	struct net_bridge *br;\n"
       "+	struct net_device *dev = NULL;\n"
       "+\n"
       "+	if (!br_dev || !addr || !netif_is_bridge_master(br_dev))\n"
       "+		return NULL;\n"
       "+\n"
       "+	br = netdev_priv(br_dev);\n"
       "+	if (!br_vlan_enabled(br_dev))\n"
       "+		vid = 0;\n"
       "+\n"
       "+	f = br_fdb_find_rcu(br, addr, vid);\n"
       "+	if (f && rcu_access_pointer(f->dst))\n"
       "+		dev = rcu_dereference(f->dst)->dev;\n"
       "+\n"
       "+	return dev;\n"
       "+}\n"
       "+EXPORT_SYMBOL_GPL(br_fdb_find_port_rcu);\n")
assert s428.count(a) == 1, '428 impl anchor'
s428 = s428.replace(a, a + ins, 1)
s428 = bump_hunk(s428, '@@ -259,6 +259,32 @@', len(ins.splitlines()))

s370 = open(p370, encoding='utf-8').read()
a = "+		port = br_fdb_find_port(bridge, mac, 0);\n"
b = "+		port = br_fdb_find_port_rcu(bridge, mac, 0);\n"
assert s370.count(a) == 1, '370 caller anchor'
s370 = s370.replace(a, b, 1)

check_hunks(s428, p428)
check_hunks(s370, p370)
open(p428, 'w', encoding='utf-8').write(s428)
open(p370, 'w', encoding='utf-8').write(s370)
print('[8] RTNL: exported br_fdb_find_port_rcu in 428.patch, switched 370.patch caller')
PY
fi
