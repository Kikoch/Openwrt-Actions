#!/bin/bash
# DIY 前置脚本（feeds 更新前执行）
#
# =====================================================================
# 现行策略（2026-12-25 切换谱系）：
#   - 源码：Kikoch/immortalwrt@pon-xg040g-inline-20261225
#     (ImmortalWrt b84931d5b / Linux 6.18.68 + wuziwei airoha PON 补丁栈
#      + pbs05 PON 驱动/用户态内联包)；pin 由看门狗跟随分支 HEAD。
#   - feeds：跟随源码自带 feeds.conf.default，不再叠加旧 pbs05/ponwrt 的 pin。
#   - 补丁：不再做构建期补丁注入 —— 947 SRAM 拥塞剖面已静态内联在源码树的
#     target/linux/airoha/patches-6.18/，949 MBI 自愈由 r72 驱动自带，
#     EN8811H 复位时序 10ms/20ms 已在新树 DTS 内。本脚本只做缓存卫生、
#     外置诊断 feed 注册与 feeds.conf.default 语法预检。
# =====================================================================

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

# ---------------------------------------------------------------
# 注册 NPU 观测插件 feed (2026-12-08, 12-07 分析遗留待办落地)
#
# 包: Enceka/luci-app-airoha-npu (v1.4.0, Airoha SoC 状态观测)
# 选择理由 (详见 ob [[2026-12-07 Enceka 两个仓库对 16.1 的优劣分析]] §4.2):
#   MD 纯有线板无 npu@/reserved-memory 节点 -> NPU 项恒空(硬件拓扑, 非 bug);
#   引入价值在诊断: PSE 队列水位/丢包偏移、QDMA0 WRED、PPE 流表、终端下钻。
# 依赖: CONFIG_BUSYBOX_CONFIG_DEVMEM=y (已加进 ponwrt-extra.config)。
#
# ⚠️ 结构要求: 必须 src-link + 本地 clone + **子目录化**, 不能用 src-git:
#   feeds 工具的 scan.mk 按文本 grep 'call BuildPackage' 登记包 —— luci 系
#   Makefile 尾部那行 "# call BuildPackage" 注释正是靠 grep 命中被登记的
#   (官方 luci feed 全部如此, 不能删)。但该仓库 Makefile 在 feed 根目录:
#   grep 命中后, sed 先剥 "feeds/aironpu/" 前缀, 再剥 "#/Makefile:..." 时
#   只剩 "Makefile:# call..." 无斜杠可匹配 -> 垃圾行残留进 FILELIST,
#   随后 xargs 按空白拆分把它当文件名, index 生成失败 ->
#   "Ignoring feed 'aironpu' - index missing" (run 48062515588 实测)。
#   修法: clone 到 openwrt 外(../aironpu), 再把仓库内容整体移入
#   luci-app-airoha-npu/ 子目录 —— 与官方 luci feed 包结构一致, scan 归约
#   正常输出 luci-app-airoha-npu (本地已用 ln -s + scan.mk 同款管道验证)。
# 位置必须在这里 (diy-part1, feeds update 之前): src-link 行要赶在
#   `./scripts/feeds update -a` 读 feeds.conf.default 之前落盘, 且目录
#   已经存在 (src-link 不做拉取, 只 ln -s)。
# 固定 commit 6bfd387 (12-08 含 wired-only 适配 + 802.1Q VLAN 流路径修复)。
# 幂等: 已存在同名 feed 行则跳过 (手动重跑不重复追加)。
# ---------------------------------------------------------------
NPU_SRC_DIR="$PWD/../aironpu"
if ! grep -q '^src-link aironpu ' feeds.conf.default 2>/dev/null; then
  if [ ! -d "$NPU_SRC_DIR/.git" ]; then
    echo "=== 克隆 NPU 观测插件: Enceka/luci-app-airoha-npu@6bfd387 ==="
    git clone -q https://github.com/Enceka/luci-app-airoha-npu.git "$NPU_SRC_DIR"
    # 显式抓取并 checkout 目标 commit (depth=1 克隆默认只有 HEAD):
    # 即使上游 main 已前进, 也只编 pin 的 6bfd387。
    git -C "$NPU_SRC_DIR" fetch -q --depth 1 origin 6bfd3877bae156ce6376cedf307259eccd1693b2 \
      && git -C "$NPU_SRC_DIR" checkout -q 6bfd3877bae156ce6376cedf307259eccd1693b2
  fi
  # 子目录化 (见上方 ⚠️): 仓库根 Makefile 会踩 scan.mk 归约缺陷, 移入
  # luci-app-airoha-npu/ 子目录后按官方 luci feed 结构正常登记。幂等:
  # clone 后首次执行移动, 重跑时子目录已存在则跳过。
  if [ ! -d "$NPU_SRC_DIR/luci-app-airoha-npu" ]; then
    mkdir -p "$NPU_SRC_DIR/luci-app-airoha-npu"
    # 不移动 .git (保持 src 根部的仓库元数据独立)
    find "$NPU_SRC_DIR" -maxdepth 1 -mindepth 1 ! -name '.git' ! -name 'luci-app-airoha-npu' \
      -exec mv {} "$NPU_SRC_DIR/luci-app-airoha-npu/" \;
    echo "=== 已将 aironpu 仓库内容移入 luci-app-airoha-npu/ (scan 归约兼容) ==="
  fi
  # src-link 的 init 是 `ln -s 源 目标`, 且 update 时若 relocation 变会
  # rm -rf 重建 —— 源目录必须在 feeds/ 之外 (这里是 openwrt/../aironpu),
  # 否则 rm -rf 会自删。
  echo "src-link aironpu $NPU_SRC_DIR" >> feeds.conf.default
  echo "=== 已注册 NPU 观测插件 feed: src-link aironpu @6bfd387 ==="
else
  echo "=== NPU feed 已存在, 跳过注册 ==="
fi
# 语法预检: feeds.conf.default 不允许"只有 # 的行"(scripts/feeds exit 25)。
grep -nE '^#[[:space:]]*$' feeds.conf.default && {
  echo "FATAL: feeds.conf.default 含只有 # 的行 (diy-part1 追加后引入?), 见 workflow Load feeds 步骤"
  exit 1
} || true

echo "=== ponwrt-diy-part1 完成 ==="
exit 0
