#!/usr/bin/env bash
# 兼容 immortalwrt/packages 2026-12-20 移除 lang/rust/rust-package.mk (3a9f8b5d42)。
#
# pbs05/openwrt-pon-userspace 的 airoha-ponctl / airoha-pon-daemons 仍 include
# $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk 并声明 PKG_BUILD_DEPENDS:=rust/host；
# 两者在 packages feed 移除 Rust toolchain 后都不存在，编译直接报
#   Makefile:15: .../feeds/packages/lang/rust/rust-package.mk: No such file or directory
#
# pbs05/ponwrt 核心 (c2dec6dfb) 自带 include/rust-package.mk + tools/rust +
# package/libs/libstd-rust，配合 CONFIG_RUST_TOOLCHAIN_PREBUILT=y 即可原生构建 Rust 包。
# 本脚本在 feeds update/install 之后把这两个 Makefile 迁到核心助手并去掉 rust/host；
# 幂等：上游 pon_userspace 修复后自动跳过，不重复改写。
set -eu

python3 - <<'PY'
from pathlib import Path

OLD = "include $(TOPDIR)/feeds/packages/lang/rust/rust-package.mk"
NEW = "include $(INCLUDE_DIR)/rust-package.mk"
CORE = Path("include/rust-package.mk")
if not CORE.is_file():
    raise SystemExit("FATAL: 核心缺 include/rust-package.mk，无法迁移 Rust 包构建助手")

targets = (
    "feeds/pon_userspace/airoha-ponctl/Makefile",
    "feeds/pon_userspace/airoha-pon-daemons/Makefile",
)
for rel in targets:
    p = Path(rel)
    if not p.is_file():
        print(f"[rust-compat] {rel} 不存在，跳过")
        continue
    s = p.read_text(encoding="utf-8")
    orig = s
    if OLD in s:
        s = s.replace(OLD, NEW)
    lines = []
    for line in s.splitlines(keepends=True):
        nl = "\n" if line.endswith("\n") else ""
        body = line.rstrip("\r\n")
        if body.startswith(("PKG_BUILD_DEPENDS:=", "PKG_BUILD_DEPENDS+=")) and "rust/host" in body:
            op = ":=" if ":=" in body else "+="
            head, tail = body.split(op, 1)
            items = [x for x in tail.split() if x != "rust/host"]
            line = (head + op + (" " + " ".join(items) if items else "")) + nl
        lines.append(line)
    s = "".join(lines)
    if s != orig:
        p.write_text(s, encoding="utf-8")
        print(f"[rust-compat] 已迁移 {rel} -> {NEW} 并移除 rust/host")
    else:
        print(f"[rust-compat] {rel} 无需修改（上游已兼容）")
PY
