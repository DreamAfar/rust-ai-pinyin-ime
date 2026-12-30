#!/usr/bin/env python3
"""从万象词表中筛出「现词库没有的独有词条」，用于保守吸收而不覆盖现有词频。

用法:
    python tools/lexicon/wanxiang_only.py <base_keys.tsv> <wanxiang_rime_dir> <out.dict.yaml> \
        [--min-weight N] [--tables jichu,cuoyin,duoyin,diming,mingren,yiren]

base_keys.tsv 由 `dump_keys` 导出，每行 `text\\tsyllable_key`（如 `查看\\tcha'kan`）。
"""
import argparse
import collections
import os


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("base_keys")
    ap.add_argument("wx_dir")
    ap.add_argument("out")
    ap.add_argument("--min-weight", type=float, default=0.0)
    ap.add_argument("--tables", default="jichu,cuoyin,duoyin,diming,mingren,yiren")
    args = ap.parse_args()

    base = set()
    with open(args.base_keys, "r", encoding="utf-8") as f:
        for line in f:
            c = line.rstrip("\n").split("\t")
            if len(c) >= 2:
                base.add((c[0], c[1]))

    total = overlap = 0
    kept = 0
    by_table = collections.Counter()
    by_len = collections.Counter()
    weight_sum = 0.0
    min_w = float("inf")
    with open(args.out, "w", encoding="utf-8", newline="\n") as fout:
        fout.write("# wanxiang-only entries (not in baseline lexicon)\n---\n...\n")
        for name in [t.strip() for t in args.tables.split(",") if t.strip()]:
            path = os.path.join(args.wx_dir, f"wanxiang_{name}.dict.yaml")
            with open(path, "r", encoding="utf-8") as fin:
                in_header = False
                for line in fin:
                    s = line.strip()
                    if not s or s.startswith("#"):
                        continue
                    if s == "---":
                        in_header = True
                        continue
                    if s == "...":
                        in_header = False
                        continue
                    if in_header:
                        continue
                    p = s.split("\t")
                    if len(p) < 3:
                        continue
                    text, py, w = p[0], p[1], p[2]
                    try:
                        wf = float(w)
                    except ValueError:
                        continue
                    key = py.replace(" ", "'")
                    total += 1
                    if (text, key) in base:
                        overlap += 1
                        continue
                    if wf < args.min_weight:
                        continue
                    fout.write(f"{text}\t{py}\t{w}\n")
                    kept += 1
                    by_table[name] += 1
                    nchar = len(text)
                    by_len[min(nchar, 8)] += 1
                    weight_sum += wf
                    min_w = min(min_w, wf)
    print(f"base keys = {len(base)}")
    print(f"wanxiang total={total} overlap={overlap} ({overlap / total * 100:.1f}%) unique={total - overlap}")
    print(f"kept (min_weight={args.min_weight}) = {kept}, weight_sum={weight_sum:.0f}")
    print("by table:", dict(by_table))
    print("by char len:", dict(sorted(by_len.items())))


if __name__ == "__main__":
    raise SystemExit(main())
