#!/usr/bin/env python3
"""Score tools/rust-replay output against an external mixed-input benchmark JSON.

Uses the same soft normalization as the source repository's common/norm_eval.py:
fullwidth punctuation -> ASCII, whitespace around CJK cleaned, case preserved.
"""
from __future__ import annotations

import argparse
import json
import re
from collections import Counter, defaultdict
from pathlib import Path

_FULLWIDTH_MAP = str.maketrans(
    {
        "，": ",",
        "。": ".",
        "；": ";",
        "！": "!",
        "？": "?",
        "：": ":",
        "（": "(",
        "）": ")",
        "“": '"',
        "”": '"',
        "‘": "'",
        "’": "'",
        "\u3000": " ",
    }
)
_RE_CJK = r"[\u4e00-\u9fff]"


def soft_norm(text: str) -> str:
    if not text:
        return ""
    s = text.strip().translate(_FULLWIDTH_MAP)
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"(\d)\s*:\s*(\d)", r"\1:\2", s)
    s = re.sub(r"\s+([,.;!?])", r"\1", s)
    s = re.sub(rf"({_RE_CJK})\s+", r"\1", s)
    s = re.sub(rf"\s+({_RE_CJK})", r"\1", s)
    s = re.sub(rf"([,.;!?:])\s+({_RE_CJK})", r"\1\2", s)
    return re.sub(r"\s+", " ", s).strip()


def compact(text: str) -> str:
    return re.sub(r"\s+", "", soft_norm(text)).lower()


def load_results(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#lat\t"):
            continue
        parts = line.split("\t", 1)
        if len(parts) == 2:
            out[parts[0]] = parts[1]
    return out


def pct(n: int, d: int) -> str:
    return f"{100.0 * n / d:.2f}%" if d else "-"


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("corpus_json", type=Path)
    ap.add_argument("result_tsv", type=Path)
    ap.add_argument("--json-out", type=Path)
    ap.add_argument("--wrong-out", type=Path)
    args = ap.parse_args()

    cases = json.loads(args.corpus_json.read_text(encoding="utf-8"))["cases"]
    results = load_results(args.result_tsv)
    records = []
    for c in cases:
        cid = c["id"]
        pred = results.get(cid, "")
        gold = c["expected"]
        rec = {
            "id": cid,
            "category": c["category"],
            "expected_route": c.get("expected_route", ""),
            "input": c["input"],
            "gold": gold,
            "pred": pred,
            "soft": soft_norm(pred) == soft_norm(gold),
            "nocase": compact(pred) == compact(gold),
        }
        records.append(rec)

    total = len(records)
    soft_ok = sum(r["soft"] for r in records)
    nocase_ok = sum(r["nocase"] for r in records)
    summary = {
        "total": total,
        "soft_em": soft_ok,
        "soft_em_rate": soft_ok / total if total else 0,
        "soft_nocase": nocase_ok,
    }

    by_cat = defaultdict(list)
    by_route = defaultdict(list)
    for r in records:
        by_cat[r["category"]].append(r)
        by_route[r["expected_route"]].append(r)

    print(f"total={total} soft_em={soft_ok} ({pct(soft_ok, total)}) nocase={nocase_ok} ({pct(nocase_ok, total)})")
    print("by category:")
    for cat, rs in sorted(by_cat.items()):
        ok = sum(r["soft"] for r in rs)
        print(f"  {cat}\t{ok}/{len(rs)}\t{pct(ok, len(rs))}")
    print("by expected_route:")
    for route, rs in sorted(by_route.items()):
        ok = sum(r["soft"] for r in rs)
        print(f"  {route}\t{ok}/{len(rs)}\t{pct(ok, len(rs))}")

    if args.json_out:
        payload = {
            "summary": summary,
            "by_category": {
                cat: {
                    "total": len(rs),
                    "soft_em": sum(r["soft"] for r in rs),
                    "rate": sum(r["soft"] for r in rs) / len(rs),
                }
                for cat, rs in sorted(by_cat.items())
            },
            "by_route": {
                route: {
                    "total": len(rs),
                    "soft_em": sum(r["soft"] for r in rs),
                    "rate": sum(r["soft"] for r in rs) / len(rs),
                }
                for route, rs in sorted(by_route.items())
            },
        }
        args.json_out.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
    if args.wrong_out:
        wrong = [r for r in records if not r["soft"]]
        lines = ["id\tcategory\tinput\tgold\tpred"]
        for r in wrong:
            lines.append("\t".join(r[k].replace("\t", " ") for k in ("id", "category", "input", "gold", "pred")))
        args.wrong_out.write_text("\n".join(lines) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
