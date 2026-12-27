#!/usr/bin/env bash
# 从本次编译产物生成 fwupdate 可识别的 Release 镜像与 tag。
#
# fwupdate (fxfall/ZWRT) 要求 Release 附件名满足：
#   <任意前缀>-r<count>[+<count>]-<hash>.bin
# 其中 revision 必须与固件 /etc/openwrt_release 的 DISTRIB_REVISION 相同
# （= openwrt/bin/targets/zte/zx279133/version.buildinfo），设备名 token 要能从
# /tmp/sysinfo/board_name 自动匹配。.bin 与 sysupgrade.itb 字节完全一致。
#
# 依赖环境变量：TOPDIR, FIRMWARE, EXPECT_PROFILE, EXPECT_BOARD, DEVICE
set -euo pipefail

TOPDIR="${TOPDIR:-/workdir/openwrt}"
FIRMWARE="${FIRMWARE:?FIRMWARE 必填}"
EXPECT_PROFILE="${EXPECT_PROFILE:?EXPECT_PROFILE 必填}"
EXPECT_BOARD="${EXPECT_BOARD:?EXPECT_BOARD 必填}"
DEVICE="${DEVICE:?DEVICE 必填}"
BOARD_KEY="$(printf '%s' "$EXPECT_BOARD" | tr ',' '_')"

REVISION="$(tr -d '[:space:]' < "$TOPDIR/bin/targets/zte/zx279133/version.buildinfo")"
if ! printf '%s' "$REVISION" | grep -qE '^r[0-9]+(\+[0-9]+)?-[0-9a-f]+$'; then
  echo "::error::version.buildinfo 中的 REVISION 格式异常: '$REVISION'" >&2
  exit 1
fi

# 定位本设备的 squashfs-sysupgrade 镜像
IMG=""
for cand in "$FIRMWARE"/*"${EXPECT_PROFILE}"*squashfs-sysupgrade*.itb \
            "$FIRMWARE"/*"${EXPECT_PROFILE}"*squashfs-sysupgrade*.bin; do
  [ -f "$cand" ] && { IMG="$cand"; break; }
done
[ -n "$IMG" ] || { echo "::error::找不到 ${EXPECT_PROFILE} 的 sysupgrade 镜像" >&2; exit 1; }

ASSET="zwrt-zte-zx279133-${BOARD_KEY}-${REVISION}.bin"
printf '%s' "$REVISION" | grep -qE '^r[0-9]+' || exit 1
cp -f "$IMG" "$FIRMWARE/$ASSET"
cmp -s "$IMG" "$FIRMWARE/$ASSET"

TAG="ZWRT_${DEVICE}_${REVISION}"
echo "fwupdate asset: $ASSET (from $(basename "$IMG"))"
echo "release tag:    $TAG"
echo "sha256:         $(sha256sum "$FIRMWARE/$ASSET" | cut -d' ' -f1)"

{
  echo "REVISION=$REVISION"
  echo "RELEASE_TAG=$TAG"
  echo "FWUPDATE_ASSET=$ASSET"
} >> "$GITHUB_ENV"
