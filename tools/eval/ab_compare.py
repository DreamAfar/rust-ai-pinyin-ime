#!/usr/bin/env python3
"""对比两个版本 ffi_type 二进制的首选输出，用于检测解码器改动带来的回归。

用法：
  python3 tools/eval/ab_compare.py <OLD_BIN> <NEW_BIN> lexicon
  python3 tools/eval/ab_compare.py <OLD_BIN> <NEW_BIN> synthetic
"""

import os
import random
import re
import subprocess
import sys

HEADS = [
    "bing", "zai", "yi", "xian", "gang", "dou", "ye", "jiu", "hai",
    "you", "cai", "kuai", "wo", "ta", "ni", "bu", "mei",
]
MIDS = [
    "bianyi", "anzhuang", "peizhi", "xiufu", "dabao", "zhengli", "chuli",
    "shezhi", "bushu", "xiugai", "gengxin", "baocun", "tijiao", "tongbu",
    "chifan", "shuijiao", "xuexi", "gongzuo", "kaihui", "huijia", "shangban",
    "xiaban", "kanshu", "dianying", "shouji", "diannao", "tianqi", "xinqing",
    "wenti", "jieguo", "xiaoguo", "chuanghu", "yifu", "fangjian", "zuoye",
    "baogao", "wenjian", "daima", "shuju", "xitong",
]
TAILS = ["hao", "wan", "haole", "wanle", "le", "yihou", "zhihou", "deshihou", "ma", ""]

LINE_RE = re.compile(r"^\[\] (\S+) -> (\S+)", re.M)


def run_batch(bin_path: str, pinyins: list[str]) -> dict[str, str]:
    out: dict[str, str] = {}
    for i in range(0, len(pinyins), 400):
        res = subprocess.run(
            [bin_path, "--top", "1"] + pinyins[i : i + 400],
            capture_output=True,
            text=True,
            check=True,
        )
        for m in LINE_RE.finditer(res.stdout):
            out[m.group(1)] = m.group(2)
    return out


def repo_root() -> str:
    return os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def run_lexicon(old_bin: str, new_bin: str) -> None:
    dict_path = os.path.join(repo_root(), "data", "raw", "rime_ice_base.dict.yaml")
    entries: list[tuple[str, str]] = []
    started = False
    with open(dict_path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("..."):
                started = True
                continue
            if not started or line.startswith("#"):
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 3:
                continue
            try:
                weight = int(parts[2])
            except ValueError:
                continue
            text, py = parts[0], parts[1].replace(" ", "")
            if (
                3 <= len(text) <= 7
                and weight >= 300
                and len(py) >= 8
                and all("\u4e00" <= c <= "\u9fff" for c in text)
            ):
                entries.append((text, py))

    random.seed(20261211)
    sample = random.sample(entries, 2500)
    pys = [p for _, p in sample]
    old_out = run_batch(old_bin, pys)
    new_out = run_batch(new_bin, pys)

    ok_old = sum(old_out.get(p) == t for t, p in sample)
    ok_new = sum(new_out.get(p) == t for t, p in sample)
    print(f"lexicon phrases n={len(sample)}  baseline={ok_old}  current={ok_new}")
    print("REGRESSIONS (baseline right, current wrong):")
    for t, p in sample:
        if old_out.get(p) == t and new_out.get(p) != t:
            print(f"  {p:24s} {t} -> {new_out.get(p)}")
    print("FIXES:")
    for t, p in sample:
        if old_out.get(p) != t and new_out.get(p) == t:
            print(f"  {p:24s} {old_out.get(p)} -> {t}")


def run_synthetic(old_bin: str, new_bin: str) -> None:
    pys = [h + m + t for h in HEADS for m in MIDS for t in TAILS]
    old_out = run_batch(old_bin, pys)
    new_out = run_batch(new_bin, pys)
    diffs = [(p, old_out.get(p), new_out.get(p)) for p in pys if old_out.get(p) != new_out.get(p)]
    print(f"synthetic n={len(pys)} changed={len(diffs)}")
    for p, a, b in diffs:
        print(f"{p:24s} {a}  =>  {b}")


def main() -> None:
    if len(sys.argv) != 4 or sys.argv[3] not in ("lexicon", "synthetic"):
        print(f"Usage: {sys.argv[0]} <OLD_BIN> <NEW_BIN> <lexicon|synthetic>", file=sys.stderr)
        sys.exit(2)
    old_bin, new_bin, mode = sys.argv[1], sys.argv[2], sys.argv[3]
    if mode == "lexicon":
        run_lexicon(old_bin, new_bin)
    else:
        run_synthetic(old_bin, new_bin)


if __name__ == "__main__":
    main()
