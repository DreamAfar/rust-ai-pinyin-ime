"""对比两套核心（Windows / iOS）在同一份词库、同一批语料上的候选差异。

用途：核心统一期间判断「合并后哪些输入的结果会变」，以及回归时确认两端行为收敛。

用法：
    # 1. 各跑一遍（两端都要能跑同一个 dump_candidates 例子）
    cargo run -q --release -p ime-core --example dump_candidates -- \\
        data/eval/diff/A_quanpin.tsv --lexicon <词库.bin> > /tmp/win_A.tsv
    cargo run -q --release -p ime-core --example dump_candidates -- \\
        data/eval/diff/A_quanpin.tsv --lexicon <词库.bin> --shuangpin xiaohe > /tmp/ios_B.tsv

    # 2. 比
    python tools/eval/diff_cores.py /tmp/win_A.tsv /tmp/ios_A.tsv
"""

import io
import sys


def load(path):
    """读 dump_candidates 的输出：input \\t context \\t top1 \\t top5 \\t 候选数"""
    rows = {}
    for line in io.open(path, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) >= 4:
            rows[(parts[0], parts[1])] = parts[3].split("|") if parts[3] else []
    return rows


def is_ascii(text):
    return all(ord(ch) < 128 for ch in text)


def classify(left, right):
    """给一条差异归类，便于按性质批量裁决"""
    if not left or not right:
        return "有一侧空候选"
    if left[:1] == right[:1]:
        return "首选项相同"
    if set(left) == set(right):
        return "仅顺序不同"
    extra_left = [x for x in left if is_ascii(x) and x not in right]
    extra_right = [x for x in right if is_ascii(x) and x not in left]
    if extra_right and not extra_left:
        return "右侧多了原样 ASCII 候选"
    if extra_left and not extra_right:
        return "左侧多了原样 ASCII 候选"
    return "中文结果不同"


def main():
    if len(sys.argv) != 3:
        raise SystemExit("用法: diff_cores.py <左.tsv> <右.tsv>")
    left = load(sys.argv[1])
    right = load(sys.argv[2])
    common = sorted(set(left) & set(right))

    stats = {}
    diffs = []
    for key in common:
        tag = classify(left[key], right[key])
        stats[tag] = stats.get(tag, 0) + 1
        if tag != "首选项相同":
            diffs.append((tag, key, left[key], right[key]))

    total = len(common)
    same = stats.get("首选项相同", 0)
    print(f"共 {total} 条，首选项一致 {same} ({100 * same / max(1, total):.1f}%)")
    for tag, count in sorted(stats.items(), key=lambda kv: -kv[1]):
        print(f"  {tag}: {count}")

    print()
    for tag, key, l, r in diffs:
        print(f"[{tag}] {key[0]}  ctx={key[1][:14]!r}")
        print(f"   左: {'|'.join(l[:5])}")
        print(f"   右: {'|'.join(r[:5])}")


if __name__ == "__main__":
    main()
