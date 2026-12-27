# Openwrt-Actions

> **About（仓库简介，填到 GitHub → About → Description）**
> Cloud-build OpenWrt / ImmortalWrt / PonWrt / ZWRT firmware with GitHub Actions: pinned source, artifact-level verification before release. Targets Nokia XG-040G-MD (Airoha AN7581 XG-PON), Cudy TR3000 (MT7981), ZTE ZXHN G7615V2, ZTE ZXHN G7615AV5 and ZTE ZXHN F7005MV3（机型） (all three ZTE ZX279133).

基于 GitHub Actions 云编译固件（模板来自 [P3TERX/Actions-OpenWrt](https://github.com/P3TERX/Actions-OpenWrt)）。
同一仓库维护**五条固件编译线**，产物层校验脚本按线隔离。

设计原则：**源码定版、产物先校验后发布；内核与组件分层升级。** 编译成功不等于固件能用 —— `.config` 看着对，产物里可能根本没有目标设备的镜像。

## 分层升级模型（2026-12-27）

| 层 | 内容 | 触发 | 设备侧动作 |
|---|---|---|---|
| 基础固件 | 内核 + 开机必需模块 + `fwupdate`（ZWRT）/ `luci-app-package-manager`（PonWrt）+ 稳定 APK 签名公钥 | 上游变更命中 `target/linux/`、`include/version.mk`、`include/kernel*`、`package/kernel/`、`toolchain/`、`rules.mk` 等内核/平台路径 | `fwupdate upgrade` 或 sysupgrade 整包升级（会重启） |
| 组件 APK | 纯用户态 APK，同签名、过滤所有 `kmod-*`/`kernel` 依赖 | 上游变更只涉及用户态包/feeds；每日 04:10（ZWRT）/ 04:15（PonWrt）北京时间（详见下方统一调度表） | `apk update && apk upgrade`，不重启、不刷机 |

底座记录：`gh-pages:base/<device>.json` 保存每台设备基础固件实际使用的 `base_ref`、`kernel_release`、`libc_version` 与 `core_libs`
（`libustream` / `libopenssl` / `libmbedtls` / `libc` / `libubox` 等受保护基础库的基线版本和 `provides` soname）。
日更组件 APK 构建 checkout 到该 `base_ref`（保证 kernel/toolchain/libc 与设备一致），再同步上游 `feeds.conf.default` 与 `BASE..HEAD` 的用户态 `package/` 变更，
因此 APK 依赖链始终兼容设备已装内核。内核变更时基础固件先升级并刷新底座，后续日更自动切到新底座。

**依赖库兼容性守门**（`scripts/apk-compat.py`，单一真相源）：受保护基础库本身不进 APK feed（由基础固件提供，不通过 `apk upgrade` 替换）；
用户态包若对受保护库施加版本约束（`>=` / `=` / `~`）、依赖底座未提供的 `so:*` soname，或依赖底座未装的 TLS 后端等同族库，
全部剔除并记入 `excluded.txt`。上游升级 `libopenssl` / `libustream` 等基础库时，只有等内核变更触发基础固件升级、底座刷新后，
依赖新库的用户态包才会进入 feed，避免 `apk upgrade` 把设备底座库换掉导致依赖链断裂。

### 统一调度时间表（2026-12-27，北京时间）

| 时间 | UTC | 工作流 | 作用 |
|---|---|---|---|
| 03:00 | `0 19 * * *` | `auto-track-zwrt-upstream.yml` | ZWRT 追新：内核变则三路派发基础固件，否则派发组件 APK |
| 03:05 | `5 19 * * *` | `auto-build-ponwrt.yml` | PonWrt 追新：同上分流（XG-040G-MD） |
| 04:10 | `10 20 * * *` | `daily-zwrt-packages.yml` | ZWRT 三设备日更组件 APK（兜底刷新） |
| 04:15 | `15 20 * * *` | `daily-ponwrt-packages.yml` | PonWrt 日更组件 APK（兜底刷新） |
| 05:30 | `30 21 * * *` | `build-immortalwrt-cudy-tr3000.yml` | Cudy TR3000 上游探测（独立线） |

**日更短路**：两条 `daily-*packages.yml` 开头比对上游 HEAD 与 `gh-pages:packages/<device>/source.json` 记录的
`upstream_head`（同时校验 `base_ref`），一致则直接跳过整场编译，不消耗 clone / feeds / 工具链开销；
`source.json` 由 `publish-apk-feed.sh` 在每次 feed 发布时幂等写入。手动派发可用 `force=true` 强制重建。

两条追新流同窗口错峰 5 分钟，避免同时 push `main` 更新各自基线文件；两条日更流同样错峰 5 分钟，避免 `gh-pages` 推送竞争。
ZWRT 基线 `refs/zwrt-next.last-built-ref` 由**构建/日更完整发布成功后**回写（`scripts/advance-zwrt-baseline.sh`），派发失败或编译失败都不推进，次日自动重试；PonWrt 基线同理。

> 关键边界：APK 不能升级 kernel 本体，也不能安装跨 vermagic 的 `kmod-*`。`fwupdate` / `luci-app-fwupdate`
> 是 `fxfall/ZWRT` 自研包，原生 OpenWrt 无等价物（原生 `owut`/attendedsysupgrade 需要自建 sysupgrade server）。
> PonWrt 上游无 `fwupdate`，XG-040G-MD 整包升级仍走 sysupgrade。

## 编译线

| # | Workflow | 设备 / SoC | 源码 | 状态 |
|---|----------|-----------|------|------|
| 1 | `build-ponwrt-xg040g.yml` | Nokia XG-040G-MD (UBI) / Airoha AN7581 | [pbs05/ponwrt](https://github.com/pbs05/ponwrt)，`REPO_REF` 由看门狗跟随 master HEAD 自动抬升（当前 `c2dec6dfb8`） | 主力，保留 XG-PON 光口 |
| 2 | `build-immortalwrt-cudy-tr3000.yml` | Cudy TR3000 / MT7981B | ImmortalWrt 稳定分支（自动探测 + 增量编译） | 日常使用，含 QModem 套件 |
| 3 | `build-zwrt-g7615v2.yml` | ZTE ZXHN G7615V2 / ZX279133（联通 FTTR 主网关） | [fxfall/ZWRT](https://github.com/fxfall/ZWRT) `next`；wrapper 默认 pin `b3bbdd69`（三线统一，含 `#274` ALL_KMODS 修复）；日常由 auto-track 按内核/组件分流派发 | 含 zram / NPU-SQM；Wi-Fi 走原生 mt76；FTTR 下行接线由上游 DTS 原生提供，本地 patch 已删；网关现装 `kmod-bonding` / `kmod-leds-pwm` 已补入 |
| 4 | `build-zwrt-f7005mv3.yml` | ZTE ZXHN F7005MV3（机型） / ZX279133（10G-EPON/XG-PON ONU） | 同上 `next` | 与线 3 **软件包集合除 Wi-Fi 外完全一致**；本机 `wifi=0` 无射频、无 wlan 分区 ⇒ **不带任何 Wi-Fi 组件**（反向断言）；分区布局不同（kernel 16M@`0x700000` + ubi 233M@`0x1700000`）；首刷走 `tftpboot` |
| 5 | `build-zwrt-g7615av5.yml` | ZTE ZXHN G7615AV5 / ZX279133（联通 FTTR 主网关） | 同上 `next` | 配置已固化为 VM 实战完整 `.config`（353 包，**不含 design 主题**，默认 bootstrap）；板级 `DEVICE_PACKAGES` 自带 `zte-fttrd` + `luci-app-zte-fttr`；首刷串口 `loady`（initramfs.itb 必需）|

> **2026-12-19 重构**：线 3/4/5 的构建逻辑已抽到共用 `_zwrt-build.yml`（`workflow_call`），三条 `build-zwrt-*.yml` 变成薄 wrapper（只保留触发条件、dispatch 输入、pin、设备差异参数）。设备特有的 board patch 拆到 `scripts/board-patch-<device>.sh`，由 `Resolve device profile` 步骤按 `inputs.device` 选取。改共用骨架**不会**自动触发构建（不在任何 `push.paths` 里），需手动 dispatch 一条线验证。

> **三条 ZWRT 线（3/4/5）mesh 与 FTTR 能力矩阵**（2026-12-13 起）：
> 
> | 能力 | 包名 | G7615V2（线 3） | F7005MV3（机型）（线 4） | G7615AV5（线 5） |
> |------|------|----------------:|-----------------:|-----------------:|
> | Mesh 控制器 | `zte-meshd 2.2.0` + `luci-app-zte-mesh` | ✅ 选入（profile 无，extra.config 显式诉求） | ✅ 选入（纯 ONU、无射频，运行时默认 disabled `enabled '0'`） | ✅ profile 自带（上游 DEVICE_PACKAGES） |
> | FTTR 下联 OLT | `zte-fttrd 1.0.0` + `luci-app-zte-fttr` | ✅ 上游 78e5fc46 起 DTS 原生接线，`verify-zwrt-g7615v2.sh` §2c 正向断言 | ❌ 无 companion 下联节点（纯 ONU） | ✅ 原生（board.mk DEVICE_PACKAGES 自带，依赖 DT `zte,companion-fttr`） |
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
- **自动编译**: `auto-build-ponwrt.yml` 每日 03:05（北京，与 ZWRT 03:00 同窗口）比对上游 HEAD；内核/平台变则抬 pin 并编基础固件，仅用户态变则派发 `daily-ponwrt-packages.yml` 输出组件 APK；`force=yes` 可无条件构建基础固件。
- **手动参数**: `source_ref`、`pin_feeds`、`skip_verify`、`mbi_fix`、`sram_fix`、`release`（默认 `yes`）
- **已验证**: XG-PON 光口、2.5G LAN（EN8811H）、PPPoE

### 2. Build ImmortalWrt Cudy TR3000

- 每日 05:30（北京）探测最新 `openwrt-YY.MM` 稳定分支，与 `refs/cudy-tr3000.last-built-ref` 比对，**有新提交才编译**，成功后自动回写
- 一次构建只出一个 profile，手动 Run 时可选：
  - `cudy_tr3000-v1` 原厂分区布局（默认）
  - `cudy_tr3000-256mb-v1` 256MB 内存版
  - `cudy_tr3000-v1-ubootmod` 已刷 OpenWrt U-Boot
- **内置**: 中文 LuCI、zram-swap、adblock-fast 及依赖、QModem 套件（[FUjr/QModem](https://github.com/FUjr/QModem)，src-link 作 feed）、WireGuard
- **已移除**: DDNS（luci-app-ddns / ddns-scripts*，2026-10-03）；OpenClash（2026-10-19 起不再编入固件，需要时自行 `apk add` 安装；低内存更新方案已于 2026-12-27 移除）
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
  （`gh-pages` 分支，XG-040G-MD 为 `packages/xg-040g-md/`）。只收录依赖中不含
  `kmod-*` / `kernel` 的用户态 APK，剔除 `base-files`/`libc`/`libgcc`/`kernel` 核心包；
  ZWRT 默认 `=m` 扩展包包括 `luci-app-zte-ops`、`luci-app-zte-ip6-mtu`、`luci-app-flowproxy` 及中文 i18n。
  按天日更工作流（`daily-zwrt-packages.yml` / `daily-ponwrt-packages.yml`）以 `base/<device>.json`
  的 `base_ref` 为底座，只刷新 feeds 与上游用户态 `package/` 变更，设备 `apk upgrade` 即可。
- **签名锚**：APK 私钥固定存于仓库 Secret `APK_SIGNING_KEY`，公钥在
  `configs/apk/public-key.pem` 并随每次固件编入设备 `/etc/apk/keys/public-key.pem`。
  因此跨版本固件与 APK feed 始终同签名，可直接 `apk update && apk add/upgrade <包名>`，
  不需要 `--allow-untrusted`。内核模块与固件 vermagic 强绑定，不通过此源分发。
- 通用 OpenWrt/ImmortalWrt SNAPSHOT `distfeeds.list` 在新固件中默认禁用（ABI 不兼容）。
- **专属 kmod 源（`all_kmods=yes`，按设备 registry 管控）**：新建 `refs/kmods/<device>.enabled` 即为该设备开启；自动追新会读取该开关传 `-f all_kmods=yes`，保证新固件与 kmod 源始终同 `vermagic`。也可手动 Run workflow 临时选择 `all_kmods=yes`，
  等价于追加 `CONFIG_ALL_KMODS=y`，把全部可编译 `kmod-*` 编成独立 APK（固件仍只内置
  `extra.config` 中显式 `=y` 的开机必需模块，保持 Lite 体积），并以同一 `APK_SIGNING_KEY`
  签名发布到 `https://kikoch.github.io/Openwrt-Actions/kmod/<device>/packages.adb`。
  该构建的 `customfeeds.list` 会自动加入这一行；`apk update && apk add <kmod-包名>` 即可按需装。
  代价是编译耗时与磁盘占用显著上升，且 kmod 与当次内核 `vermagic` 强绑定——
  每次发布都整目录替换，不能直接跨 vermagic 混装，也不能用 APK 升级 kernel 本体。

## 可复现性

- **源码定版**: `refs/ponwrt.last-built-ref`（PonWrt）与 `refs/zwrt-next.last-built-ref`（ZWRT）记录已派发的上游 commit；三条 ZWRT wrapper 的默认 pin 统一 `b3bbdd69`，手动 `source_ref` 可覆盖
- **feeds**: 默认不钉版本（跟随上游）；需要复现旧构建时显式 `pin_feeds=yes`，并同步确认 `configs/ponwrt/ponwrt-feeds.conf` 的 7 个 feed 提交与源码同期
- **dl/ / ccache 缓存**: 按实际 `SOURCE_REF` + 设备 + 配置哈希分 key；日更组件 APK 另按 `base_ref` 独立缓存，同一底座连续多天复用
- **旧记录清理**: 自动删除 7 天前 / 超出 3 条的 workflow runs；ZWRT 三线的 Release 按设备 tag 前缀各保留最近 5 个

## 仓库结构

```
├── .github/workflows/
│   ├── build-ponwrt-xg040g.yml            # 线 1: PonWrt XG-040G-MD
│   ├── auto-build-ponwrt.yml              # 线 1: 上游更新看门狗 (每日 03:05 北京)
│   ├── build-immortalwrt-cudy-tr3000.yml  # 线 2: Cudy TR3000 (自动增量)
│   ├── build-zwrt-g7615v2.yml             # 线 3: ZWRT ZXHN G7615V2 (ZX279133)
│   ├── build-zwrt-f7005mv3.yml            # 线 4: ZWRT ZXHN F7005MV3（机型） (ZX279133, 包集合同线 3 但无 Wi-Fi)
│   ├── build-zwrt-g7615av5.yml            # 线 5: ZWRT ZXHN G7615AV5 (ZX279133, 原生 mt76 / FTTR)
│   ├── auto-track-zwrt-upstream.yml        # ZWRT next 上游看门狗 (内核/组件分流, 基线由构建线成功后回写)
│   ├── daily-zwrt-packages.yml             # ZWRT 三设备按天组件 APK 日更 (底座 = base/<device>.json)
│   ├── daily-ponwrt-packages.yml           # PonWrt XG-040G-MD 按天组件 APK 日更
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
│   ├── inject-fwupdate-defaults.sh        # 注入 APK 签名公钥 / apk 源 / (可选) fwupdate 默认值
│   ├── check-kernel-delta.sh              # 上游 BASE..HEAD 内核/平台路径变更判定
│   ├── check-upstream-shortcircuit.sh     # 日更流短路: 上游 HEAD 与已发布 source.json 一致则跳过
│   ├── sync-upstream-userspace.sh         # 在底座源码树上仅同步上游用户态 package/ 变更
│   ├── write-base-manifest.sh             # 写出 gh-pages:base/<device>.json 底座信息
│   ├── prepare-fwupdate-release.sh        # 生成 fwupdate 兼容 .bin 与 Release tag
│   ├── build-apk-feed.sh                  # 抽取纯用户态 APK 并生成同签名 packages.adb
│   ├── publish-apk-feed.sh                # 推送 packages/<device>/ 到 gh-pages
│   ├── build-kmod-feed.sh                 # all_kmods=yes: 抽取全部 kmod-*.apk 并同签名建索引
│   └── publish-kmod-feed.sh               # all_kmods=yes: 推送 kmod/<device>/ 到 gh-pages
├── patches/
│   ├── airoha-kernel/947-01, 947-02       # QDMA SRAM 拥塞剖面
│   └── airoha-xpon/949-*                 # MBI RX 溢出复位
├── docs/
│   └── flash-guides/                      # 刷机 / 救砖手册 (原 flash-guides 孤立分支迁入)
├── configs/
│   ├── ponwrt/                            # extra.config / required-packages.txt / feeds.conf / diy-part1,2.sh
│   ├── cudy-tr3000/                       # extra.config / required-packages.txt / diy-part2.sh
│   ├── zwrt-g7615v2/                      # extra.config / required-packages.txt
│   ├── zwrt-f7005mv3/                     # extra.config / required-packages.txt
│   ├── zwrt-g7615av5/                     # extra.config (VM 实战 353 包固化) / required-packages.txt
│   └── apk/                                # public-key.pem（与 Secret APK_SIGNING_KEY 配对）
├── refs/
│   ├── ponwrt.last-built-ref              # PonWrt pin 唯一真相源 (看门狗派发成功后回写)
│   ├── zwrt-next.last-built-ref           # ZWRT next 权威基线 (三设备共用, 发布成功后回写)
│   ├── kmods/                              # <device>.enabled 存在即为该设备开启 all_kmods 专属 kmod 源
│   └── cudy-tr3000.last-built-ref         # 已编译的上游版本 (自动回写)
├── README.md
└── LICENSE
```

> 根目录只保留 `README.md` / `LICENSE` / `configs/` / `refs/` / `scripts/` / `patches/` / `docs/` / `.github/`。
> 配置按设备分组，pin 集中在 `refs/`。workflow 的 `push.paths` 与引用路径已同步。

## 分支

| 分支 | 状态 | 内容 |
|---|---|---|
| `main` | **活跃** | 云编译配置、workflow、产物校验脚本（就是这里） |
| [`gh-pages`](https://github.com/Kikoch/Openwrt-Actions/tree/gh-pages) | **活跃** | ZWRT / PonWrt 用户态 APK 源 `packages/<device>/packages.adb`、底座清单 `base/<device>.json`、可选专属 kmod 源 `kmod/<device>/packages.adb` + 签名公钥 |

2026-12-27 已删除 5 个孤立分支（`flash-guides`、`xg-backup`、`verify-192-upstream`、
`usb-fix-1c5bb77`、`work/actions-feeds-mbi-rootfs`），并删除冻结的 `refs/g7615v2.last-built-ref`。
刷机文档已迁入 [`docs/flash-guides/`](docs/flash-guides/)；原厂分区备份不再随仓库分发，务必用设备自身备份。

## 使用说明

1. 改对应的 `.config` 并 push 到 main → 自动触发（或在 Actions 页手动 Run workflow）
2. 编译约 1.5~2.5 小时（命中 `dl/` 缓存会更快）
3. 产物校验通过后，在 run 页底部 **Artifacts** 下载固件目录
4. ZWRT 三线 + PonWrt 校验通过后默认自动发布 Release（ZWRT 含 fwupdate `.bin`），同步更新 `gh-pages` 的用户态 APK 源与 `base/<device>.json`；`release: no` 可只出 artifact。需要全部内核模块时新建 `refs/kmods/<device>.enabled`，自动追新会按设备跟随 `all_kmods=yes` 发布同签名 kmod 源
5. 日常组件升级：设备执行 `apk update && apk upgrade`；仅当上游内核/平台变更时才会出现新基础固件，此时 ZWRT 三设备用 `fwupdate upgrade`，XG-040G-MD 用 sysupgrade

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

刷机 / 救砖手册在 **[`docs/flash-guides/`](docs/flash-guides/)**：

- [Nokia XG-040G-MD (UBI)](docs/flash-guides/xg-040g-md.md) — 网页 U-Boot 救砖、首次迁移串口步骤、`bosa`/`ri` 备份警示（参考 [Loong1996 恢复指南](https://loong1996.github.io/ImmortalWrt-Airoha/recovery-guide.html)）
- [Cudy TR3000](docs/flash-guides/cudy-tr3000.md) — 三种 profile 与设备状态对应表、原厂→OpenWrt 迁移、救砖


**XG-040G-MD**: 刷机前备份 `bosa`、`ri` 两个 UBI 卷（光口校准与身份数据）。
刷机前跑 `sysupgrade -T` 检查，失败不要强制升级。

## 免责声明

PonWrt 是用于研究和开发的开源光猫固件项目。

刷写固件或修改 PON 相关配置存在风险，可能导致设备无法启动、配置或设备数据丢失、
PON 无法注册等问题。操作前请务必备份原厂固件及设备相关数据（逐机唯一的 `bosa` / `ri` 不可跨机恢复）。

使用者应自行确保操作符合当地法律法规及运营商相关规定。请勿将本项目用于未经授权的
网络接入、冒用或复制他人设备身份，或干扰运营商网络正常运行。

因刷写、配置或使用本项目产生的设备故障、网络服务异常及其他后果，由使用者自行承担。

PON 驱动和 LuCI 页面存在，不代表一定能通过你的运营商 OLT 注册。使用设备自身的
`bosa`/`ri`，并在设备上核对 PON 注册、OMCI/OAM、VLAN 与 PPPoE 状态。

## 遗留待办（2026-12-27 分层重构后）
- [ ] 派发一次 ZWRT 基础固件构建 + 一次 `daily-zwrt-packages.yml`，验证 `base/<device>.json` 写出、公钥注入 `/etc/apk/keys/public-key.pem`、Release 与 APK feed 发布全链路
- [ ] 派发一次 PonWrt 基础固件构建 + 一次 `daily-ponwrt-packages.yml`，验证 `packages/xg-040g-md/packages.adb` 同签名校验
- [ ] 观察 `auto-track-zwrt-upstream.yml` / `auto-build-ponwrt.yml` 首次内核/组件分流是否符合预期（只出 APK 时不生成新固件）
- [ ] 设备端实测 `apk update && apk upgrade`（须用户确认，当前未对设备做任何写操作）

## License

[MIT](LICENSE) © P3TERX（模板）
