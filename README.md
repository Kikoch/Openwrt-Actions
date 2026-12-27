# PonWrt-Actions

> **About（仓库简介）**
> Cloud-build PonWrt firmware for Nokia XG-040G-MD (Airoha AN7581 XG-PON) with signed userspace APK feeds and artifact-level verification before release.

本仓库由 `Kikoch/Openwrt-Actions` 于 2026-12-28 拆分而来，**只维护 PonWrt XG-040G-MD 一条编译线**（上游 [`pbs05/ponwrt`](https://github.com/pbs05/ponwrt)）；ZWRT 三设备（G7615V2 / G7615AV5 / F7005MV3）已迁至 [`Kikoch/ZWRT-Actions`](https://github.com/Kikoch/ZWRT-Actions)。

设计原则：**源码定版、产物先校验后发布；内核与组件分层升级。** 编译成功不等于固件能用——`.config` 看着对，产物里可能根本没有目标设备的镜像。

## 分层升级模型

| 层 | 内容 | 触发 | 设备侧动作 |
|---|---|---|---|
| 基础固件 | 内核 + 开机必需模块 + `luci-app-package-manager` + 稳定 APK 签名公钥 | 上游变更命中 `target/linux/`、`include/version.mk`、`include/kernel*`、`package/kernel/`、`toolchain/`、`rules.mk` 等内核/平台路径 | sysupgrade 整包升级（会重启） |
| 组件 APK | 纯用户态 APK，同签名、过滤所有 `kmod-*`/`kernel` 依赖 | 上游变更只涉及用户态包/feeds；每日 04:15 北京时间兜底刷新 | `apk update && apk upgrade`，不重启、不刷机 |

底座记录：`gh-pages:base/xg-040g-md.json` 保存基础固件实际使用的 `base_ref`、`kernel_release`、`libc_version` 与 `core_libs`（`libustream` / `libopenssl` / `libmbedtls` / `libc` / `libubox` 等受保护基础库基线版本和 `provides` soname）。日更组件 APK 构建 checkout 到该 `base_ref`，只同步上游 feeds 与 `BASE..HEAD` 用户态 `package/` 变更，保证 APK 依赖链始终兼容已装内核。

**依赖库兼容性守门**（`scripts/apk-compat.py`）：受保护基础库本身不进 APK feed；用户态包若对受保护库施加版本约束、依赖底座未提供的 `so:*` soname，或依赖底座未装的 TLS 后端等同族库，全部剔除并记入 `excluded.txt`。

## 调度（北京时间）

| 时间 | UTC | Workflow | 作用 |
|---|---|---|---|
| 03:05 | `5 19 * * *` | `auto-build-ponwrt.yml` | 追 `pbs05/ponwrt` master HEAD：内核/平台变则抬 pin 并编基础固件，否则派发组件 APK |
| 04:15 | `15 20 * * *` | `daily-ponwrt-packages.yml` | 组件 APK 日更（兜底刷新） |

**日更短路**：比对上游 HEAD 与 `gh-pages:packages/xg-040g-md/source.json` 的 `upstream_head`（同时校验 `base_ref`），一致则跳过整场编译；手动派发可用 `force=true` 强制重建。

基线 `refs/ponwrt.last-built-ref` 由看门狗在派发成功后回写；`force=yes` 可无条件构建基础固件。

## Build PonWrt XG-040G-MD

- **产物**: `ponwrt-airoha-an7581-nokia_xg-040g-md-ubi-*-sysupgrade.itb`（+ `-initramfs-recovery.itb`）
- **内置**: 中文 LuCI（**仅 bootstrap 主题**）、OpenClash、IPTV（`luci-app-iptv` + `luci-i18n-iptv-zh-cn`）、DDNS、attendedsysupgrade、package-manager、WireGuard、BBR、nft-fullcone、zram-swap、USB3 存储
- **PON 全栈**: `kmod-airoha-en7572` / `kmod-airoha-xpon` / `kmod-airoha-pon-frontend` / `airoha-ponctl` / `airoha-pond` / `luci-app-pon`
- **现行构建策略（2026-11-04 起）**: 纯上游基线，只叠加两个上游自己已实测的定点修复，各自可开关：
  - `patches/airoha-xpon/949-*`：MBI RX 溢出风暴触发 MAC epoch 复位（修 PPPoE 掉线后死锁，上游 issue #49）
  - `patches/airoha-kernel/947-01/02`：AN7581 QDMA SRAM 拥塞剖面（修 lan2/lan3 卡 300–500M，上游 PR #64）
  - 手动 dispatch 用 `mbi_fix=no` / `sram_fix=no` 分别关掉。不再自创补丁；CVE-2026-98432 的本地回移补丁已随内核 6.18.60 删除，不要回加。
  - `scripts/fix-pon-userspace-rust-include.sh`：feeds install 后幂等迁移 `airoha-ponctl` / `airoha-pon-daemons` 的 Rust include 到核心 `include/rust-package.mk`（`immortalwrt/packages` 移除 `lang/rust` 后必需），配合 `CONFIG_RUST_TOOLCHAIN_PREBUILT=y` + `CONFIG_USE_RUST_TOOLCHAIN=y`。
- **feeds**: 默认跟随源码自带的 `feeds.conf.default`（等同官方 CI）；`pin_feeds=yes` 才用 `configs/ponwrt/ponwrt-feeds.conf` 钉旧提交。钉旧 feeds 撞过上游组 ID，别「pin 不动只重编」造成混血。
- **手动参数**: `source_ref`、`pin_feeds`、`skip_verify`、`mbi_fix`、`sram_fix`、`release`（默认 `yes`）
- **已验证**: XG-PON 光口、2.5G LAN（EN8811H）、PPPoE

## 产物层校验

`scripts/verify-firmware.sh` 在编译后、上传前执行，校验不过 → 不上传 artifact、不发 Release；由 `scripts/verify-ponwrt.sh` 转发调用。

| 校验项 | 挡住的问题 |
|--------|-----------|
| 产物目录有可刷写镜像 | 编译静默失败 |
| `profiles.json` 含期望 profile | 目标写错 |
| **有文件名含期望 profile 的镜像** | `make defconfig` 把多个 `DEVICE_*=y` 收敛成最后一个，产物里根本没有目标设备 |
| `supported_devices` 含期望板名 | 刷机时 `sysupgrade` 拒绝镜像 |
| `*.manifest` 含全部关键包（`configs/ponwrt/ponwrt-required-packages.txt`） | per-device packages 被清空导致驱动静默落选（PON/2.5G 全灭） |
| 禁止的 profile 未混入产物 | 多 profile 配置互相污染 |

同时归档进产物目录：`build.config`、`SHA256SUMS`、`build-info.txt`。

## 用户态 APK 源与签名锚

- **APK 源**：`https://kikoch.github.io/PonWrt-Actions/packages/xg-040g-md/packages.adb`（`gh-pages` 分支）。只收录不含 `kmod-*` / `kernel` 依赖的用户态 APK，剔除 `base-files`/`libc`/`libgcc`/`kernel` 核心包。
- **签名锚**：APK 私钥存于仓库 Secret `APK_SIGNING_KEY`（P-256），公钥在 `configs/apk/public-key.pem` 并随每次固件编入设备 `/etc/apk/keys/public-key.pem`，`apk update && apk add/upgrade` 无需 `--allow-untrusted`。通用 OpenWrt/ImmortalWrt SNAPSHOT `distfeeds.list` 默认禁用（ABI 不兼容）。
- **整包升级**：PonWrt 上游无 `fwupdate`，整包升级走 sysupgrade；APK 不能升级 kernel 本体，也不能安装跨 vermagic 的 `kmod-*`。

> 从 `Kikoch/Openwrt-Actions` 迁移而来、已刷旧固件的设备需手动改 `/etc/apk/repositories.d/customfeeds.list` 中的旧 URL 为 `https://kikoch.github.io/PonWrt-Actions/packages/xg-040g-md/packages.adb`。

## 仓库结构

```
├── .github/workflows/
│   ├── build-ponwrt-xg040g.yml       # 编译线
│   ├── auto-build-ponwrt.yml         # 上游更新看门狗 (每日 03:05 北京)
│   └── daily-ponwrt-packages.yml     # 组件 APK 日更 (每日 04:15 北京)
├── configs/
│   ├── apk/public-key.pem            # 与 Secret APK_SIGNING_KEY 配对
│   └── ponwrt/                       # extra.config / required-packages.txt / feeds.conf / diy-part1,2.sh
├── patches/
│   ├── airoha-kernel/947-01, 947-02  # QDMA SRAM 拥塞剖面
│   └── airoha-xpon/949-*             # MBI RX 溢出复位
├── docs/flash-guides/                # 刷机 / 救砖手册
├── refs/ponwrt.last-built-ref        # 上游 pin 唯一真相源
├── scripts/                          # 校验、补丁注入、Rust include 迁移、APK feed 发布
├── README.md
└── LICENSE
```

## 分支

| 分支 | 内容 |
|---|---|
| `main` | 云编译配置、workflow、产物校验脚本 |
| `gh-pages` | 用户态 APK 源 `packages/xg-040g-md/packages.adb`、底座清单 `base/xg-040g-md.json` + 签名公钥 |

## 使用说明

1. 改 `configs/ponwrt/ponwrt-extra.config` 并 push 到 main → 自动触发（或在 Actions 页手动 Run workflow）
2. 编译约 1.5~2.5 小时（命中 `dl/` / `ccache` 缓存会更快）
3. 产物校验通过后，在 run 页底部 **Artifacts** 下载固件目录；默认自动发布 Release 并刷新 `gh-pages`
4. 日常组件升级：`apk update && apk upgrade`；仅当上游内核/平台变更时才会出现新基础固件，用 sysupgrade 整包升级

## 刷机指南

刷机 / 救砖手册在 **[`docs/flash-guides/xg-040g-md.md`](docs/flash-guides/xg-040g-md.md)**：网页 U-Boot 救砖、首次迁移串口步骤、`bosa`/`ri` 备份警示（参考 [Loong1996 恢复指南](https://loong1996.github.io/ImmortalWrt-Airoha/recovery-guide.html)）。刷机前备份 `bosa`、`ri` 两个 UBI 卷（光口校准与身份数据），跑 `sysupgrade -T` 检查，失败不要强制升级。

## 免责声明

PonWrt 是用于研究和开发的开源光猫固件项目。刷写固件或修改 PON 相关配置存在风险，可能导致设备无法启动、配置或设备数据丢失、PON 无法注册等问题。操作前请务必备份原厂固件及设备相关数据（逐机唯一的 `bosa` / `ri` 不可跨机恢复）。使用者应自行确保操作符合当地法律法规及运营商相关规定，请勿将本项目用于未经授权的网络接入、冒用或复制他人设备身份，或干扰运营商网络正常运行。因刷写、配置或使用本项目产生的设备故障、网络服务异常及其他后果，由使用者自行承担。PON 驱动和 LuCI 页面存在，不代表一定能通过你的运营商 OLT 注册。使用设备自身的 `bosa`/`ri`，并在设备上核对 PON 注册、OMCI/OAM、VLAN 与 PPPoE 状态。

## License

[MIT](LICENSE) © P3TERX（模板）
