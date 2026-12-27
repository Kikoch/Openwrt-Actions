#!/usr/bin/env bash
# 在编译前把 fwupdate 与 APK 源默认值注入 buildroot/files/。
# 这些文件会随 rootfs 一起打进固件，并在首次启动时生效。
#
# 依赖环境变量：DEVICE, EXPECT_BOARD, TOPDIR（默认 /workdir/openwrt）, ALL_KMODS（yes/no）
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
ALL_KMODS="${ALL_KMODS:-no}"
BOARD_KEY="$(printf '%s' "${EXPECT_BOARD:?EXPECT_BOARD 必填}" | tr ',' '_')"

mkdir -p "$TOPDIR/files/etc/uci-defaults" "$TOPDIR/files/etc/apk/repositories.d"

cat > "$TOPDIR/files/etc/uci-defaults/99-kikoch-fwupdate" <<EOF
#!/bin/sh
# 由 Kikoch/Openwrt-Actions 云编译注入：fwupdate 指向本仓库 Releases
uci -q set fwupdate.main.repo='Kikoch/Openwrt-Actions'
uci -q set fwupdate.main.auto_check='1'
uci -q set fwupdate.main.device_match='${BOARD_KEY}'
uci -q commit fwupdate
exit 0
EOF
chmod 755 "$TOPDIR/files/etc/uci-defaults/99-kikoch-fwupdate"

# 通用 OpenWrt/ImmortalWrt SNAPSHOT 源与 ZWRT 私有内核 7.3.x / ZFP4 ABI 不兼容，
# 直接禁用，避免 apk upgrade 替换 libc/kernel/base-files 打坏私有驱动链。
cat > "$TOPDIR/files/etc/apk/repositories.d/distfeeds.list" <<'EOF'
# Disabled by Kikoch/Openwrt-Actions: generic OpenWrt SNAPSHOT feeds do not
# match ZWRT private kernel / ZFP4 ABI. Use customfeeds.list instead.
EOF

cat > "$TOPDIR/files/etc/apk/repositories.d/customfeeds.list" <<EOF
# Kikoch/Openwrt-Actions 用户态 APK 源（同签名密钥，不含内核模块）
https://kikoch.github.io/Openwrt-Actions/packages/${DEVICE}/packages.adb
EOF
if [ "$ALL_KMODS" = "yes" ]; then
  cat >> "$TOPDIR/files/etc/apk/repositories.d/customfeeds.list" <<EOF
# 专属 kmod 源：与本次固件同签名、同 vermagic（CONFIG_ALL_KMODS=y 构建）
https://kikoch.github.io/Openwrt-Actions/kmod/${DEVICE}/packages.adb
EOF
fi

echo "fwupdate: repo=Kikoch/Openwrt-Actions device_match=${BOARD_KEY}"
echo "apk feed: https://kikoch.github.io/Openwrt-Actions/packages/${DEVICE}/packages.adb"
if [ "$ALL_KMODS" = "yes" ]; then
  echo "kmod feed: https://kikoch.github.io/Openwrt-Actions/kmod/${DEVICE}/packages.adb"
fi
