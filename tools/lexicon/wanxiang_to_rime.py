#!/usr/bin/env python3
"""把万象拼音（rime-wanxiang-base）的词表转成无调 Rime 词表，供 MultiSourceBuilder 使用。

用法:
    python tools/lexicon/wanxiang_to_rime.py <wanxiang_base_dir> <out_dir> [--tables zi,jichu,...]

万象词表的拼音列带声调（如 `ā bà`、`lǜ`），而本仓库 `normalize_pinyin_code` 只处理数字声调。
这里把声调符号去掉、ü/ǖǘǚǜ 统一成 `v`，权重列（第 3 列）原样保留。
"""
import argparse
import os
import sys
import unicodedata

# 声调元音 -> 无调字母（ü 系列直接映射为 v，和 normalize_pinyin_code 的 ü -> v 对齐）
TONE_MAP = {
    "ā": "a", "á": "a", "ǎ": "a", "à": "a",
    "ē": "e", "é": "e", "ě": "e", "è": "e",
    "ī": "i", "í": "i", "ǐ": "i", "ì": "i",
    "ō": "o", "ó": "o", "ǒ": "o", "ò": "o",
    "ū": "u", "ú": "u", "ǔ": "u", "ù": "u",
    "ǖ": "v", "ǘ": "v", "ǚ": "v", "ǜ": "v",
    "ü": "v",
    "ń": "n", "ň": "n", "ǹ": "n", "ḿ": "m", "m̀": "m",
    "ńg": "ng",
}

DEFAULT_TABLES = ["zi", "jichu", "cuoyin", "duoyin", "diming", "mingren", "yiren"]


def strip_tones(raw: str) -> str:
    out = []
    for ch in raw:
        if ch in TONE_MAP:
            out.append(TONE_MAP[ch])
            continue
        # 兜底：任何组合变音符（NFD 分解）直接丢弃，基字母保留
        decomposed = unicodedata.normalize("NFD", ch)
        base = "".join(c for c in decomposed if unicodedata.category(c) != "Mn")
        if base != ch:
            out.append(base)
        else:
            out.append(ch)
    return "".join(out).lower()


def convert_table(src: str, dst: str) -> tuple[int, int]:
    kept = skipped = 0
    with open(src, "r", encoding="utf-8") as fin, open(dst, "w", encoding="utf-8", newline="\n") as fout:
        fout.write("# converted from wanxiang dictionary (toneless pinyin)\n---\n...\n")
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
            parts = s.split("\t")
            if len(parts) < 2:
                skipped += 1
                continue
            text = parts[0].strip()
            py = strip_tones(parts[1].strip())
            weight = parts[2].strip() if len(parts) > 2 else "100"
            # 拼音只允许小写字母和空格/单引号
            tokens = py.replace("'", " ").split()
            if not text or not tokens:
                skipped += 1
                continue
            if any(not t.isalpha() or not t.isascii() for t in tokens):
                skipped += 1
                continue
            try:
                float(weight.rstrip("%"))
            except ValueError:
                weight = "100"
            fout.write(f"{text}\t{' '.join(tokens)}\t{weight}\n")
            kept += 1
    return kept, skipped


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("src_dir")
    ap.add_argument("out_dir")
    ap.add_argument("--tables", default=",".join(DEFAULT_TABLES))
    args = ap.parse_args()

    dicts_dir = os.path.join(args.src_dir, "dicts")
    if not os.path.isdir(dicts_dir):
        print(f"找不到 dicts 目录: {dicts_dir}", file=sys.stderr)
        return 2
    os.makedirs(args.out_dir, exist_ok=True)
    total_kept = total_skipped = 0
    for name in [t.strip() for t in args.tables.split(",") if t.strip()]:
        src = os.path.join(dicts_dir, f"{name}.dict.yaml")
        if not os.path.isfile(src):
            print(f"缺少词表: {src}", file=sys.stderr)
            return 2
        dst = os.path.join(args.out_dir, f"wanxiang_{name}.dict.yaml")
        kept, skipped = convert_table(src, dst)
        total_kept += kept
        total_skipped += skipped
        print(f"  {name}: kept={kept} skipped={skipped}")
    print(f"done: total kept={total_kept} skipped={total_skipped} -> {args.out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
