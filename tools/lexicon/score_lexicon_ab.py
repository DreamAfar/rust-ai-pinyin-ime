#!/usr/bin/env python3
"""对 rust-replay 输出（id\\t首选文本）计算整句首选准确率，并支持两份结果逐句 diff。

用法:
    python tools/lexicon/score_lexicon_ab.py --dataset <nova-eval.tsv> --result a.tsv [--other b.tsv]
"""
import argparse
import re


def load_gold(dataset):
    gold = {}
    splits = {}
    with open(dataset, "r", encoding="utf-8") as f:
        header = f.readline().rstrip("\n").split("\t")
        try:
            si = header.index("sentence")
            ii = header.index("id")
        except ValueError:
            si, ii = 3, 0
        spi = header.index("split") if "split" in header else -1
        for line in f:
            cols = line.rstrip("\n").split("\t")
            if len(cols) <= max(si, ii):
                continue
            gold[cols[ii]] = re.sub(r"\s+", "", cols[si])
            if spi >= 0 and len(cols) > spi:
                splits[cols[ii]] = cols[spi]
    return gold, splits


def load_result(path):
    out = {}
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            cols = line.rstrip("\n").split("\t")
            if len(cols) >= 2:
                out[cols[0]] = re.sub(r"\s+", "", cols[1])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dataset", default="D:/WorkSpace/nova-eval/data/nova-eval.tsv")
    ap.add_argument("--result", required=True)
    ap.add_argument("--other", default="")
    ap.add_argument("--by-split", action="store_true")
    args = ap.parse_args()

    gold, splits = load_gold(args.dataset)
    a = load_result(args.result)
    ids = [i for i in gold if i in a]
    hit_a = sum(1 for i in ids if a[i] == gold[i])
    print(f"A: {args.result}")
    print(f"   hit={hit_a}/{len(ids)} = {hit_a / max(1, len(ids)) * 100:.2f}%")
    b = load_result(args.other) if args.other else None
    ids2 = [i for i in ids if b is None or i in b]
    if b is not None:
        hit_b = sum(1 for i in ids2 if b[i] == gold[i])
        print(f"B: {args.other}")
        print(f"   hit={hit_b}/{len(ids2)} = {hit_b / max(1, len(ids2)) * 100:.2f}%")
    if args.by_split:
        groups = {}
        for i in ids2:
            groups.setdefault(splits.get(i, "?"), []).append(i)
        print("\n-- per split (A -> B) --")
        for sp in sorted(groups):
            g = groups[sp]
            ha = sum(1 for i in g if a[i] == gold[i])
            line = f"  {sp:28s} n={len(g):4d} A={ha / len(g) * 100:6.2f}%"
            if b is not None:
                hb = sum(1 for i in g if b[i] == gold[i])
                line += f"  B={hb / len(g) * 100:6.2f}%  ({(hb - ha):+d})"
            print(line)
    if b is not None:
        fix = [i for i in ids2 if a[i] != gold[i] and b[i] == gold[i]]
        brk = [i for i in ids2 if a[i] == gold[i] and b[i] != gold[i]]
        print(f"\n   B-only-fix={len(fix)}  B-only-break={len(brk)}  net={len(fix) - len(brk):+d}")
        print("\n-- sample B fixes (gold | A -> B) --")
        for i in fix[:15]:
            print(f"  {i}\t{gold[i]}\t| {a[i]} -> {b[i]}")
        print("\n-- sample B breaks (gold | A -> B) --")
        for i in brk[:15]:
            print(f"  {i}\t{gold[i]}\t| {a[i]} -> {b[i]}")


if __name__ == "__main__":
    raise SystemExit(main())
