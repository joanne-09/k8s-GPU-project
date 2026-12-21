#!/usr/bin/env python3
"""Summarize B/C benchmark CSVs and create E's report figures (no GPU needed)."""

import argparse
import csv
import statistics as stats
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.ticker import PercentFormatter


ROOT = Path(__file__).resolve().parents[1]
RESULTS = ROOT / "results"
MODES = ("exclusive", "time-slicing", "mps", "mps-r2")
LABELS = {
    "exclusive": "Exclusive",
    "time-slicing": "Time-slicing",
    "mps": "MPS (r=4)",
    "mps-r2": "MPS (r=2)",
    "baremetal": "Bare metal",
    "docker": "Docker",
}
STYLES = {
    "exclusive": ("#777777", "D", "--"),
    "time-slicing": ("#696969", "s", "--"),
    "mps": ("#161616", "o", "-"),
    "mps-r2": ("#969696", "^", "-."),
}
WORKLOADS = (
    ("resnet18-infer", 1, "Inference, batch 1"),
    ("resnet18-infer", 8, "Inference, batch 8"),
    ("resnet18-infer", 32, "Inference, batch 32"),
    ("resnet18-train", 32, "Training, batch 32"),
)

plt.rcParams.update({
    "font.family": "DejaVu Sans",
    "font.size": 12,
    "axes.spines.right": False,
    "axes.spines.top": False,
    "axes.edgecolor": "#888888",
    "axes.labelcolor": "#333333",
    "axes.titleweight": "bold",
    "grid.color": "#e4e4e4",
    "grid.linewidth": 0.8,
    "axes.axisbelow": True,
    "figure.facecolor": "white",
    "axes.facecolor": "white",
})


def read_csv(path):
    with path.open(encoding="utf-8-sig", newline="") as handle:
        return list(csv.DictReader(handle))


def sample_sd(values):
    return stats.stdev(values) if len(values) > 1 else None


def summarize(paths):
    """09-run-workload.sh appends all N rows in pod_index order per run."""
    samples = defaultdict(list)
    dropped = 0
    for path in paths:
        rows = read_csv(path)
        offset = 0
        while offset < len(rows):
            first = rows[offset]
            n = int(first["n_workloads"])
            run = rows[offset:offset + n]
            offset += n
            mode = first["mechanism"]
            if (
                len(run) != n
                or [int(row["pod_index"]) for row in run] != list(range(1, n + 1))
                or any(row["mechanism"] != mode or int(row["n_workloads"]) != n for row in run)
            ):
                raise ValueError(f"{path}: incomplete or reordered run near CSV row {offset + 1}")
            if any(int(row["late_start"]) for row in run):
                # A partial run would undercount total throughput.
                dropped += 1
                continue
            victims = [row for row in run if row["workload"] != "hog"]
            hog = len(victims) != n
            if not victims:
                continue  # A standalone hog has different throughput units.
            workload = victims[0]["workload"]
            batch = int(victims[0]["batch_size"])
            if any((row["workload"], int(row["batch_size"])) != (workload, batch) for row in victims):
                raise ValueError(f"{path}: mixed victim workloads near CSV row {offset + 1}")

            throughput = [float(row["throughput"]) for row in victims]
            samples[(mode, n, workload, batch, int(hog))].append({
                "total_throughput": sum(throughput),
                "per_pod_throughput": stats.mean(throughput),
                "p50_ms": stats.mean(float(row["p50_ms"]) for row in victims),
                # Match C's summary: the slowest victim's p99 in each run.
                "p99_ms": max(float(row["p99_ms"]) for row in victims),
            })

    summary = {}
    for key, runs in samples.items():
        result = {"repeats": len(runs)}
        for metric in runs[0]:
            values = [run[metric] for run in runs]
            result[metric + "_mean"] = stats.mean(values)
            result[metric + "_sd"] = sample_sd(values)
        summary[key] = result
    print(f"{sum(row['repeats'] for row in summary.values())} valid runs, "
          f"{len(summary)} scenarios, {dropped} late-start runs excluded")
    return summary


def write_summary(summary, path):
    keys = ["mechanism", "n_workloads", "workload", "batch_size", "hog"]
    with path.open("w", encoding="utf-8", newline="") as handle:
        writer = csv.writer(handle)
        fields = list(next(iter(summary.values())))
        writer.writerow(keys + fields)
        for key, row in sorted(summary.items()):
            writer.writerow([*key, *(row[field] for field in fields)])


def save(fig, out, name):
    fig.savefig(out / (name + ".png"), dpi=160, bbox_inches="tight", pad_inches=0.12)
    plt.close(fig)


def build_baseline(summary, out):
    fig, ax = plt.subplots(figsize=(9.5, 3.4))
    modes = ("baremetal", "docker", "exclusive")
    width = 0.22
    for i, (mode, color) in enumerate(zip(modes, ("#c7c7c7", "#888888", "#242424"))):
        xs, ys, errors = [], [], []
        for j, (workload, batch, _) in enumerate(WORKLOADS):
            base = summary.get(("baremetal", 1, workload, batch, 0))
            row = summary.get((mode, 1, workload, batch, 0))
            if row and base:
                denominator = base["total_throughput_mean"]
                xs.append(j + (i - 1) * width)
                ys.append(100 * row["total_throughput_mean"] / denominator)
                errors.append(100 * (row["total_throughput_sd"] or 0) / denominator)
        ax.bar(xs, ys, width, color=color, label=LABELS[mode], yerr=errors, capsize=3)
    ax.axhline(100, color="#777777", linestyle=":", linewidth=1)
    ax.set_xticks(range(4), ["Infer b1", "Infer b8", "Infer b32", "Train b32"])
    ax.set_ylabel("Throughput (% of bare metal)")
    ax.set_ylim(0, 112)
    ax.grid(axis="y")
    ax.legend(ncol=3, loc="upper center", frameon=False, bbox_to_anchor=(0.5, 1.19))
    save(fig, out, "baseline")


def series(summary, mode, workload, batch, metric):
    return [
        (n, row[metric + "_mean"], row[metric + "_sd"])
        for n in (1, 2, 4)
        if (row := summary.get((mode, n, workload, batch, 0))) is not None
    ]


def plot_series(ax, points, mode, label=None):
    if not points:
        return
    x, y, sd = zip(*points)
    color, marker, linestyle = STYLES[mode]
    ax.errorbar(
        x, y, yerr=[value or 0 for value in sd],
        color=color, marker=marker, linestyle=linestyle, capsize=3,
        linewidth=2, label=label or LABELS[mode], markersize=7,
    )


def build_scaling(summary, out, workload_indices, name):
    fig, axes = plt.subplots(1, 2, figsize=(10, 3.45))
    for ax, index in zip(axes, workload_indices):
        workload, batch, title = WORKLOADS[index]
        for mode in MODES:
            plot_series(ax, series(summary, mode, workload, batch, "total_throughput"), mode)
        ax.set(title=title, xlabel="Concurrent Pods", ylabel="Total images/s", xticks=[1, 2, 4], ylim=(0, None))
        ax.grid(axis="y")
    handles, labels = axes[0].get_legend_handles_labels()
    fig.legend(handles, labels, ncol=4, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.06))
    fig.tight_layout(w_pad=2.0)
    save(fig, out, name)


def build_latency(summary, out, indices, name):
    fig, axes = plt.subplots(2, 2, figsize=(10, 5.5))
    for column, index in enumerate(indices):
        workload, batch, title = WORKLOADS[index]
        for ax, metric in zip(axes[:, column], ("p50_ms", "p99_ms")):
            for mode in MODES:
                plot_series(ax, series(summary, mode, workload, batch, metric), mode)
            label = "Mean Pod p50" if metric == "p50_ms" else "Worst Pod p99"
            ax.set(title=f"{title} | {label}", xticks=[1, 2, 4], ylabel="ms / iteration", ylim=(0, None))
            ax.grid(axis="y")
            if metric == "p99_ms":
                ax.set_xlabel("Concurrent Pods")
    handles, labels = axes[0, 0].get_legend_handles_labels()
    fig.legend(handles, labels, ncol=4, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 0.995))
    fig.tight_layout(rect=(0, 0, 1, 0.92), h_pad=0.9, w_pad=2.0)
    save(fig, out, name)


def build_isolation(summary, out):
    fig, axes = plt.subplots(1, 2, figsize=(10, 3.5))
    scenarios = [(mode, n) for n in (2, 4) for mode in MODES[1:]
                 if (mode, n, "resnet18-infer", 32, 1) in summary]
    labels = [f"{LABELS[mode]}\n{n} Pods" for mode, n in scenarios]
    for ax, metric, ylabel in zip(axes, ("per_pod_throughput", "p99_ms"), ("Victim images/s", "Worst victim p99 (ms)")):
        for hog, offset, color in ((0, -0.18, "#b8b8b8"), (1, 0.18, "#262626")):
            rows = [summary[(mode, n, "resnet18-infer", 32, hog)] for mode, n in scenarios]
            ax.bar([i + offset for i in range(len(rows))],
                   [row[metric + "_mean"] for row in rows], 0.34,
                   yerr=[row[metric + "_sd"] or 0 for row in rows],
                   capsize=2, color=color, label="One hog" if hog else "All inference")
        ax.set_xticks(range(len(labels)), labels, fontsize=9)
        ax.set_ylabel(ylabel)
        ax.grid(axis="y")
    handles, legend_labels = axes[0].get_legend_handles_labels()
    fig.legend(handles, legend_labels, ncol=2, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.06))
    fig.tight_layout(w_pad=1.5)
    save(fig, out, "compute-isolation")


def build_ebpf(path, sync_path, out):
    # Sync wait: sync-only probes, 3 runs (mean ± SD). Launch rate needs all probes: single run.
    sync_rows = read_csv(sync_path)
    rows = [row for row in read_csv(path) if row["wl"] == "infer" and row["hog"] == "0" and row["b"] == "1"]
    fig, axes = plt.subplots(1, 2, figsize=(10, 3.5))
    for mode in MODES:
        plot_series(axes[0], sorted(
            (int(row["n"]), 100 * float(row["sync_wait_ratio_mean"]), 100 * float(row["sync_wait_ratio_sd"]))
            for row in sync_rows if row["mode"] == mode), mode)
        plot_series(axes[1], sorted(
            (int(row["n"]), float(row["launch_rate_total"]), None)
            for row in rows if row["mode"] == mode), mode)
    for ax, ylabel, title in zip(
        axes, ("Mean sync wait / elapsed (%)", "Total kernel launches/s"),
        ("Sync-only probes, 3 runs (mean ± SD)", "All probes, single run"),
    ):
        ax.set(xlabel="Concurrent Pods", ylabel=ylabel, xticks=[1, 2, 4], ylim=(0, None))
        ax.set_title(title, fontsize=11, fontweight="normal", color="#555555")
        ax.grid(axis="y")
    axes[0].yaxis.set_major_formatter(PercentFormatter(xmax=100))
    axes[1].ticklabel_format(axis="y", style="plain")
    handles, labels = axes[0].get_legend_handles_labels()
    fig.legend(handles, labels, ncol=4, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.06))
    fig.tight_layout(w_pad=2.0)
    save(fig, out, "ebpf-sync")


def build_overhead(path, out):
    rows = read_csv(path)
    scenarios = list(dict.fromkeys(row["scenario"] for row in rows))
    labels = [scenario.replace("exclusive-", "Exclusive ").replace("time-slicing-4-", "TS 4 Pods ")
              for scenario in scenarios]
    fig, axes = plt.subplots(1, 2, figsize=(10, 3.5))
    for ax, metric, title in zip(axes, ("throughput", "p99_ms"), ("Throughput change", "p99 latency change")):
        for mode, offset, color in (("sync", -0.18, "#aaaaaa"), ("all", 0.18, "#222222")):
            points = [next(row for row in rows if row["scenario"] == scenario
                           and row["metric"] == metric and row["probe_mode"] == mode)
                      for scenario in scenarios]
            ax.bar([i + offset for i in range(len(points))],
                   [float(row["overhead_pct_mean"]) for row in points], 0.34,
                   color=color, yerr=[float(row["overhead_pct_sd"]) for row in points],
                   capsize=3, label="Sync only" if mode == "sync" else "All probes")
        ax.axhline(0, color="#777777", linewidth=0.8)
        ax.set(title=title, ylabel="Change vs no probe (%)")
        ax.set_xticks(range(len(labels)), labels, rotation=18, ha="right", fontsize=10)
        ax.yaxis.set_major_formatter(PercentFormatter(xmax=100))
        ax.grid(axis="y")
    handles, legend_labels = axes[0].get_legend_handles_labels()
    fig.legend(handles, legend_labels, ncol=2, frameon=False, loc="upper center", bbox_to_anchor=(0.5, 1.06))
    fig.tight_layout(w_pad=2.0)
    save(fig, out, "ebpf-overhead")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bench", nargs="+", type=Path, default=[
        RESULTS / "bench-4080s-20261217.csv", RESULTS / "supp-4080s-20261218.csv",
    ])
    parser.add_argument("--ebpf-summary", type=Path, default=RESULTS / "ebpf-matrix-summary-4080s.csv")
    parser.add_argument("--ebpf-sync", type=Path, default=RESULTS / "ebpf-sync-summary-4080s.csv")
    parser.add_argument("--overhead", type=Path,
                        default=RESULTS / "ebpf" / "20261218-140946-overhead" / "overhead.csv")
    parser.add_argument("--benchmark-only", action="store_true", help="Skip eBPF plots (e.g. for pilot data).")
    parser.add_argument("--out", type=Path, default=ROOT / "slides" / "public" / "figures")
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    summary = summarize(args.bench)
    if not summary:
        parser.error("No valid benchmark scenario")
    write_summary(summary, args.out / "benchmark-summary.csv")
    build_baseline(summary, args.out)
    build_scaling(summary, args.out, (0, 2), "scaling-main")
    build_scaling(summary, args.out, (1, 3), "scaling-extra")
    build_latency(summary, args.out, (0, 2), "latency-main")
    build_latency(summary, args.out, (1, 3), "latency-extra")
    build_isolation(summary, args.out)
    if not args.benchmark_only:
        build_ebpf(args.ebpf_summary, args.ebpf_sync, args.out)
        build_overhead(args.overhead, args.out)
    print(f"Saved charts and benchmark-summary.csv in {args.out}")


if __name__ == "__main__":
    main()
