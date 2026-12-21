#!/usr/bin/env python3
"""Summarize repeated dynamic batching request measurements into Markdown."""

from __future__ import annotations

import argparse
import csv
import statistics
from collections import defaultdict
from pathlib import Path


FIELDS = (
    ("throughput_rps", "Throughput (req/s)", 1),
    ("p50_request_ms", "p50 (ms)", 1),
    ("p99_request_ms", "p99 (ms)", 1),
    ("mean_batch_size", "Mean batch", 2),
    ("dropped_requests", "Dropped (requests/run)", 0),
)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--csv", required=True, type=Path)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    out = args.out or args.csv.with_name("summary.md")

    groups: dict[tuple[int, float], list[dict[str, str]]] = defaultdict(list)
    with args.csv.open(newline="", encoding="utf-8-sig") as handle:
        for row in csv.DictReader(handle):
            groups[(int(row["max_batch"]), float(row["request_rate_rps"]))].append(row)
    if not groups:
        parser.error(f"No measurements found in {args.csv}")

    lines = [
        "# Dynamic batching summary",
        "",
        f"Source: `{args.csv.name}`. Values are arithmetic means across recorded runs.",
        "",
        "| Offered load (req/s) | max batch | Runs | "
        + " | ".join(label for _, label, _ in FIELDS)
        + " |",
        "|---:|---:|---:|" + "---:|" * len(FIELDS),
    ]
    for (max_batch, rate), rows in sorted(groups.items(), key=lambda item: (item[0][1], item[0][0])):
        values = []
        for key, _, digits in FIELDS:
            mean = statistics.mean(float(row[key]) for row in rows)
            values.append(f"{mean:.{digits}f}")
        lines.append(f"| {rate:g} | {max_batch} | {len(rows)} | " + " | ".join(values) + " |")

    lines.extend([
        "",
        "Dropped requests are load-generator requests that were scheduled but not submitted "
        "because the configured concurrency limit was reached; they are not server HTTP errors.",
        "Latency percentiles include completed requests only. Interpret heavily dropped runs "
        "as overloaded measurements, not as a fully delivered offered load.",
        "",
    ])
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"Summary: {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
