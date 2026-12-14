#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""
G7615V2 下行 FTTR 光口接线补丁（ZX279201 mini-OLT + UX3326 BoB）。

上游 zx279133-zte-g7615v2.dts 的头注释已确认本机硬件存在下行光口：
    "FTTR downstream optical port (ZX279201 mini-OLT + UX3326 BoB with
     bob_ux3326.bin on I2C1 p0-8/p0-9 & reset ZX279201 GPIO 6)"
但 DTS 代码里五处一处都没写，结果是：

  - 缺 zte,companion-fttr      ⇒ 内核不建 fttr0（UNI56 用户数据口）
  - 缺 zte,companion-miniolt   ⇒ 内核不建 mini-olt（0x0701 OMCI 通道）
  - 缺 zte,miniolt-enable      ⇒ miniolt_power 写入 -ENODEV，PON SerDes 起不来
  - 缺 zte,fttr-i2c + i2c 节点 ⇒ zte-fttrd 无法解析 UX3326 的总线号
  - 缺 ux3326-reset-gpios 且    ⇒ UX3326 硬复位无从下发（还需 gpio-controller,
    zx279201 不是 gpiochip      #gpio-cells 让 MFD 注册 gpio_chip，ngpio=8）

现网只读实测（2026-12-14）：PPU 已 arm "UNI57 + FTTR UNI56"，
innerport_status=0x3 / innerport_xmac0_link=1，SoC 侧数据面就绪，只差 DT 接线。

实现按同源 G7615AV5（已量产验证）的同构写法移植。幂等：已打过的项跳过；
锚点在但结构变了（计数既非 0 也非 1）直接 FATAL，提醒人工复核，不静默写坏。

用法: patch-g7615v2-fttr.py <path/to/zx279133-zte-g7615v2.dts>
"""

import sys

# --- 7a) UX3326 BoB 管理总线：p0-8 = gpio0.9 SCL / p0-9 = gpio0.10 SDA ---
# 节点名故意不带 "pon"，否则 zte_find_pon_i2c_bus() 会把它当二级 BOSA。
I2C_NODE = """\t/*
\t * Downstream FTTR mini-OLT UX3326 BoB management bus on p0-8 (gpio0.9
\t * SCL) / p0-9 (gpio0.10 SDA), matching OEM i2c1_setup for UX3326.ko.
\t * The node name deliberately omits "pon" so zte_find_pon_i2c_bus()
\t * never confuses UX3326 with GN28L96/GN28L97 on &pon_i2c.
\t */
\tfttr_i2c: i2c-fttr-bob {
\t\tcompatible = "i2c-gpio";
\t\tsda-gpios = <&gpio0 10 (GPIO_ACTIVE_HIGH | GPIO_OPEN_DRAIN)>;
\t\tscl-gpios = <&gpio0 9 (GPIO_ACTIVE_HIGH | GPIO_OPEN_DRAIN)>;
\t\ti2c-gpio,delay-us = <2>;
\t\t#address-cells = <1>;
\t\t#size-cells = <0>;
\t\tpinctrl-names = "default";
\t\tpinctrl-0 = <&fttr_i2c_pins>;
\t};

"""

# --- 7b) 引脚组：p0-8/p0-9 走 gpio 功能 ---
PINCTRL_GROUP = """
\tfttr_i2c_pins: fttr-i2c-pins {
\t\tpins = "p0-8", "p0-9";
\t\tfunction = "gpio";
\t};
"""

# --- 7c) 放开 p0-9：基础 dtsi 的 pwm_pins 默认占 "p0-9","p0-13" ---
PWM_OVERRIDE = """/*
 * CPU DVFS uses only PWM0 (p0-13) on this board; release p0-9 so the
 * downstream FTTR UX3326 BoB bus can drive it as i2c SDA.
 */
&pwm_pins {
\tpins = "p0-13";
};

"""

# --- 7d) ZX279201 上的 mini-OLT / UX3326 接线 ---
ZX201_PROPS = """\t\tzte,miniolt-enable;
\t\tzte,fttr-i2c = <&fttr_i2c>;
\t\tux3326-reset-gpios = <&zx279201 6 GPIO_ACTIVE_LOW>;
\t\tgpio-controller;
\t\t#gpio-cells = <2>;
"""

# --- 7e) SoC 侧 UNI56 用户口 + 0x0701 OMCI 通道 ---
NPPT_PROPS = "\tzte,companion-miniolt;\n\tzte,companion-fttr;\n"


def fail(msg):
    print("FATAL: %s" % msg, file=sys.stderr)
    sys.exit(1)


def insert_after_once(s, anchor, block, label):
    """anchor 必须唯一；block 已存在则跳过（幂等）。"""
    n_anchor = s.count(anchor)
    n_block = s.count(block)
    if n_anchor == 0:
        fail("%s: 锚点不存在，上游 DTS 结构变了，人工复核:\n%r" % (label, anchor))
    if n_anchor > 1:
        fail("%s: 锚点出现 %d 次（期望 1），人工复核:\n%r" % (label, n_anchor, anchor))
    if n_block == 1:
        print("[7] %s: 已存在，跳过" % label)
        return s
    if n_block > 1:
        fail("%s: 注入块出现 %d 次（期望 0/1），人工复核" % (label, n_block))
    return s.replace(anchor, anchor + block, 1)


def insert_before_once(s, anchor, block, label):
    n_anchor = s.count(anchor)
    n_block = s.count(block)
    if n_anchor != 1:
        fail("%s: 锚点出现 %d 次（期望 1），上游 DTS 结构变了，人工复核:\n%r"
             % (label, n_anchor, anchor))
    if n_block == 1:
        print("[7] %s: 已存在，跳过" % label)
        return s
    if n_block > 1:
        fail("%s: 注入块出现 %d 次（期望 0/1），人工复核" % (label, n_block))
    return s.replace(anchor, block + anchor, 1)


def main():
    if len(sys.argv) != 2:
        fail("用法: %s <dts>" % sys.argv[0])
    path = sys.argv[1]
    s = open(path, encoding="utf-8").read()

    # 7a：插在根节点 soc { bdinfo } 之前（同一个 / { } 块内）
    s = insert_before_once(
        s,
        "\tsoc {\n\t\t/*\n\t\t * Fallback hardware metadata for zte-pon-tools"
        " (vid=77 / 0x4d).",
        I2C_NODE,
        "fttr_i2c node",
    )

    # 7b：&pinctrl 里加引脚组
    s = insert_after_once(
        s,
        "\tzte,pad-cfg = <0x6c 0x228a2890>;\n",
        PINCTRL_GROUP,
        "fttr_i2c_pins group",
    )

    # 7c：pwm_pins 覆盖放在 &mdio0 之前
    s = insert_before_once(
        s,
        "&mdio0 {\n",
        PWM_OVERRIDE,
        "pwm_pins override",
    )

    # 7d：zx279201 节点加接线（frame-gap 之后、phy-handle 之前）
    s = insert_after_once(
        s,
        "\t\tzte,frame-gap-us = <12>;\n",
        ZX201_PROPS,
        "zx279201 mini-OLT props",
    )

    # 7e：&nppt 加 UNI56 / OMCI 两个 companion 标记
    s = insert_after_once(
        s,
        "\tzte,companion-lan = <&zx201_lan>;\n",
        NPPT_PROPS,
        "nppt companion props",
    )

    open(path, "w", encoding="utf-8").write(s)

    # 落地自检：五处缺一不可
    must = [
        "fttr_i2c: i2c-fttr-bob {",
        "fttr_i2c_pins: fttr-i2c-pins {",
        '&pwm_pins {\n\tpins = "p0-13";',
        "zte,miniolt-enable;",
        "zte,fttr-i2c = <&fttr_i2c>;",
        "ux3326-reset-gpios = <&zx279201 6 GPIO_ACTIVE_LOW>;",
        "gpio-controller;",
        "zte,companion-miniolt;",
        "zte,companion-fttr;",
    ]
    for m in must:
        if m not in s:
            fail("注入后仍缺 %r" % m)
    print("[7] G7615V2 下行 FTTR 接线完成（%d 处断言全部命中）" % len(must))


if __name__ == "__main__":
    main()
