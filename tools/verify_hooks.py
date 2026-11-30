#!/usr/bin/env python3
"""
校验 Tweak.m 中登记的 Hook 目标是否真实存在于 QQ 9.3.90 的符号表中。

symbols.json 由自写 Mach-O 解析器从 IPA 的未加密段导出：
  - __objc_classname  -> 类名表
  - __objc_methname   -> 选择器名表
二进制主程序为 DRM 加密（cryptid=1），方法体不可读，
但上述两个字符串表位于未加密的 __RODATA 段，可完整提取。

用法:
    python3 tools/verify_hooks.py            # 仅报告
    python3 tools/verify_hooks.py --strict   # 有缺失则退出码 1
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
TWEAK = os.path.join(ROOT, "Tweak.m")
SYMBOLS = os.path.join(HERE, "symbols.json")


def clean_source(path):
    src = open(path, encoding="utf-8").read()
    src = re.sub(r"/\*.*?\*/", "", src, flags=re.S)
    src = re.sub(r"//[^\n]*", "", src)
    return src


def parse_targets(path):
    """从 Tweak.m 提取所有 @\"selector\" 形式的 Hook 目标与 @\"Class\" 形式类名。"""
    src = clean_source(path)
    strings = re.findall(r'@"([A-Za-z_][A-Za-z0-9_]*)"', src)
    colon_strings = re.findall(r'@"([A-Za-z_][A-Za-z0-9_]*:[A-Za-z0-9_:]*)"', src)

    selectors = set(colon_strings)
    selectors.update(
        s for s in strings
        if re.match(r"^(can|is|should|check|shake)", s)
    )
    # 排除配置键/日志字符串/动态面板自定义方法等误报
    selectors.discard("VerboseLog")
    selectors = {s for s in selectors if not s.startswith("qqex")}
    classes = set(
        re.findall(r'@"((?:Drawer|DecorateDrawer|NewDrawer)[A-Za-z]*)"', src)
    )
    classes.update(re.findall(r'objc_getClass\("([A-Za-z0-9_]+)"\)', src))
    return sorted(selectors), sorted(classes)


def main():
    strict = "--strict" in sys.argv
    sym = json.load(open(SYMBOLS, encoding="utf-8"))
    known_sels = set(sym["selectors"])
    known_cls = set(sym["classes"])

    sels, cls = parse_targets(TWEAK)
    print("目标: %s %s (%s)\n" % (
        sym["_meta"].get("app", "?"),
        sym["_meta"].get("version", "?"),
        sym["_meta"].get("bundle", "?"),
    ))

    ok = miss = 0
    for s in sels:
        hit = s in known_sels
        print("  %s selector %s" % ("OK " if hit else "NG ", s))
        ok += hit
        miss += (not hit)
    for c in cls:
        hit = c in known_cls
        print("  %s class    %s" % ("OK " if hit else "NG ", c))
        ok += hit
        miss += (not hit)

    print("\n通过 %d 项，异常 %d 项" % (ok, miss))
    if strict and miss:
        print("符号校验未通过：Tweak.m 中存在 IPA 中不存在的新 Hook 目标，请重新分析二进制。")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
