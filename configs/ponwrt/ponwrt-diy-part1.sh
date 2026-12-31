#!/bin/bash
# DIY 前置脚本（feeds 更新前执行）
#
# 2027-01-01: 947 SRAM / 949 MBI / aironpu feed 的构建期注入已全部移入
# Kikoch/ponwrt xg040g-md 的提交（feeds.conf / 9999-*.patch / package/）。
# 这里只剩与源码无关的缓存卫生。

set -u

# ---------------------------------------------------------------
# 清掉 dl 缓存里被还原出来的 go-mod-cache
#
# 症状：yq（Go 包）三次 make 都失败，报 "no required module provides package ..."，
#   而那些文件在磁盘上确实存在 —— Go 的 module loader 看不到它们。
# 成因：actions/cache 的 restore-key 兜底还原出来的 go-mod-cache 残缺，
#   而构建期 GOPROXY=off，缺东西不会去补，重试必然复现。
# 处理：删掉让它重新下载。这不是补丁，是缓存卫生，不改任何源码。
# ---------------------------------------------------------------
for d in "$PWD/dl/go-mod-cache" /workdir/openwrt/dl/go-mod-cache; do
  if [ -d "$d" ]; then
    echo "删除还原出来的 go-mod-cache: $d (不可信, 见脚本注释)"
    rm -rf "$d"
  fi
done

echo "=== ponwrt-diy-part1: 缓存卫生完成 ==="
exit 0
