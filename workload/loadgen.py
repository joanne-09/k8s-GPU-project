"""Open-loop HTTP load generator for serve.py; uses only the Python stdlib."""

from __future__ import annotations

import argparse
import csv
import json
import statistics
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path


def percentile(values: list[float], q: float) -> float:
    ordered = sorted(values)
    if len(ordered) == 1:
        return ordered[0]
    pos = (len(ordered) - 1) * q / 100
    lo, hi = int(pos), min(int(pos) + 1, len(ordered) - 1)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (pos - lo)


def send_request(url: str, scheduled_at: float, timeout: float) -> tuple[float, int | None]:
    request = urllib.request.Request(url, data=b"{}", headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            payload = json.loads(response.read())
            elapsed_ms = (time.monotonic() - scheduled_at) * 1000
            return elapsed_ms, int(payload["batch_size"])
    except (urllib.error.URLError, TimeoutError, ValueError, KeyError):
        return (time.monotonic() - scheduled_at) * 1000, None


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--url", default="http://127.0.0.1:18080/infer")
    parser.add_argument("--rate", type=float, required=True, help="scheduled requests per second")
    parser.add_argument("--duration", type=float, default=30)
    parser.add_argument("--concurrency", type=int, default=128)
    parser.add_argument("--timeout", type=float, default=120)
    parser.add_argument("--repeat", type=int, required=True)
    parser.add_argument("--max-batch", type=int, required=True)
    parser.add_argument("--max-wait-ms", type=float, required=True)
    parser.add_argument("--csv", type=Path, required=True)
    args = parser.parse_args()
    if args.rate <= 0 or args.duration <= 0 or args.concurrency <= 0:
        parser.error("rate, duration and concurrency must be positive")

    period = 1 / args.rate
    latencies: list[float] = []
    batch_sizes: list[int] = []
    failed = dropped = 0
    started = time.monotonic()
    futures = []
    pending = set()
    scheduled = 0
    with ThreadPoolExecutor(max_workers=args.concurrency) as executor:
        next_at = started
        while next_at < started + args.duration:
            scheduled += 1
            pending = {future for future in pending if not future.done()}
            if len(pending) >= args.concurrency:
                dropped += 1
            else:
                future = executor.submit(send_request, args.url, next_at, args.timeout)
                pending.add(future)
                futures.append(future)
            next_at += period
            delay = next_at - time.monotonic()
            if delay > 0:
                time.sleep(delay)
        for future in as_completed(futures):
            latency, batch_size = future.result()
            if batch_size is None:
                failed += 1
            else:
                latencies.append(latency)
                batch_sizes.append(batch_size)

    rows = [{
        "repeat": args.repeat,
        "max_batch": args.max_batch,
        "max_wait_ms": args.max_wait_ms,
        "request_rate_rps": args.rate,
        "duration_s": args.duration,
        "scheduled_requests": scheduled,
        "submitted_requests": len(futures),
        "completed_requests": len(latencies),
        "failed_requests": failed,
        "dropped_requests": dropped,
        "throughput_rps": len(latencies) / args.duration,
        "p50_request_ms": percentile(latencies, 50) if latencies else "",
        "p99_request_ms": percentile(latencies, 99) if latencies else "",
        "mean_batch_size": statistics.mean(batch_sizes) if batch_sizes else "",
    }]
    args.csv.parent.mkdir(parents=True, exist_ok=True)
    new_file = not args.csv.exists() or args.csv.stat().st_size == 0
    with args.csv.open("a", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0]))
        if new_file:
            writer.writeheader()
        writer.writerows(rows)
    print(json.dumps(rows[0], indent=2))
    return 0 if latencies else 1


if __name__ == "__main__":
    raise SystemExit(main())
