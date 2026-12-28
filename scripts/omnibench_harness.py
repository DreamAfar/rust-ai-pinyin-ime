#!/usr/bin/env python3
"""OmniBench-6000 <-> 本仓库回放工具（tools/rust-replay）之间的格式转换。

两个子命令：
  to-tsv   把 omnibench_6000.jsonl 里指定赛道转成 rust-replay 需要的 7 列 TSV
           （列序 id / track / category / gold / zrm / pinyin / context，第 1 行是表头）
  to-preds 把 rust-replay 的输出 TSV（id<TAB>top1）转成官方打分的 {"id","pred"} JSONL

用法：
  python scripts/omnibench_harness.py to-tsv  omnibench_6000.jsonl A_tsv.tsv --tracks A B
  python scripts/omnibench_harness.py to-preds A_out.tsv A_preds.jsonl
  python ../score_omnibench.py A_preds.jsonl --data omnibench_6000.jsonl

注意：
- rust-replay 的 `pinyin` 模式读第 6 列（index 5），并会去掉所有空白后逐字符送键，
  所以这里把 `input` 原样放进去即可（A/B 赛道本身就是无空格全拼）。
- Track B 的 target 是候选列表里的一项；本工具输出的是引擎自己的首选，
  不一定在候选表内，因此严格相等口径会明显偏低，仅供观察。
"""
import argparse
import json
import sys
from pathlib import Path

HEADER = "id\ttrack\tcategory\tgold\tzrm\tpinyin\tcontext"


def cmd_to_tsv(args):
    rows = [json.loads(l) for l in Path(args.data).open(encoding="utf-8") if l.strip()]
    tracks = set(args.tracks)
    out = Path(args.out)
    n = 0
    with out.open("w", encoding="utf-8", newline="\n") as f:
        f.write(HEADER + "\n")
        for r in rows:
            tk = r["track"]
            if not any(tk.startswith(t) for t in tracks):
                continue
            target = r["target"]
            gold = target[0] if isinstance(target, list) else target
            cols = [
                r["id"],
                tk,
                r.get("category", ""),
                str(gold).replace("\t", " ").replace("\n", " "),
                "",  # zrm：本评测只有全拼
                str(r.get("input", "")).replace("\t", " ").replace("\n", " ").replace("\r", " "),
                str(r.get("context", "") or "").replace("\t", " ").replace("\n", " "),
            ]
            f.write("\t".join(cols) + "\n")
            n += 1
    print(f"wrote {n} cases -> {out}")


def cmd_to_preds(args):
    preds = {}
    for line in Path(args.tsv).open(encoding="utf-8"):
        line = line.rstrip("\n")
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        preds[parts[0]] = parts[1]
    with Path(args.out).open("w", encoding="utf-8", newline="\n") as f:
        for k, v in preds.items():
            f.write(json.dumps({"id": k, "pred": v}, ensure_ascii=False) + "\n")
    print(f"wrote {len(preds)} preds -> {args.out}")


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)

    p1 = sub.add_parser("to-tsv")
    p1.add_argument("data")
    p1.add_argument("out")
    p1.add_argument("--tracks", nargs="+", default=["A", "B", "C", "D"])
    p1.set_defaults(func=cmd_to_tsv)

    p2 = sub.add_parser("to-preds")
    p2.add_argument("tsv")
    p2.add_argument("out")
    p2.set_defaults(func=cmd_to_preds)

    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    sys.exit(main())