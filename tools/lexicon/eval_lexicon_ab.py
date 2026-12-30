#!/usr/bin/env python3
"""词库 A/B 评测驱动：把星语 nova-eval 数据集分片并行跑 rust-replay，比较两份词库的首选准确率。

用法:
    python tools/lexicon/eval_lexicon_ab.py --lexicon <bin> --out <result.tsv> \
        [--dataset <nova-eval.tsv>] [--mode pinyin|zrm|xiaohe] [--ai off] [--ctx noctx|ctx] \
        [--limit 0] [--shards 8] [--replay <rust-replay.exe>]

输出 result.tsv 为 `id\t首选文本`，可再用 `--diff <baseline.tsv>` 对比。
"""
import argparse
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def load_dataset(path, limit):
    rows = []
    with open(path, "r", encoding="utf-8") as f:
        header = f.readline()
        for line in f:
            cols = line.rstrip("\n").split("\t")
            if len(cols) < 7:
                continue
            rows.append(line)
            if limit and len(rows) >= limit:
                break
    return header, rows


def run_shard(args, shard_path, out_path):
    env = os.environ.copy()
    env["BENCH_LEXICON"] = args.lexicon
    cmd = [
        args.replay, shard_path, out_path, args.mode, args.ai, args.ctx, "0",
    ]
    p = subprocess.run(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"replay failed ({p.returncode}): {p.stderr[-500:]}")
    return out_path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lexicon", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--dataset", default="D:/WorkSpace/nova-eval/data/nova-eval.tsv")
    ap.add_argument("--mode", default="pinyin")
    ap.add_argument("--ai", default="off")
    ap.add_argument("--ctx", default="noctx")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--shards", type=int, default=8)
    ap.add_argument("--replay", default=os.path.join(REPO, "tools/rust-replay/target/release/rust-replay.exe"))
    args = ap.parse_args()

    header, rows = load_dataset(args.dataset, args.limit)
    n = len(rows)
    shards = max(1, min(args.shards, n))
    tmpdir = tempfile.mkdtemp(prefix="lexab_")
    shard_files = []
    for s in range(shards):
        part = rows[s::shards]
        sp = os.path.join(tmpdir, f"in_{s}.tsv")
        with open(sp, "w", encoding="utf-8") as f:
            f.write(header)
            f.writelines(part)
        shard_files.append((sp, os.path.join(tmpdir, f"out_{s}.tsv")))

    print(f"dataset={args.dataset} n={n} shards={shards} mode={args.mode} ai={args.ai} ctx={args.ctx}", flush=True)
    print(f"lexicon={args.lexicon}", flush=True)
    with ThreadPoolExecutor(max_workers=shards) as ex:
        list(ex.map(lambda pair: run_shard(args, pair[0], pair[1]), shard_files))

    results = {}
    for _, op in shard_files:
        with open(op, "r", encoding="utf-8") as f:
            for line in f:
                cols = line.rstrip("\n").split("\t")
                if len(cols) >= 2:
                    results[cols[0]] = cols[1]
    with open(args.out, "w", encoding="utf-8", newline="\n") as f:
        for line in rows:
            cid = line.split("\t", 1)[0]
            f.write(f"{cid}\t{results.get(cid, '')}\n")
    print(f"merged {len(results)} results -> {args.out}", flush=True)


if __name__ == "__main__":
    raise SystemExit(main())
