#!/usr/bin/env python3
"""APK feed 与基础固件的依赖库兼容性守门（单一真相源）。

背景：日更组件 APK 在「基础固件底座 commit」上编译，但 feeds 与上游 package/
变更跟随最新 HEAD。上游一旦升级 libopenssl / libustream / libmbedtls 等基础库，
新编出的用户态包可能依赖新 soname 或新版本约束，而设备固件里装的是底座版本，
apk upgrade 会把底座库一起换掉，轻则依赖链断裂，重则 netifd/uhttpd 失联。

策略（保守优先）：
  1. 受保护基础库本身不进 APK feed —— 它们由基础固件提供，不通过 apk 升级。
  2. 任何包若对受保护库施加版本约束（>= / = / ~ 等）→ 剔除。
  3. 若提供了 base/<device>.json 的 core_libs 清单：
     - 依赖的 so:* 共享库不在底座 provides 集合 → 剔除（soname 漂移）；
     - 依赖的受保护库名不在底座已装集合 → 剔除（TLS 后端切换等）。
  4. 内核模块 / kernel 依赖一律剔除（原有规则）。

被剔除的包不会进 packages.adb；等内核变更触发基础固件升级、底座刷新后，
与新底座兼容的包自然会在下一轮日更进入 feed。
"""

import json
import re

CORE_PKGS = {"base-files", "libc", "libgcc", "kernel", "libgcc-s1"}

# 与设备底座强绑定的运行库：libc / 工具链 / TLS / 核心 ubus-uci 链 / 压缩与 JSON。
# 注意：libc$ 精确匹配，避免误伤 libc-xxx 之类普通包。
PROTECTED_LIB = re.compile(
    r"^(libustream-|libopenssl|libmbedtls|libwolfssl|libssl|libcrypto|"
    r"zlib|libjson-c|libubox|libubus|libuci|libc$|libgcc|"
    r"libnl-tiny|liblua|libpcre2)"
)

# OpenWrt 基础固件必然内建、且不产出独立 APK 的最小运行库；
# 旧版 base manifest 无 installed_packages 字段时用它兜底，避免误杀全量包。
IMPLICIT_BASE_LIBS = {"libc", "libgcc", "libgcc-s1"}

KDEP = re.compile(r"(^|[, ])(kmod-|kernel($|[=<>~]))")
VER_CONSTRAINT = re.compile(r"[=<>~]")


def as_list(value):
    if not value:
        return []
    if isinstance(value, str):
        return [d.strip() for d in value.split(",") if d.strip()]
    return [str(d).strip() for d in value if str(d).strip()]


def dep_name(dep):
    """从 'libopenssl3 (>=3.0.17-r1)' 或 'so:libssl.so.3' 提取包名/soname。"""
    return re.split(r"[<(>=~ ]", dep, maxsplit=1)[0].strip()


def load_core_libs(manifest_path):
    """返回 (base_libs: set[str], base_sonames: set[str])；无清单时返回空集合。

    注意：apk 索引的 provides 只含虚拟包名（如 libopenssl / libopenssl-any），
    不含 so:* soname —— soname 由 apk 安装时扫描 ELF 动态段自动推导。
    因此这里只从 provides 中筛出显式的 so:* 条目；没有时自动禁用 soname 比对，
    避免把「虚拟 provides 不含 so:*」误判成「所有包 soname 漂移」。
    """
    if not manifest_path:
        return set(), set()
    with open(manifest_path, encoding="utf-8") as f:
        data = json.load(f)
    libs = set(IMPLICIT_BASE_LIBS)
    sonames = set()
    # 镜像内已装包清单（write-base-manifest.sh 从 <profile>.manifest 提取），
    # 覆盖 libc / libgcc 等直接编进镜像、不产独立 APK 的核心包。
    libs.update(data.get("installed_packages") or [])
    for name, info in (data.get("core_libs") or {}).items():
        libs.add(name)
        libs.add(dep_name(name))
        if isinstance(info, dict):
            for p in as_list(info.get("provides")):
                if p.startswith("so:"):
                    sonames.add(p)
                else:
                    # 虚拟 provides（如 libopenssl / libubox / libustream-openssl）
                    # 也要算作底座已装，否则依赖虚拟名的包会被 missing-base-lib 误杀。
                    libs.add(dep_name(p))
    return libs, sonames


def extract_core_libs(index_path):
    """从 apk adbdump 索引中提取受保护基础库，供 write-base-manifest.sh 写入底座清单。"""
    with open(index_path, encoding="utf-8") as f:
        data = json.load(f)
    pkgs = data.get("packages", data) if isinstance(data, dict) else data
    core = {}
    for p in pkgs:
        name = p["name"]
        if PROTECTED_LIB.search(name):
            core[name] = {
                "version": p.get("version", ""),
                "provides": as_list(p.get("provides")),
            }
    return dict(sorted(core.items()))


def classify_package(pkg, base_libs, base_sonames):
    """返回 (keep: bool, reason: str)。reason 为 'ok' 或剔除原因。"""
    name = pkg["name"]
    deps = as_list(pkg.get("depends"))

    if name in CORE_PKGS or name.startswith("kmod-") or name.startswith("kernel"):
        return False, "core/kernel"

    if PROTECTED_LIB.search(name):
        return False, "protected-base-lib"

    for d in deps:
        if KDEP.search(d):
            return False, "depends:" + d

        # 共享库 soname 漂移：仅在底座清单显式给出 so:* 集合时启用。
        if base_sonames and d.startswith("so:") and d not in base_sonames:
            return False, "soname-mismatch:" + d

        if PROTECTED_LIB.search(dep_name(d)):
            # 不允许对底座库施加额外版本约束（如 libopenssl3 >=3.5）
            if VER_CONSTRAINT.search(d):
                return False, "base-lib-version-constraint:" + d
            # 底座未装的同族库（如 TLS 后端从 mbedtls 切到 openssl）
            if base_libs and dep_name(d) not in base_libs:
                return False, "missing-base-lib:" + d

    return True, "ok"
