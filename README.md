# Openwrt-Actions

> **About（仓库简介，填到 GitHub → About → Description）**
> Cloud-build OpenWrt / ImmortalWrt / PonWrt / ZWRT firmware with GitHub Actions: pinned source, artifact-level verification before release. Targets Nokia XG-040G-MD (Airoha AN7581 XG-PON), Cudy TR3000 (MT7981), ZTE ZXHN G7615V2, ZTE ZXHN G7615AV5 and ZTE ZXHN F7005MV3（机型） (all three ZTE ZX279133).

基于 GitHub Actions 云编译固件（模板来自 [P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt)）。
同一仓库维护**五条固件编译线**，产物层校验脚本按线隔离。

设计原则：**源码定版、产物先校验后发布。** 编译成功不等于固件能用 —— `.config` 看着对，产物里可能根本没有目标设备的镜像。

## 编译线

| # | Workflow | 设备 / SoC | 源码 | 状态 |
|---|----------|-----------|------|------|
| 1 | `build-ponwrt-xg040g.yml` | Nokia XG-040G-MD (UBI) / Airoha AN7581 | [pbs05/ponwrt](https://github.com/pbs05/ponwrt)，`REPO_REF` 由看门狗跟随 master HEAD 自动抬升（当前 `d9dd3a49f7`） | 主力，保留 XG-PON 光口 |
| 2 | `build-immortalwrt-cudy-tr3000.yml` | Cudy TR3000 / MT7981B | ImmortalWrt 稳定分支（自动探测 + 增量编译） | 日常使用，含 QModem 套件 |
| 3 | `build-zwrt-g7615v2.yml` | ZTE ZXHN G7615V2 / ZX279133（联通 FTTR 主网关） | [fxfall/ZWRT](https://github.com/fxfall/ZWRT) `next`；wrapper 默认 pin `18b484bb`（与 AV5 同步，2026-12-19 追新），日常由 auto-track 每日派发 `source_ref` 覆盖 | 含 zram / NPU-SQM；Wi-Fi 走原生 mt76；FTTR 下行接线由上游 DTS（78e5fc46 起）原生提供，本地 patch 已删；2026-12-19 起构建回到 **main**（旧 `verify-192-upstream` 分支已冻结）|
| 4 | `build-zwrt-f7005mv3.yml` | ZTE ZXHN F7005MV3（机型） / ZX279133（10G-EPON/XG-PON ONU） | 同上 `next` | 与线 3 **软件包集合除 Wi-Fi 外完全一致**；本机 `wifi=0` 无射频、无 wlan 分区 ⇒ **不带任何 Wi-Fi 组件**（反向断言）；分区布局不同（kernel 16M@`0x700000` + ubi 233M@`0x1700000`）；首刷走 `tftpboot` |
| 5 | `build-zwrt-g7615av5.yml` | ZTE ZXHN G7615AV5 / ZX279133（联通 FTTR 主网关） | 同上 `next` | 配置已固化为 VM 实战完整 `.config`（353 包，**不含 design 主题**，默认 bootstrap）；板级 `DEVICE_PACKAGES` 自带 `zte-fttrd` + `luci-app-zte-fttr`；首刷串口 `loady`（initramfs.itb 必需）|

> **2026-12-19 重构**：线 3/4/5 的构建逻辑已抽到共用 `_zwrt-build.yml`（`workflow_call`），三条 `build-zwrt-*.yml` 变成薄 wrapper（只保留触发条件、dispatch 输入、pin、设备差异参数）。设备特有的 board patch 拆到 `scripts/board-patch-<device>.sh`，由 `Resolve device profile` 步骤按 `inputs.device` 选取。改共用骨架**不会**自动触发构建（不在任何 `push.paths` 里），需手动 dispatch 一条线验证。

> **三条 ZWRT 线（3/4/5）mesh 与 FTTR 能力矩阵**（2026-12-13 起）：
> 
> | 能力 | 包名 | G7615V2（线 3） | F7005MV3（机型）（线 4） | G7615AV5（线 5） |
> |------|------|----------------:|-----------------:|-----------------:|
> | Mesh 控制器 | `zte-meshd 2.2.0` + `luci-app-zte-mesh` | ✅ 选入（profile 无，extra.config 显式诉求） | ✅ 选入（纯 ONU、无射频，运行时默认 disabled `enabled '0'`） | ✅ profile 自带（上游 DEVICE_PACKAGES） |
> | FTTR 下联 OLT | `zte-fttrd 1.0.0` + `luci-app-zte-fttr` | ⚠️ **两条 ref 结论相反、尚未统一**：main 线的脚本对 V2 做反向断言（DTS 不得出现 FTTR 节点、`.config` 不得 `=y`）；verify-192-upstream 分支的线 3 则注入 §7 DTS 接线并选入这两个包（只装不启）。详见「已知偏差与待统一项」 | ❌ 无 companion 下联节点（纯 ONU） | ✅ 原生（board.mk DEVICE_PACKAGES 自带，依赖 DT `zte,companion-fttr`） |
> 
> mesh 两个包会由三条线各自在 `rm -rf packages` 之前单独收集，打成 `ZWRT_<设备>_mesh_apk_<profile>_<时间>` artifact
> （纯用户态、无 kmod，可 `apk add` 装到不重刷的机器）。V2 分支线把 FTTR 的 apk（`zte-fttrd` / `luci-app-zte-fttr`）与硬依赖 `kmod-i2c-gpio` 一并放进 `ZWRT_G7615V2_mesh_fttr_apk_*`。
> 
> 上游只把 mesh / FTTR 包写进 AV5 profile 的 `DEVICE_PACKAGES`，V2 / F7005MV3（机型） 的 profile 没有，
> 所以 `zwrt-*-extra.config` 各写了 `CONFIG_PACKAGE_zte-meshd=y` / `luci-app-zte-mesh=y`。

> 已删除的实验线：原「Build ImmortalWrt XG-040G-MD」（DTS / 内核补丁需持续 rebase）、
> 「ONU 线」（`naoki66/ImmortalWrt-for-Gemtek-brightspeed` + `luci-app-onu`，2026-10-09 建、
> 2026-11-15 删），以及「Build ZTE Mesh APK for XG-040G-MD（16.1 独立安装包线）」
> （2026-12-19 删，bundle 方案不再维护；三条 ZWRT 线内的 mesh apk 收集仍保留）。
> 要恢复可 `git revert` 对应删除提交。

### 1. Build PonWrt XG-040G-MD

- **产物**: `ponwrt-airoha-an7581-nokia_xg-040g-md-ubi-*-sysupgrade.itb`（+ `-initramfs-recovery.itb`）
- **内置**: 中文 LuCI（**仅 bootstrap 主题**）、OpenClash、IPTV（`luci-app-iptv` + `luci-i18n-iptv-zh-cn`）、DDNS、attendedsysupgrade、package-manager、WireGuard、BBR、nft-fullcone、zram-swap、USB3 存储
- **PON 全栈**: `kmod-airoha-en7572` / `kmod-airoha-xpon` / `kmod-airoha-pon-frontend` / `airoha-ponctl` / `airoha-pond` / `luci-app-pon`
- **现行构建策略（2026-11-04 起）**: 纯上游基线，只叠加两个上游自己已实测的定点修复，各自可开关：
  - `patches/airoha-xpon/949-*`：MBI RX 溢出风暴触发 MAC epoch 复位（修 PPPoE 掉线后死锁，上游 issue #49）
  - `patches/airoha-kernel/947-01/02`：AN7581 QDMA SRAM 拥塞剖面（修 lan2/lan3 卡 300–500M，上游 PR #64）
  - 手动 dispatch 用 `mbi_fix=no` / `sram_fix=no` 分别关掉。不再自创补丁；CVE-2026-98432 的本地回移补丁已随内核 6.18.60 删除，不要回加。
- **feeds**: 默认跟随源码自带的 `feeds.conf.default`（等同官方 CI）；`pin_feeds=yes` 才用 `configs/ponwrt/ponwrt-feeds.conf` 钉旧提交。钉旧 feeds 撞过上游组 ID，别「pin 不动只重编」造成混血。
- **自动编译**: `auto-build-ponwrt.yml` 每 6 小时比对上游 HEAD，有更新才抬 pin 并触发构建；`force=yes` 可无条件构建一次。
- **手动参数**: `source_ref`、`pin_feeds`、`skip_verify`、`mbi_fix`、`sram_fix`、`release`
- **已验证**: XG-PON 光口、2.5G LAN（EN8811H）、PPPoE、低内存更新方案（`openclash_lowmem_update.sh`，每日 03:00 停服更新）

### 2. Build ImmortalWrt Cudy TR3000

- 每日 05:30（北京）探测最新 `openwrt-YY.MM` 稳定分支，与 `refs/cudy-tr3000.last-built-ref` 比对，**有新提交才编译**，成功后自动回写
- 一次构建只出一个 profile，手动 Run 时可选：
  - `cudy_tr3000-v1` 原厂分区布局（默认）
  - `cudy_tr3000-256mb-v1` 256MB 内存版
  - `cudy_tr3000-v1-ubootmod` 已刷 OpenWrt U-Boot
- **内置**: 中文 LuCI、zram-swap、adblock-fast 及依赖、QModem 套件（[FUjr/QModem](https://github.com/FUjr/QModem)，src-link 作 feed）、WireGuard
- **已移除**: DDNS（luci-app-ddns / ddns-scripts*，2026-10-03）；OpenClash（2026-10-19 起不再编入固件，改走 `openclash_lowmem_update.sh` 独立更新方案，刷机后 `apk add` 单独安装）
- **额外产物**: QModem 独立 apk（`QModem_apk_*` artifact，随 Release 发布），可在其它机器上 `apk add` 安装，不必重刷固件

## 产物层校验（本仓库的关键机制）

`scripts/verify-firmware.sh` 在编译后、上传前执行。校验不过 → 不上传 artifact、不发 Release。
各线通过**专属入口**调用它，绝不直接引用共用实现：

| 线 | 专属入口 | 额外前置断言 |
|----|----------|--------------|
| 1 PonWrt XG-040G-MD | `scripts/verify-ponwrt.sh` | — |
| 2 Cudy TR3000 | `scripts/verify-tr3000.sh` | — |
| 3 ZWRT G7615V2 | `scripts/verify-zwrt-g7615v2.sh` | DTS 分区红线（kernel/ubi 起点）、initramfs 产物、companion lan1 的 SQM SSCH slot 映射、**正向**断言上游 DTS 的 FTTR 原生接线（78e5fc46 起）与 `zte-fttrd` 包签名 |
| 4 ZWRT F7005MV3（机型） | `scripts/verify-zwrt-f7005mv3.sh` | 分区红线（kernel `0x700000` / ubi `0x1700000` / 无 wlan-bbt 段）+ **反向**断言 manifest 不含任何 Wi-Fi 组件 |
| 5 ZWRT G7615AV5 | `scripts/verify-zwrt-g7615av5.sh` | 源码层断言（board.mk DEVICE_PACKAGES 四包 / 包目录 / DTS 五个 FTTR 属性 / `.config` 层）、initramfs 产物；委托共用实现做产物层校验。**该文件已存在且被 workflow 调用**（旧 README 曾误记为"内联、不存在"）|

> **为什么每线一个入口**：GitHub 的 `on.push.paths` 是 **OR 语义**，commit 命中任意一个文件就触发。共用实现一旦直接写进两条线的 paths，改一次校验脚本就会把两条线同时拉起来（TR3000 单次 3.5 小时白跑）。现在 `verify-firmware.sh` 不进任何 paths，只由各线入口转发调用。同理，**任何 `push.paths` 里都不能出现共用文件**。

| 校验项 | 挡住的问题 |
|--------|-----------|
| 产物目录有可刷写镜像 | 编译静默失败 |
| `profiles.json` 含期望 profile | 目标写错 |
| **有文件名含期望 profile 的镜像** | `make defconfig` 把多个 `DEVICE_*=y` 收敛成最后一个，产物里根本没有目标设备 |
| `supported_devices` 含期望板名 | 刷机时 `sysupgrade` 拒绝镜像 |
| `*.manifest` 含全部关键包 | per-device packages 被清空导致驱动静默落选（PON/2.5G 全灭） |
| 禁止的 profile 未混入产物 | 多 profile 配置互相污染 |

为什么必须做：**`.config` 检查挡不住 `defconfig` 收敛。** 曾出现过同时写三个
`CONFIG_TARGET_mediatek_filogic_DEVICE_*=y`，`.config` 看着正常，产物却只有
`-ubootmod` 镜像，原厂分区机器刷机报 `Device cudy,tr3000-v1 not supported by this image`。

同时归档进产物目录：

- `build.config` — `make defconfig` 后实际生效的完整配置
- `SHA256SUMS` — 所有可刷写镜像的校验和
- `build-info.txt` — 源码 commit、各 feed commit、编译时间、镜像清单

关键包清单按编译线分开维护：`configs/ponwrt/ponwrt-required-packages.txt`、
`configs/cudy-tr3000/cudy-tr3000-required-packages.txt`、`configs/zwrt-g7615v2/zwrt-g7615v2-required-packages.txt`、
`configs/zwrt-f7005mv3/zwrt-f7005mv3-required-packages.txt`、`configs/zwrt-g7615av5/zwrt-g7615av5-required-packages.txt`。只放「缺了就废」的包，别塞可选包，否则校验会变成噪音。

## fwupdate 在线升级与用户态 APK 源（2026-12-27）

三条 ZWRT 线（G7615V2 / G7615AV5 / F7005MV3（机型））默认编入 `fwupdate` + `luci-app-fwupdate`，
每次产物校验通过后自动发布 Release（tag `ZWRT_<device>_<REVISION>`，`release=no` 可关闭）：

- **固件升级**：Release 附带 `zwrt-zte-zx279133-<board>-<REVISION>.bin`，与
  `*-squashfs-sysupgrade.itb` 字节完全一致，仅改名为 `fwupdate` 要求的
  `-r<N>-<hash>.bin` 格式，`<REVISION>` 取自 `version.buildinfo`（= 设备 `/etc/openwrt_release`
  的 `DISTRIB_REVISION`）。设备端首次启动脚本把 `fwupdate.main.repo` 固化为
  `Kikoch/Openwrt-Actions`、`device_match` 固化为板名下划线形式；LuCI「系统 → 固件升级」
  或 `fwupdate check / download / upgrade` 即可升级。
- **用户态 APK 源**：`https://kikoch.github.io/Openwrt-Actions/packages/<device>/packages.adb`
  （`gh-pages` 分支）。只收录本次编译产生的、依赖中不含 `kmod-*` / `kernel` 的用户态 APK，
  剔除 `base-files`/`libc`/`libgcc`/`kernel` 核心包；默认 `=m` 扩展包包括
  `luci-app-zte-ops`、`luci-app-zte-ip6-mtu`、`luci-app-flowproxy` 及中文 i18n。
- **签名锚**：APK 私钥固定存于仓库 Secret `APK_SIGNING_KEY`，公钥在
  `configs/apk/public-key.pem` 并随每次固件编入设备 `/etc/apk/keys/public-key.pem`。
  因此跨版本固件与 APK feed 始终同签名，可直接 `apk update && apk add/upgrade <包名>`，
  不需要 `--allow-untrusted`。内核模块与固件 vermagic 强绑定，不通过此源分发。
- 通用 OpenWrt/ImmortalWrt SNAPSHOT `distfeeds.list` 在新固件中默认禁用（ABI 不兼容）。
- **专属 kmod 源（`all_kmods=yes`，可选）**：手动 Run workflow 时选择 `all_kmods=yes`，
  等价于追加 `CONFIG_ALL_KMODS=y`，把全部可编译 `kmod-*` 编成独立 APK（固件仍只内置
  `extra.config` 中显式 `=y` 的开机必需模块，保持 Lite 体积），并以同一 `APK_SIGNING_KEY`
  签名发布到 `https://kikoch.github.io/Openwrt-Actions/kmod/<device>/packages.adb`。
  该构建的 `customfeeds.list` 会自动加入这一行；`apk update && apk add <kmod-包名>` 即可按需装。
  代价是编译耗时与磁盘占用显著上升，且 kmod 与当次内核 `vermagic` 强绑定——
  每次发布都整目录替换，不能直接跨 vermagic 混装，也不能用 APK 升级 kernel 本体。

## 可复现性

- **源码定版**: `build-ponwrt-xg040g.yml` 的 `REPO_REF` 固定 commit，手动 `source_ref` 可覆盖；看门狗抬 pin 时会同步提交并触发构建
- **feeds**: 默认不钉版本（跟随上游）；需要复现旧构建时显式 `pin_feeds=yes`，并同步确认 `configs/ponwrt/ponwrt-feeds.conf` 的 7 个 feed 提交与源码同期
- **dl/ 缓存**: 按 feeds + 配置哈希缓存 `dl/`，重复构建省掉数 GB 重复下载
- **旧记录清理**: 自动删除 7 天前 / 超出 3 条的 workflow runs；ZWRT 三线的 Release 按设备 tag 前缀各保留最近 5 个

## 仓库结构

```
├── .github/workflows/
│   ├── build-ponwrt-xg040g.yml            # 线 1: PonWrt XG-040G-MD
│   ├── auto-build-ponwrt.yml              # 线 1: 上游更新看门狗 (每 6h)
│   ├── build-immortalwrt-cudy-tr3000.yml  # 线 2: Cudy TR3000 (自动增量)
│   ├── build-zwrt-g7615v2.yml             # 线 3: ZWRT ZXHN G7615V2 (ZX279133)
│   ├── build-zwrt-f7005mv3.yml            # 线 4: ZWRT ZXHN F7005MV3（机型） (ZX279133, 包集合同线 3 但无 Wi-Fi)
│   ├── build-zwrt-g7615av5.yml            # 线 5: ZWRT ZXHN G7615AV5 (ZX279133, 原生 mt76 / FTTR)
│   ├── auto-track-zwrt-upstream.yml        # 线 3/4/5 共用: ZWRT next 上游看门狗 (每日 1 次, 三路派发)
│   └── publish-artifacts-to-release.yml   # 手动发布产物到 Release
│   └── _zwrt-build.yml                    # 线 3/4/5 共用构建骨架 (workflow_call, 不进任何 paths)
├── scripts/
│   ├── verify-firmware.sh                 # 产物层校验 + 归档 (共用实现, 不进任何 paths)
│   ├── verify-ponwrt.sh / verify-tr3000.sh  # 各线专属入口
│   ├── verify-zwrt-g7615v2.sh             # 线 3 入口: DTS 分区红线 + SQM slot + FTTR 正向断言
│   ├── verify-zwrt-f7005mv3.sh            # 线 4 入口: 分区红线 + 反向卡死 Wi-Fi 组件
│   ├── verify-zwrt-g7615av5.sh            # 线 5 入口: 源码层 + 委托共用实现
│   ├── board-patch-g7615v2.sh             # 线 3 board patch (从 workflow 提取, 162 行)
│   ├── board-patch-g7615av5.sh            # 线 5 board patch (27 行)
│   ├── apply-pon-driver-patches.sh        # feeds install 后注入 949 补丁
│   ├── inject-fwupdate-defaults.sh        # 注入 fwupdate / apk 源首次启动默认值
│   ├── prepare-fwupdate-release.sh        # 生成 fwupdate 兼容 .bin 与 Release tag
│   ├── build-apk-feed.sh                  # 抽取纯用户态 APK 并生成同签名 packages.adb
│   ├── publish-apk-feed.sh                # 推送 packages/<device>/ 到 gh-pages
│   ├── build-kmod-feed.sh                 # all_kmods=yes: 抽取全部 kmod-*.apk 并同签名建索引
│   └── publish-kmod-feed.sh               # all_kmods=yes: 推送 kmod/<device>/ 到 gh-pages
├── patches/
│   ├── airoha-kernel/947-01, 947-02       # QDMA SRAM 拥塞剖面
│   └── airoha-xpon/949-*                 # MBI RX 溢出复位
├── configs/
│   ├── ponwrt/                            # extra.config / required-packages.txt / feeds.conf / diy-part1,2.sh
│   ├── cudy-tr3000/                       # extra.config / required-packages.txt / diy-part2.sh
│   ├── zwrt-g7615v2/                      # extra.config / required-packages.txt
│   ├── zwrt-f7005mv3/                     # extra.config / required-packages.txt
│   ├── zwrt-g7615av5/                     # extra.config (VM 实战 353 包固化) / required-packages.txt
│   └── apk/                                # public-key.pem（与 Secret APK_SIGNING_KEY 配对）
├── refs/
│   ├── ponwrt.last-built-ref              # PonWrt pin 唯一真相源 (看门狗每 6h 写, 2026-12-19 外置)
│   ├── refs/zwrt-next.last-built-ref           # ZWRT next 权威基线 (线 3/4/5 共用, 自动回写)
│   ├── refs/g7615v2.last-built-ref             # 旧基线, 已冻结 (仅历史 run 对账)
│   └── refs/cudy-tr3000.last-built-ref         # 已编译的上游版本 (自动回写)
├── README.md
└── LICENSE
```

> 根目录只保留 `README.md` / `LICENSE` / `configs/` / `refs/` / `scripts/` / `patches/` / `.github/`。
> 配置按设备分组，pin 集中在 `refs/`。workflow 的 `push.paths` 与引用路径已同步。

## 分支

| 分支 | 状态 | 内容 |
|---|---|---|
| `main` | **活跃** | 云编译配置、workflow、产物校验脚本（就是这里） |
| [`gh-pages`](https://github.com/Kikoch/Openwrt-Actions/tree/gh-pages) | **活跃** | ZWRT 用户态 APK 源 `packages/<device>/packages.adb`、可选专属 kmod 源 `kmod/<device>/packages.adb` + 签名公钥 |
| [`flash-guides`](https://github.com/Kikoch/Openwrt-Actions/tree/flash-guides) | 冻结·内容分支 | 刷机 / 救砖手册（孤立分支） |
| [`xg-backup`](https://github.com/Kikoch/Openwrt-Actions/tree/xg-backup) | 冻结·内容分支 | Nokia XG 系列原厂分区备份 mtd0-16，643 MB（孤立分支） |
| `verify-192-upstream` | **2026-12-19 冻结·过时** | V2 的旧适配线（pin `c1c3b86b`，12-14）。main 早在 12-15 就抬到 78e5fc46 并删除本地 FTTR DTS patch，**分支反而更旧**。auto-track 已改回派发 main，不要再从此分支取文件 |
| `usb-fix-1c5bb77` | 遗留·待清理 | 一次性 USB 修复实验分支（孤立分支） |
| `work/actions-feeds-mbi-rootfs` | 遗留·待清理 | feeds/MBI/rootfs 实验分支（孤立分支） |

除 main 外的 5 个分支**全部是孤立分支**（无共同祖先），不能 `git merge` 回 main；
单独 clone 也不会拉下 `xg-backup` 的 643 MB。遗留分支保留待用户决定是否删除。

## 使用说明

1. 改对应的 `.config` 并 push 到 main → 自动触发（或在 Actions 页手动 Run workflow）
2. 编译约 1.5~2.5 小时（命中 `dl/` 缓存会更快）
3. 产物校验通过后，在 run 页底部 **Artifacts** 下载固件目录
4. ZWRT 三线校验通过后默认自动发布 Release（含 fwupdate `.bin`），并同步更新 `gh-pages` 的用户态 APK 源；`release: no` 可只出 artifact。需要全部内核模块时，Run workflow 选 `all_kmods=yes` 额外发布同签名 kmod 源

## 已知偏差与待统一项

> 2026-12-19 审计 + 重构已解决的项（保留记录，避免回退）：

| # | 已解决问题 | 处理 |
|---|-----------|------|
| 1 | **V2 分支分裂**：auto-track 旧注释说 main 是"旧 pin 2180cdb + 本地 SQM patch"，派发到 `verify-192-upstream`。实测相反——main 12-15 已抬到 78e5fc46、删本地 FTTR patch、有正向断言；分支停在 12-14 的 c1c3b86b，**分支更旧** | auto-track 派发目标改回 `main`，分支冻结。README 旧描述已纠正 |
| 2 | **V2 FTTR 策略分裂**：旧 README 说 main 做反向断言、分支做注入 | 实测 main 的 verify 脚本 §2c 已有完整**正向** FTTR 断言（上游 78e5fc46 DTS 原生接线），无需本地 patch。旧描述作废 |
| 3 | **AV5 校验入口"空引用"**：旧 README 说 `scripts/verify-zwrt-g7615av5.sh` 不存在 | 文件一直存在且被 workflow 调用。旧描述作废 |
| 4 | **旧基线文件名误导**：`refs/g7615v2.last-built-ref` 冻结 | 已移入 `refs/`；auto-track 写 `refs/zwrt-next.last-built-ref`，旧文件仅历史对账 |
| 5 | **PonWrt 看门狗 20/20 失败**：旧实现 push workflow 文件改 pin，GITHUB_TOKEN 无 workflows 权限被拒，pin 冻结 41 天 | pin 外置到 `refs/ponwrt.last-built-ref`，看门狗只写普通文本（contents: write 足够），build 线从该文件读 |
| 6 | **README 大面积失真**：AV5 verify 不存在、V2 pin 错、三线同 pin 假设错、幽灵分支未文档化 | 本轮全面校正 |
| 7 | **根目录平铺 21 个文件**：配置/脚本/基线混放 | 按设备分入 `configs/<device>/`，基线集中 `refs/`，workflow 路径同步 |
| 8 | **上游 18b484bb 改了 `kmod-npu-tun` 语义**：从 `PROVIDES:=kmod-tun` 的 drop-in 变成 `DEPENDS:=+kmod-tun +kmod-zte-npu` 的 metapackage；沿用旧断言会把 V2/AV5 卡在 `Prepare config` | 共用骨架按源码语义判定 `TUN_SEMANTICS`，V2 配置显式写 `CONFIG_PACKAGE_kmod-tun=y`，V2 verify 同步接受新语义；旧 pin 仍按互斥卡死 |

> 剩余待办：见文末「遗留待办」。

## 刷机指南

刷机 / 救砖手册在 **[`flash-guides` 分支](https://github.com/Kikoch/Openwrt-Actions/tree/flash-guides)**：

- [Nokia XG-040G-MD (UBI)](https://github.com/Kikoch/Openwrt-Actions/blob/flash-guides/flash-guides/xg-040g-md.md) — 网页 U-Boot 救砖、首次迁移串口步骤、`bosa`/`ri` 备份警示（参考 [Loong1996 恢复指南](https://loong1996.github.io/ImmortalWrt-Airoha/recovery-guide.html)）
- [Cudy TR3000](https://github.com/Kikoch/Openwrt-Actions/blob/flash-guides/flash-guides/cudy-tr3000.md) — 三种 profile 与设备状态对应表、原厂→OpenWrt 迁移、救砖

原厂分区备份在 **[`xg-backup` 分支](https://github.com/Kikoch/Openwrt-Actions/tree/xg-backup)**（643 MB，含 XG-040G-MD / 1G 版 / XG-140G-MD 的 mtd0-16）。

**XG-040G-MD**: 刷机前备份 `bosa`、`ri` 两个 UBI 卷（光口校准与身份数据）。
刷机前跑 `sysupgrade -T` 检查，失败不要强制升级。

## 免责声明

PonWrt 是用于研究和开发的开源光猫固件项目。

刷写固件或修改 PON 相关配置存在风险，可能导致设备无法启动、配置或设备数据丢失、
PON 无法注册等问题。操作前请务必备份原厂固件及设备相关数据（`xg-backup` 分支是
本仓库自带的分区备份示例，不是你的设备数据）。

使用者应自行确保操作符合当地法律法规及运营商相关规定。请勿将本项目用于未经授权的
网络接入、冒用或复制他人设备身份，或干扰运营商网络正常运行。

因刷写、配置或使用本项目产生的设备故障、网络服务异常及其他后果，由使用者自行承担。

PON 驱动和 LuCI 页面存在，不代表一定能通过你的运营商 OLT 注册。使用设备自身的
`bosa`/`ri`，并在设备上核对 PON 注册、OMCI/OAM、VLAN 与 PPPoE 状态。

## 遗留待办（2026-12-19 重构后）
- [ ] **必须验证**：reusable `_zwrt-build.yml` 抽取后尚未经真实 runner 编译。手动 dispatch 一条线（建议 G7615AV5，`source_ref` 留空）跑一次全流程，确认 22 步、device profile 推导、board patch 调用、verify 脚本名参数化、artifact/release 名都正确。跑通后再 dispatch 另外两条。
- [ ] PonWrt 看门狗（外置 pin 后）首次上游更新时观察是否成功 push `refs/ponwrt.last-built-ref` 并触发构建；不再有 workflows 权限报错。
- [ ] 遗留孤立分支 `usb-fix-1c5bb77` / `work/actions-feeds-mbi-rootfs` 待用户确认是否删除。
- [ ] `verify-192-upstream` 分支已冻结（内容过时），待用户确认是否删除。
- [ ] 仅 1 个 Release（2026-10-04），`publish-artifacts-to-release.yml` 3 次中 2 次失败——发布链待单独排查。

## License

[MIT](LICENSE) © P3TERX（模板）
