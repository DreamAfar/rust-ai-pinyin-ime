#!/usr/bin/env python3
"""把仓库内 `context\\ttarget\\tpinyin` 三列评测用例合并转换成 rust-replay 可读的 7 列格式。

用法:
    python tools/lexicon/cases_to_nova_eval.py <data/eval 目录> <out.tsv>

输出列: id, split, domain, sentence, zrm, pinyin, context（split 记录来源用例文件名，便于分组统计）。
"""
import os
import sys


def main():
    src_dir, out = sys.argv[1], sys.argv[2]
    rows = []
    for name in sorted(os.listdir(src_dir)):
        if not name.endswith(".tsv"):
            continue
        path = os.path.join(src_dir, name)
        with open(path, "r", encoding="utf-8") as f:
            lines = [l.rstrip("\n") for l in f if l.strip() and not l.startswith("#")]
        if not lines:
            continue
        cols = lines[0].split("\t")
        if len(cols) == 7 and cols[0] == "id":
            # 已经是 nova-eval 格式（mixed_bench）
            for i, line in enumerate(lines[1:]):
                c = line.split("\t")
                if len(c) < 7:
                    continue
                rows.append((f"{name[:-4]}_{c[0]}", name[:-4], c[2], c[3], c[4], c[5], c[6]))
            continue
        if len(cols) != 3:
            print(f"skip {name}: {len(cols)} cols")
            continue
        for i, line in enumerate(lines):
            c = line.split("\t")
            if len(c) < 3:
                continue
            ctx, target, py = c[0], c[1], c[2]
            rows.append((f"{name[:-4]}_{i + 1}", name[:-4], "targeted", target, "", py, ctx))
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        f.write("id\tsplit\tdomain\tsentence\tzrm\tpinyin\tcontext\n")
        for r in rows:
            f.write("\t".join(r) + "\n")
    print(f"wrote {len(rows)} rows -> {out}")


if __name__ == "__main__":
    raise SystemExit(main())
