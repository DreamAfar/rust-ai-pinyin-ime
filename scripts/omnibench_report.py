#!/usr/bin/env python3
"""OmniBench-6000 分赛道 / 分领域报表（口径与官方 score_omnibench.py 完全一致）。

用法：
  python scripts/omnibench_report.py --data eval_out/omnibench_6000.jsonl \
      --name "规则引擎" eval_out/preds_A_rule_ctx.jsonl \
      --name "规则+上下文" eval_out/preds_A_rule_noctx.jsonl

多个 --name 一起给时输出并排对比表；另外给每个配置算一个「宽松」诊断口径
（去掉所有空白 + 转小写 + 统一全半角标点），用来区分「真的没识别对」和
「只是大小写/空格没对齐」。正式分数只看官方口径那一列。
"""
import argparse
import json
import re
from collections import defaultdict
from pathlib import Path

_NORM_TABLE = str.maketrans({"她": "他", "它": "他", "地": "的", "得": "的"})
_FW_TABLE = str.maketrans({"，": ",", "。": ".", "；": ";", "！": "!", "？": "?", "：": ":",
                           "（": "(", "）": ")", "“": '"', "”": '"', "‘": "'", "’": "'",
                           "\u3000": " "})
_RE_CJK = r"[\u4e00-\u9fff]"
TRACKS = ["A_pure_zh_sentence", "B_hard_rerank", "C_compose_3871", "D_mixed_and_edge"]


def nova_norm(s):
    return re.sub(r"\s+", "", s or "").replace("其它", "其他").translate(_NORM_TABLE)


def soft_norm(s):
    if not s:
        return ""
    s = s.strip().translate(_FW_TABLE)
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"(\d)\s*:\s*(\d)", r"\1:\2", s)
    s = re.sub(r"\s+([,.;!?])", r"\1", s)
    s = re.sub(rf"({_RE_CJK})\s+", r"\1", s)
    s = re.sub(rf"\s+({_RE_CJK})", r"\1", s)
    s = re.sub(rf"([,.;!?:])\s+({_RE_CJK})", r"\1\2", s)
    return re.sub(r"\s+", " ", s).strip()


def loose_norm(s):
    return re.sub(r"\s+", "", (s or "")).lower().translate(_FW_TABLE)


def accepted(row):
    t = row.get("accepted_outputs")
    if t:
        return [str(x) for x in t]
    tgt = row["target"]
    return [str(x) for x in tgt] if isinstance(tgt, list) else [str(tgt)]


def load_preds(path):
    d = {}
    for line in Path(path).open(encoding="utf-8"):
        if line.strip():
            o = json.loads(line)
            d[o["id"]] = str(o.get("pred", ""))
    return d


def score(rows, preds):
    """返回 (整体统计, 按 track, 按 (track,category))。"""
    per_track = defaultdict(lambda: [0, 0, 0])  # hit, loose_hit, n
    per_cat = defaultdict(lambda: [0, 0])
    sp_ok = sp_tot = 0
    for r in rows:
        p = preds.get(r["id"], "")
        tk = r["track"]
        if tk == "A_pure_zh_sentence":
            ok = nova_norm(p) == nova_norm(r["target"])
            loose = ok
        elif tk == "B_hard_rerank":
            ok = p.strip() == str(r["target"]).strip()
            loose = ok
        else:
            tg = accepted(r)
            ok = any(soft_norm(p) == soft_norm(t) for t in tg)
            loose = any(loose_norm(p) == loose_norm(t) for t in tg)
            for sp in (r.get("protected_spans") or []):
                sp_tot += 1
                sp_ok += int(sp in p)
        per_track[tk][0] += int(ok)
        per_track[tk][1] += int(loose)
        per_track[tk][2] += 1
        key = (tk, r.get("category", ""))
        per_cat[key][0] += int(ok)
        per_cat[key][1] += 1
    return per_track, per_cat, (sp_ok, sp_tot)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("runs", nargs="+", help="name=preds.jsonl（或直接给 preds.jsonl）")
    ap.add_argument("--min-cases", type=int, default=20)
    args = ap.parse_args()

    rows = [json.loads(l) for l in Path(args.data).open(encoding="utf-8") if l.strip()]
    names, paths = [], []
    for run in args.runs:
        if "=" in run:
            n, p = run.split("=", 1)
        else:
            n, p = Path(run).stem, run
        names.append(n)
        paths.append(p)
    args.preds = paths

    results = []
    for name, path in zip(names, args.preds):
        preds = load_preds(path)
        missing = sum(1 for r in rows if r["id"] not in preds)
        per_track, per_cat, spans = score(rows, preds)
        results.append((name, per_track, per_cat, spans, missing))

    hdr = f"{'赛道':30s}" + "".join(f"{n:>18s}" for n, *_ in results)
    print(hdr)
    print("-" * len(hdr))
    for tk in TRACKS:
        line = f"{tk:30s}"
        for _, pt, _, _, _ in results:
            h, _, n = pt[tk]
            line += f"{100.0*h/max(1,n):>17.2f}%" if n else f"{'-':>18s}"
        print(line)
    line = f"{'Micro-6000 总均分':30s}"
    for _, pt, _, _, _ in results:
        h = sum(pt[t][0] for t in TRACKS)
        n = sum(pt[t][2] for t in TRACKS)
        line += f"{100.0*h/max(1,n):>17.2f}%"
    print(line)
    if results[0][3][1]:
        line = f"{'D 保护片段保持率':30s}"
        for _, _, _, (ok, tot), _ in results:
            line += f"{100.0*ok/max(1,tot):>16.2f}%"
        print(line)
    for name, _, _, _, missing in results:
        if missing:
            print(f"⚠ {name}: 有 {missing} 题没有预测（按错计）")

    # 宽松口径诊断
    print("\n宽松诊断（去空白+小写，用来看差多少是格式问题）：")
    for name, pt, _, _, _ in results:
        for tk in TRACKS:
            h, loose, n = pt[tk]
            if n and loose != h:
                print(f"  {name} · {tk}: 官方 {100.0*h/n:.2f}% → 宽松 {100.0*loose/n:.2f}%")

    # 分领域
    print(f"\n分领域（只列题数 ≥ {args.min_cases} 的类别，官方口径）：")
    cats = sorted({k for _, _, pc, _, _ in results for k in pc})
    hdr = f"{'赛道 / 领域':44s}" + "".join(f"{n:>16s}" for n, *_ in results) + f"{'题数':>8s}"
    print(hdr)
    for (tk, cat) in cats:
        ns = [pc.get((tk, cat), [0, 0])[1] for _, _, pc, _, _ in results]
        n = max(ns) if ns else 0
        if n < args.min_cases:
            continue
        line = f"{(tk[:1] + ' ' + cat)[:44]:44s}"
        for _, _, pc, _, _ in results:
            h, _n = pc.get((tk, cat), [0, 0])
            line += f"{100.0*h/max(1,n):>15.1f}%" if _n else f"{'-':>16s}"
        print(line + f"{n:>8d}")


if __name__ == "__main__":
    main()