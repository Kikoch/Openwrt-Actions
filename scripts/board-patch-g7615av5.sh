#!/usr/bin/env bash
# 从 build-zwrt-g7615av5.yml 的 "Apply board patches" 步骤原样提取（2026-12-19 重构）。
# 工作目录：由 _zwrt-build.yml 预先 cd 到 openwrt 源码根；本脚本不再自行 cd。
set -eu

# --- 1) USB 控制器保持上游 DTS 状态（USB on）---
# 2026-12-09 移除 KIKOCH-USB-OFF 覆盖段。上游 230-usb-xhci-zx279133.patch
# 的冷启序列已修复 12-06 的 AXI 挂死，&usb2/&usb3 按上游 DTS probe。
DTS=target/linux/zte/files/arch/arm64/boot/dts/zte/zx279133-zte-g7615av5.dts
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

