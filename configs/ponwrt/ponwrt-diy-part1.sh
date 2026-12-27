#!/bin/bash
# DIY 前置脚本（feeds 更新前执行）
#
# =====================================================================
# 现行策略（2026-11-11 复核）：纯上游基线 + 两个可开关的上游定点修复。
#   - 源码：pin 到 pbs05/ponwrt master HEAD（当前 d9dd3a49f7，内核 6.18.60）
#   - feeds：跟随源码自带 feeds.conf.default（不钉版本，等同官方 CI）
#   - 补丁：仅 947 SRAM 拥塞剖面（本脚本注入）与 949 MBI RX 溢出复位
#     （feeds install 后由 scripts/apply-pon-driver-patches.sh 注入），
#     两者都能通过 workflow_dispatch 关掉。不再叠加任何自创改法。
#
# CVE-2026-98432（Linux 6.18.55，IPv4 TCP ireq_opt UAF，CVSS 9.8）：
#   修复在 6.18.56，本线内核 6.18.60 已含。历史上的
#   patches/kernel/960-CVE-2026-98432-*.patch、CVE_98432_FIX 开关、
#   内核版本判断与源码断言、设备侧 nftables 缓解规则全部已删除；
#   编译链路里不再有任何 CVE 相关脚本、配置或校验。不要回加。
#
# 历史教训（为什么不再自创补丁）：
#   - run #23：本地 999 号 QoS 补丁被上游 925 补丁重新引入同一行而失效，
#     编译 36 分钟后才被源码断言拦下。
#   - run #36：组 ID 碰撞（hardware-support 撞钉死 feeds 的 sane-backends），
#     本质是"钉死旧 feeds + 上游新增包"造成的，靠本地 sed 打补丁治标。
#   - CVE 回移补丁需要随内核版本判断跳过，内核 bump 后成了纯负资产。
#
# 其余已知项：
#   - lan2/lan3 吞吐受 QDMA SRAM 动态阈值影响，由 947 本地修正（PR #64 未合并）。
#   - lan1 2.5G 冷启动：上游 69cd3e269 已自修（10ms/20ms），无需本地改。
#
# PonWrt 的 feeds.conf.default 已自带 PON 驱动/用户态源，无需额外添加。
# luci-app-openclash 走 immortalwrt/luci 自带，当前 HEAD 已含（167 个应用）。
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


# ---------------------------------------------------------------
# 947 SRAM 拥塞剖面 (2026-11-04 引入, 上游 pbs05/ponwrt PR #64)
#
# 症状: XG-040G-MD 的 lan2/lan3 互联网方向吞吐被卡在 ~300-500 Mbps,
#       内网 iperf3 正常, lan1(2.5G)/lan4 正常 (上游 issue #50 同机型报告)。
#
# 根因: AN7581 默认开启 TX 拥塞丢弃, 但从没编程动态阈值 ->
#       遗留的 channel/queue 最小值只有 22/2 ->
#       2.5G 入向突发打向 1G 出口时, 即使平均只有 500 Mbps 也提前丢包。
#       PR #64 按 AN7581 SDK 的 16K SRAM 剖面初始化 total/channel/queue
#       三级阈值 + DEI 半值边界 + 250us 动态重算, 只对
#       airoha_is_7581() 且 QDMA0/QDMA1 且 16384 描述符池生效。
#
# 状态 (2026-12-27 复核): 上游已合入 PR #64 同款补丁 ——
#       pbs05/ponwrt@c2dec6dfb 的 target/linux/airoha/patches-6.18/ 自带
#       947-net-airoha-initialize-{lan,wan}-sram-congestion.patch,
#       与本地 947-01/02 逐字节一致。再往同目录复制会造成重复打补丁,
#       内核 patch-kernel.sh 直接失败 -> target/linux failed to build
#       (run 52117159254 实测)。
#       因此下面按 sha256 做幂等注入: 上游已含同内容补丁就跳过,
#       仅在上游回退/未合入时才补上。sram_fix=no 仍可强制关闭。
#
# 两个补丁有依赖: WAN 那个的上下文引用 LAN 那个新加的函数,
# 必须严格按 01 -> 02 顺序应用, 文件名前缀已保证字母序。
# ---------------------------------------------------------------
SRAM_FIX="${WITH_SRAM_FIX:-1}"
if [ "$SRAM_FIX" = "1" ]; then
  PATCH_ROOT="${GITHUB_WORKSPACE:-$(cd "$(dirname "$0")" && pwd)}/patches/airoha-kernel"
  DEST=target/linux/airoha/patches-6.18
  if [ ! -d "$DEST" ]; then
    echo "FATAL: 找不到 $DEST (target/linux/airoha 布局变了?)"
    exit 1
  fi
  INJECTED=0
  for p in 947-01-net-airoha-initialize-lan-sram-congestion.patch \
           947-02-net-airoha-initialize-wan-sram-congestion.patch; do
    if [ ! -f "$PATCH_ROOT/$p" ]; then
      echo "FATAL: 缺少 $PATCH_ROOT/$p"
      exit 1
    fi
    # 按内容哈希判定, 不受上游改文件名影响: 已存在同内容补丁就绝不重复注入
    HASH="$(sha256sum "$PATCH_ROOT/$p" | awk '{print $1}')"
    if sha256sum "$DEST"/*.patch 2>/dev/null | grep -qi "^$HASH"; then
      echo "上游已含同内容补丁, 跳过注入: $p"
      continue
    fi
    # 防止上游改了内容但文件名仍是 947-01/02 的旧副本残留
    if [ -f "$DEST/$p" ]; then
      echo "FATAL: $DEST/$p 已存在但内容不同, 需人工核对上游 947 补丁差异"
      exit 1
    fi
    cp "$PATCH_ROOT/$p" "$DEST/$p"
    echo "已安装内核补丁: $DEST/$p"
    INJECTED=$((INJECTED + 1))
  done
  if [ "$INJECTED" -gt 0 ]; then
    echo "=== 947 SRAM 拥塞剖面已注入 $INJECTED 个补丁: AN7581 QDMA0(16K池) 按 SDK 阈值初始化 ==="
  else
    echo "=== 947 SRAM 拥塞剖面已由上游提供, 无需本地注入 ==="
  fi
else
  echo "=== WITH_SRAM_FIX=0: 跳过 947 SRAM 拥塞剖面 (上游默认行为) ==="
fi

exit 0
