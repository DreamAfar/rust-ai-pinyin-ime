# -*- coding: utf-8 -*-
"""Standalone zero-dependency scorer for OmniBench-6000 (6,000 cases, 4 tracks).

Usage:
  python score_omnibench.py my_predictions.jsonl [--data omnibench_6000.jsonl]

Prediction file format (UTF-8 JSONL, one JSON object per line):
  {"id": "A_nova_123", "pred": "输出文本"}
  Note: For Track B (`B_hard_rerank`), `pred` should be the chosen candidate string from `candidates`.
"""
import argparse
import json
import re
from collections import defaultdict
from pathlib import Path

_NORM_TABLE = str.maketrans({"她": "他", "它": "他", "地": "的", "得": "的"})
_FW_TABLE = str.maketrans({"，": ",", "。": ".", "；": ";", "！": "!", "？": "?", "：": ":", "（": "(", "）": ")", "“": '"', "”": '"', "‘": "'", "’": "'", "\u3000": " "})
_RE_CJK = r"[\u4e00-\u9fff]"

def nova_norm(s: str) -> str:
    return re.sub(r"\s+", "", s or "").replace("其它", "其他").translate(_NORM_TABLE)

def soft_norm(s: str) -> str:
    if not s: return ""
    s = s.strip().translate(_FW_TABLE)
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"(\d)\s*:\s*(\d)", r"\1:\2", s)
    s = re.sub(r"\s+([,.;!?])", r"\1", s)
    s = re.sub(rf"({_RE_CJK})\s+", r"\1", s)
    s = re.sub(rf"\s+({_RE_CJK})", r"\1", s)
    s = re.sub(rf"([,.;!?:])\s+({_RE_CJK})", r"\1\2", s)
    return re.sub(r"\s+", " ", s).strip()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("preds", help="JSONL file with {id, pred}")
    ap.add_argument("--data", default=str(Path(__file__).resolve().parent / "omnibench_6000.jsonl"))
    args = ap.parse_args()

    rows = [json.loads(l) for l in open(args.data, encoding="utf-8") if l.strip()]
    preds = {}
    for l in open(args.preds, encoding="utf-8"):
        if l.strip():
            obj = json.loads(l)
            preds[obj["id"]] = str(obj.get("pred", ""))

    stats = defaultdict(lambda: [0, 0])  # [hits, total]
    sp_ok = sp_tot = 0
    for r in rows:
        tk = r["track"]
        p = preds.get(r["id"], "")
        stats[tk][1] += 1
        if tk == "A_pure_zh_sentence":
            ok = nova_norm(p) == nova_norm(r["target"])
        elif tk == "B_hard_rerank":
            ok = p.strip() == str(r["target"]).strip()
        else:
            tgts = r.get("accepted_outputs")
            if not tgts:
                t = r["target"]
                tgts = [str(x) for x in t] if isinstance(t, list) else [str(t)]
            ok = any(soft_norm(p) == soft_norm(t) for t in tgts)
            for sp in (r.get("protected_spans") or []):
                sp_tot += 1
                if sp in p:
                    sp_ok += 1
        stats[tk][0] += int(ok)

    tot_h = sum(v[0] for v in stats.values())
    tot_n = sum(v[1] for v in stats.values())
    print(f"=== OmniBench-6000 Score Report (Total={tot_n}) ===")
    for tk in ["A_pure_zh_sentence", "B_hard_rerank", "C_compose_3871", "D_mixed_and_edge"]:
        h, n = stats[tk]
        print(f"  {tk:22s}: {100.0*h/max(1,n):6.2f}% ({h}/{n})")
    if sp_tot:
        print(f"  Protected Spans (D)   : {100.0*sp_ok/sp_tot:6.2f}% ({sp_ok}/{sp_tot})")
    print(f"  ---------------------------------------------")
    print(f"  Micro-6000 Overall    : {100.0*tot_h/max(1,tot_n):6.2f}% ({tot_h}/{tot_n})")

if __name__ == "__main__":
    main()
