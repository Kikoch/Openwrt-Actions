#!/usr/bin/env bash
# 在编译前把 APK 签名公钥、APK 源默认值（以及可选 fwupdate）注入 buildroot/files/。
# 这些文件随 rootfs 打进固件，使设备开箱信任同签名 APK feed。
#
# 依赖环境变量：
#   DEVICE, EXPECT_BOARD（WITH_FWUPDATE=yes 时必填）,
#   TOPDIR（默认 /workdir/openwrt）,
#   WITH_FWUPDATE（yes/no，默认 yes；PonWrt 线固定传 no）
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
DEVICE="${DEVICE:?DEVICE 必填}"
WITH_FWUPDATE="${WITH_FWUPDATE:-yes}"
PUB_KEY="${GITHUB_WORKSPACE}/configs/apk/public-key.pem"

[ -s "$PUB_KEY" ] || { echo "::error::找不到签名公钥 $PUB_KEY" >&2; exit 1; }

mkdir -p "$TOPDIR/files/etc/apk/keys" \
         "$TOPDIR/files/etc/apk/repositories.d" \
         "$TOPDIR/files/etc/uci-defaults"

# 关键：把固定公钥编进设备 /etc/apk/keys/，否则 apk update 会拒绝
# 由 APK_SIGNING_KEY 签名的 packages.adb（untrusted signature）。
cp "$PUB_KEY" "$TOPDIR/files/etc/apk/keys/public-key.pem"

if [ "$WITH_FWUPDATE" = "yes" ]; then
  BOARD_KEY="$(printf '%s' "${EXPECT_BOARD:?EXPECT_BOARD 必填}" | tr ',' '_')"
  cat > "$TOPDIR/files/etc/uci-defaults/99-kikoch-fwupdate" <<EOF
#!/bin/sh
# 由 Kikoch/PonWrt-Actions 云编译注入：fwupdate 指向本仓库 Releases
uci -q set fwupdate.main.repo='Kikoch/PonWrt-Actions'
uci -q set fwupdate.main.auto_check='1'
uci -q set fwupdate.main.device_match='${BOARD_KEY}'
uci -q commit fwupdate
exit 0
EOF
  chmod 755 "$TOPDIR/files/etc/uci-defaults/99-kikoch-fwupdate"
  echo "fwupdate: repo=Kikoch/PonWrt-Actions device_match=${BOARD_KEY}"
fi

# 通用 OpenWrt/ImmortalWrt SNAPSHOT 源与私有内核 ABI 不兼容，
# 直接禁用，避免 apk upgrade 替换 libc/kernel/base-files 打坏私有驱动链。
cat > "$TOPDIR/files/etc/apk/repositories.d/distfeeds.list" <<'EOF'
# Disabled by Kikoch/PonWrt-Actions: generic OpenWrt SNAPSHOT feeds do not
# match the private kernel ABI. Use customfeeds.list instead.
EOF

cat > "$TOPDIR/files/etc/apk/repositories.d/customfeeds.list" <<EOF
# Kikoch/PonWrt-Actions 用户态 APK 源（同签名密钥，不含内核模块）
https://kikoch.github.io/PonWrt-Actions/packages/${DEVICE}/packages.adb
EOF

echo "apk key: $TOPDIR/files/etc/apk/keys/public-key.pem"
echo "apk feed: https://kikoch.github.io/PonWrt-Actions/packages/${DEVICE}/packages.adb"
