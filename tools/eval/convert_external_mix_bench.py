#!/usr/bin/env python3
"""Convert an external mixed Chinese-English benchmark JSON into the TSV format
consumed by tools/rust-replay.

Input:  benchmark_corpus_500_v2.json (or 150.json) from
        https://github.com/hawx123123/no-switch-ai-ime (Apache-2.0)
Output: TSV with the 7 replay columns first, followed by source metadata.
"""
from __future__ import annotations

import argparse
import json
from pathlib import Path


def clean(s: object) -> str:
    return str(s or "").replace("\t", " ").replace("\r", " ").replace("\n", " ").strip()


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("input_json", type=Path)
    ap.add_argument("output_tsv", type=Path)
    args = ap.parse_args()

    data = json.loads(args.input_json.read_text(encoding="utf-8"))
    cases = data.get("cases") or data.get("items") or []

    header = [
        "id",
        "track",
        "category",
        "gold",
        "zrm",
        "pinyin",
        "context",
        "source_input",
        "expected_route",
        "difficulty",
        "spacing",
        "test_focus",
    ]
    lines = ["\t".join(header)]
    for c in cases:
        lines.append(
            "\t".join(
                [
                    clean(c.get("id")),
                    "external_mix",
                    clean(c.get("category")),
                    clean(c.get("expected")),
                    "",
                    clean(c.get("input")),
                    clean(c.get("context")),
                    clean(c.get("input")),
                    clean(c.get("expected_route")),
                    clean(c.get("difficulty")),
                    clean(c.get("spacing")),
                    clean(c.get("test_focus")),
                ]
            )
        )
    args.output_tsv.parent.mkdir(parents=True, exist_ok=True)
    args.output_tsv.write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"wrote {len(cases)} cases -> {args.output_tsv}")


if __name__ == "__main__":
    main()
