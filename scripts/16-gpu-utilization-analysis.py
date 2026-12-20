#!/usr/bin/env python3
"""Summarize whole-GPU nvidia-smi samples during benchmark measurement windows.

Run from any directory:
  python scripts/16-gpu-utilization-analysis.py
  python scripts/16-gpu-utilization-analysis.py --timezone Asia/Taipei

The input is results/raw/<run>/gpu-samples.csv plus pod-*.log. Samples are
restricted to the common interval where all benchmark Pods were measuring.
This is whole-device kernel-active time, not SM occupancy or per-Pod utilization.
"""

from __future__ import annotations

import argparse
import csv
import math
import re
import statistics
from collections import defaultdict
from datetime import datetime
from pathlib import Path
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError


ROOT = Path(__file__).resolve().parents[1]
RUN_RE = re.compile(
    r"^\d{8}-\d{6}-(?P<mode>exclusive|time-slicing|mps-r2|mps)-"
    r"(?P<workload>resnet18-infer|resnet18-train|hog)"
    r"(?:-b(?P<batch>\d+))?-n(?P<n>\d+)(?P<hog>-hog)?$"
)
DEFAULT_TZ = "Asia/Taipei"


def percentile(values: list[float], q: float) -> float:
    if not values:
        return math.nan
    if len(values) == 1:
        return values[0]
    ordered = sorted(values)
    pos = (len(ordered) - 1) * q / 100.0
    lo, hi = math.floor(pos), math.ceil(pos)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (pos - lo)


def parse_result_log(path: Path) -> dict[str, str] | None:
    """Read the last RESULT_HEADER/RESULT_CSV pair from one Pod log."""
    header: list[str] | None = None
    row: list[str] | None = None
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return None
    for line in lines:
        if line.startswith("RESULT_HEADER,"):
            header = next(csv.reader([line[len("RESULT_HEADER,") :]]))
        elif line.startswith("RESULT_CSV,"):
            row = next(csv.reader([line[len("RESULT_CSV,") :]]))
    if not header or not row or len(header) != len(row):
        return None
    return dict(zip(header, row))


def parse_device_log(path: Path) -> str:
    try:
        lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return "unknown"
    for line in lines:
        if line.startswith("# torch ") and ", workload=" in line:
            return line.split(", workload=", 1)[0].rsplit(", ", 1)[-1].strip()
    return "unknown"


def parse_iso(value: str) -> datetime:
    return datetime.fromisoformat(value.strip().replace("Z", "+00:00"))


def sample_rows(path: Path) -> tuple[list[str], list[dict[str, str]]]:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle, skipinitialspace=True)
        rows = list(reader)
        headers = [h.strip() for h in (reader.fieldnames or [])]
    normalized = [{(k or "").strip(): (v or "").strip() for k, v in r.items()} for r in rows]
    return headers, normalized


def number(row: dict[str, str], key: str) -> float | None:
    value = row.get(key, "").strip()
    if not value or value.upper() in {"N/A", "NA", "NOT SUPPORTED", "QUERY_ERROR"}:
        return None
    value = value.replace("%", "").replace("W", "").replace("MiB", "").strip()
    try:
        return float(value)
    except ValueError:
        return None


def load_throughput(path: Path) -> dict[tuple[str, int, str, int, int, str], dict[str, str]]:
    if not path.exists():
        return {}
    data: dict[tuple[str, int, str, int, int, str], dict[str, str]] = {}
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        for row in csv.DictReader(handle):
            try:
                key = (
                    row["mechanism"], int(row["n_workloads"]), row["workload"],
                    int(row["batch_size"]), int(row["hog"]), row.get("precision", "fp32"),
                )
                data[key] = row
            except (KeyError, ValueError):
                continue
    return data


def load_reference_runs(paths: list[Path]) -> set[tuple[str, int, str, int, int, int, str, str, str]]:
    """Load authoritative benchmark Pod rows so pilot/diagnostic runs stay out."""
    accepted: set[tuple[str, int, str, int, int, int, str, str, str]] = set()
    for path in paths:
        if not path.exists():
            raise FileNotFoundError(f"Reference benchmark CSV not found: {path}")
        with path.open("r", encoding="utf-8-sig", newline="") as handle:
            for row in csv.DictReader(handle):
                try:
                    accepted.add((
                        row["mechanism"], int(row["n_workloads"]), row["workload"],
                        int(row["batch_size"]), int(row.get("hog", "0") or 0),
                        int(row["pod_index"]),
                        row["started_at"].strip(), row["finished_at"].strip(),
                        row.get("late_start", "0").strip() or "0",
                    ))
                except (KeyError, ValueError):
                    continue
    return accepted


def write_csv(path: Path, rows: list[dict[str, object]], fields: list[str]) -> None:
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(rows)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--raw-dir", type=Path, default=ROOT / "results" / "raw",
                        help="directory containing per-run raw benchmark folders")
    parser.add_argument("--summary", type=Path, default=ROOT / "results" / "summary-4080s.csv",
                        help="optional benchmark throughput summary CSV to join")
    parser.add_argument("--reference-csv", nargs="*", type=Path,
                        default=[ROOT / "results" / "bench-4080s-20261217.csv",
                                 ROOT / "results" / "supp-4080s-20261218.csv"],
                        help="authoritative benchmark CSVs used to exclude pilots and diagnostics; pass no paths to disable")
    parser.add_argument("--timezone", default=DEFAULT_TZ,
                        help="timezone used by nvidia-smi sample timestamps (default: Asia/Taipei)")
    parser.add_argument("--device", help="only include runs whose Pod logs contain this GPU name")
    parser.add_argument("--include-ebpf", action="store_true",
                        help="include runs with an ebpf/ directory; these have tracing overhead")
    parser.add_argument("--idle-threshold", type=float, default=50.0,
                        help="report fraction of samples below this GPU busy-time percent")
    parser.add_argument("--out-dir", type=Path,
                        help="output directory (default: results/gpu-utilization-<timestamp>)")
    args = parser.parse_args()
    try:
        sample_tz = ZoneInfo(args.timezone)
    except ZoneInfoNotFoundError:
        parser.error(f"Unknown timezone: {args.timezone}")

    if not args.raw_dir.exists():
        parser.error(f"Raw result directory does not exist: {args.raw_dir}")

    stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir = args.out_dir or ROOT / "results" / f"gpu-utilization-{stamp}"
    out_dir.mkdir(parents=True, exist_ok=False)
    throughput = load_throughput(args.summary)
    reference_runs = load_reference_runs(args.reference_csv)
    per_run: list[dict[str, object]] = []
    skipped: list[tuple[str, str]] = []

    for gpu_csv in sorted(args.raw_dir.glob("*/gpu-samples.csv")):
        run_dir = gpu_csv.parent
        match = RUN_RE.match(run_dir.name)
        if not match:
            continue
        mode = match.group("mode")
        workload = match.group("workload")
        batch_text = match.group("batch")
        batch = int(batch_text) if batch_text else 0
        n_pods = int(match.group("n"))
        hog = int(bool(match.group("hog")))
        if (run_dir / "ebpf").exists() and not args.include_ebpf:
            skipped.append((run_dir.name, "eBPF-instrumented run excluded by default"))
            continue

        pod_records: list[dict[str, str]] = []
        devices: list[str] = []
        for pod_log in sorted(run_dir.glob("pod-*.log")):
            record = parse_result_log(pod_log)
            if record:
                pod_records.append(record)
                devices.append(parse_device_log(pod_log))
        if len(pod_records) != n_pods:
            skipped.append((run_dir.name, f"expected {n_pods} Pod result logs, found {len(pod_records)}"))
            continue
        device = devices[0] if devices else "unknown"
        if any(name != device for name in devices):
            skipped.append((run_dir.name, "Pod logs report different GPU models"))
            continue
        if args.device and args.device.casefold() not in device.casefold():
            continue
        if reference_runs:
            signatures = set()
            for record in pod_records:
                try:
                    signatures.add((
                        record["mechanism"], int(record["n_workloads"]), record["workload"],
                        int(record["batch_size"]), int(record.get("hog", "0") or 0),
                        int(record["pod_index"]),
                        record["started_at"].strip(), record["finished_at"].strip(),
                        record.get("late_start", "0").strip() or "0",
                    ))
                except (KeyError, ValueError):
                    signatures.add(())
            if len(signatures) != len(pod_records) or not signatures.issubset(reference_runs):
                skipped.append((run_dir.name, "not present in the selected authoritative benchmark CSVs"))
                continue
        if not batch_text:
            try:
                batch = int(pod_records[0].get("batch_size", "0"))
            except ValueError:
                batch = 0
        if any(record.get("late_start", "1") != "0" for record in pod_records):
            skipped.append((run_dir.name, "late_start=1 or missing"))
            continue
        try:
            # Restrict to the interval in which all Pods were in their measured phase.
            start = max(parse_iso(row["started_at"]) for row in pod_records)
            end = min(parse_iso(row["finished_at"]) for row in pod_records)
        except (KeyError, ValueError):
            skipped.append((run_dir.name, "missing or invalid measurement timestamps"))
            continue
        if end <= start:
            skipped.append((run_dir.name, "Pod measurement intervals do not overlap"))
            continue

        try:
            headers, samples = sample_rows(gpu_csv)
        except (OSError, csv.Error) as exc:
            skipped.append((run_dir.name, f"could not read GPU CSV: {exc}"))
            continue
        if "timestamp" not in headers or "utilization.gpu [%]" not in headers:
            skipped.append((run_dir.name, "GPU CSV lacks timestamp/utilization.gpu [%] columns"))
            continue

        util: list[float] = []
        memory: list[float] = []
        power: list[float] = []
        for sample in samples:
            try:
                at = datetime.strptime(sample["timestamp"], "%Y/%m/%d %H:%M:%S.%f").replace(tzinfo=sample_tz)
            except (KeyError, ValueError):
                continue
            if not (start.astimezone(sample_tz) <= at <= end.astimezone(sample_tz)):
                continue
            value = number(sample, "utilization.gpu [%]")
            if value is not None:
                util.append(value)
            for key, dest in (("memory.used [MiB]", memory), ("power.draw [W]", power)):
                value = number(sample, key)
                if value is not None:
                    dest.append(value)
        if not util:
            skipped.append((run_dir.name, "no valid GPU samples inside common measurement window"))
            continue

        precisions = {record.get("precision", "fp32").strip() or "fp32" for record in pod_records}
        if len(precisions) != 1:
            skipped.append((run_dir.name, "Pods used mixed precision settings"))
            continue
        precision = precisions.pop()
        key = (mode, n_pods, workload, batch, hog, precision)
        # The checked-in throughput summary is for RTX 4080 SUPER only.
        bench = throughput.get(key, {}) if "RTX 4080 SUPER" in device else {}
        per_run.append({
            "run": run_dir.name,
            "device": device,
            "mode": mode,
            "n_pods": n_pods,
            "workload": workload,
            "batch_size": batch,
            "precision": precision,
            "hog": hog,
            "window_start_utc": start.isoformat(),
            "window_end_utc": end.isoformat(),
            "sample_count": len(util),
            "gpu_util_mean_pct": statistics.mean(util),
            "gpu_util_median_pct": statistics.median(util),
            "gpu_util_p95_pct": percentile(util, 95),
            "gpu_util_max_pct": max(util),
            "samples_below_threshold_pct": 100 * sum(v < args.idle_threshold for v in util) / len(util),
            "memory_used_mean_mib": statistics.mean(memory) if memory else "",
            "power_draw_mean_w": statistics.mean(power) if power else "",
            "throughput_mean_images_s": bench.get("total_throughput_mean", ""),
            "throughput_sd_images_s": bench.get("total_throughput_sd", ""),
            "vs_exclusive_pct": bench.get("vs_exclusive_pct", ""),
        })

    if not per_run:
        out_dir.rmdir()
        parser.error("No valid benchmark windows found. Check run logs, time zone, and raw-dir.")

    per_run_fields = list(per_run[0].keys())
    write_csv(out_dir / "per-run.csv", per_run, per_run_fields)

    grouped: dict[tuple[str, str, int, str, int, str, int], list[dict[str, object]]] = defaultdict(list)
    for row in per_run:
        grouped[(str(row["device"]), str(row["mode"]), int(row["n_pods"]), str(row["workload"]),
                 int(row["batch_size"]), str(row["precision"]), int(row["hog"]))].append(row)
    summary_rows: list[dict[str, object]] = []
    for key, runs in sorted(grouped.items()):
        device, mode, n_pods, workload, batch, precision, hog = key
        means = [float(row["gpu_util_mean_pct"]) for row in runs]
        lows = [float(row["samples_below_threshold_pct"]) for row in runs]
        medians = [float(row["gpu_util_median_pct"]) for row in runs]
        p95s = [float(row["gpu_util_p95_pct"]) for row in runs]
        # The checked-in throughput summary is for RTX 4080 SUPER only.
        bench = throughput.get((mode, n_pods, workload, batch, hog, precision), {}) if "RTX 4080 SUPER" in device else {}
        summary_rows.append({
            "device": device,
            "mode": mode,
            "n_pods": n_pods,
            "workload": workload,
            "batch_size": batch,
            "precision": precision,
            "hog": hog,
            "valid_repeats": len(runs),
            "gpu_util_mean_pct": statistics.mean(means),
            "gpu_util_between_run_sd_pct": statistics.stdev(means) if len(means) > 1 else "",
            "run_mean_min_pct": min(means),
            "run_mean_max_pct": max(means),
            "gpu_util_median_mean_pct": statistics.mean(medians),
            "gpu_util_p95_mean_pct": statistics.mean(p95s),
            "samples_below_threshold_mean_pct": statistics.mean(lows),
            "threshold_pct": args.idle_threshold,
            "avg_samples_per_run": statistics.mean(int(row["sample_count"]) for row in runs),
            "throughput_mean_images_s": bench.get("total_throughput_mean", ""),
            "throughput_sd_images_s": bench.get("total_throughput_sd", ""),
            "vs_exclusive_pct": bench.get("vs_exclusive_pct", ""),
        })
    summary_fields = list(summary_rows[0].keys())
    write_csv(out_dir / "summary.csv", summary_rows, summary_fields)

    key_rows = [
        row for row in summary_rows
        if row["workload"] == "resnet18-infer" and row["batch_size"] in (1, 2, 4, 8, 16, 32)
        and row["hog"] == 0 and (
            (row["mode"] == "exclusive" and row["n_pods"] == 1)
            or (row["mode"] == "time-slicing" and row["n_pods"] in (1, 2, 4))
            or (row["mode"] == "mps" and row["n_pods"] in (1, 2, 4))
            or (row["mode"] == "mps-r2" and row["n_pods"] == 2)
        )
    ]
    lines = [
        "# GPU utilization sample analysis",
        "",
        f"- Source: `{args.raw_dir}`",
        f"- Reference benchmark CSVs: {', '.join(str(path) for path in args.reference_csv) if args.reference_csv else 'none (all matching raw runs included)' }",
        f"- Valid runs: {len(per_run)}; skipped runs: {len(skipped)}",
        f"- Low-sample threshold: GPU utilization below {args.idle_threshold:g}%",
        "- Window: intersection of the Pods' `started_at`–`finished_at` intervals; samples outside that interval are excluded.",
        "- Interpretation: NVIDIA `utilization.gpu` is the share of the sample period during which one or more kernels ran. It is not SM occupancy, compute capacity utilization, or per-Pod utilization.",
        "- NVIDIA definition: https://docs.nvidia.com/deploy/nvidia-smi/",
        "",
        "## Selected inference scenarios",
        "",
        "| GPU | Mode | Pods | Batch | Precision | Runs | GPU busy-time mean ± between-run SD | Run-mean range | Below-threshold samples | Throughput mean | vs exclusive |",
        "|---|---|---:|---:|---|---:|---:|---:|---:|---:|---:|",
    ]
    for row in key_rows:
        sd = row["gpu_util_between_run_sd_pct"]
        sd_text = f"{float(sd):.1f}" if sd != "" else "n/a"
        throughput_text = f"{float(row['throughput_mean_images_s']):.1f}" if row["throughput_mean_images_s"] != "" else "n/a"
        vs_text = f"{float(row['vs_exclusive_pct']):+.1f}%" if row["vs_exclusive_pct"] != "" else "n/a"
        lines.append(
            f"| {row['device']} | {row['mode']} | {row['n_pods']} | {row['batch_size']} | {row['precision']} | {row['valid_repeats']} | "
            f"{float(row['gpu_util_mean_pct']):.1f}% ± {sd_text} pp | "
            f"{float(row['run_mean_min_pct']):.1f}–{float(row['run_mean_max_pct']):.1f}% | "
            f"{float(row['samples_below_threshold_mean_pct']):.1f}% | {throughput_text} images/s | {vs_text} |"
        )
    lines.extend([
        "",
        "## Notes",
        "",
        "- A higher GPU busy-time percentage means kernels were active during more sample intervals; it does not show how many SMs were active. An MPS client limited to 25% active threads can still show high GPU busy time.",
        "- Compare utilization with throughput and latency. High busy time with flat throughput can indicate that kernels are active more continuously without increasing completed work proportionally.",
        "- Whole-device samples cannot identify which Pod used the GPU. Per-Pod utilization and kernel overlap require separate instrumentation/profiling.",
    ])
    if skipped:
        lines.extend(["", f"## Skipped runs ({len(skipped)})", ""])
        lines.extend(f"- `{name}`: {reason}" for name, reason in skipped)
    (out_dir / "analysis.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"Valid runs: {len(per_run)}; skipped: {len(skipped)}")
    print(f"Per-run data: {out_dir / 'per-run.csv'}")
    print(f"Grouped summary: {out_dir / 'summary.csv'}")
    print(f"Interpretation report: {out_dir / 'analysis.md'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
