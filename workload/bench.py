"""GPU workload benchmark: ResNet-18 inference/training or a GPU hog, one CSV row per run.

Runs on bare metal, in Docker, or in a K8s Pod. Settings come from flags or the
matching environment variables (flags win), so Pod specs only need `env`.
Input data is synthetic and already on the GPU, so results measure GPU work only.
"""
import argparse
import csv
import io
import math
import os
import sys
import time
from datetime import datetime, timezone

import torch
import torchvision

COLUMNS = [
    # Agreed with E first; extra columns follow.
    'mechanism', 'n_workloads', 'workload', 'throughput', 'p50_ms', 'p99_ms',
    'pod_index', 'batch_size', 'iterations', 'measured_s', 'started_at', 'finished_at',
    'peak_mem_mib', 'late_start', 'precision',
]
WORKLOADS = ('resnet18-infer', 'resnet18-train', 'hog')


def env(name, default):
    return os.environ.get(name, default)


def parse_args():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--workload', default=env('WORKLOAD', 'resnet18-infer'), choices=WORKLOADS)
    p.add_argument('--batch-size', type=int, default=int(env('BATCH_SIZE', 32)))
    p.add_argument('--precision', choices=('fp32', 'fp16'), default=env('PRECISION', 'fp32'),
                   help='inference precision; fp16 uses CUDA autocast')
    p.add_argument('--warmup', type=int, default=int(env('WARMUP', 20)), help='warm-up iterations, not measured')
    p.add_argument('--duration', type=float, default=float(env('DURATION', 30)), help='measured seconds')
    p.add_argument('--start-at', type=float, default=float(env('START_AT', 0)),
                   help='Unix time to start measuring, so concurrent Pods measure the same window')
    p.add_argument('--mechanism', default=env('MECHANISM', 'unknown'),
                   help='baremetal, docker, exclusive, time-slicing or mps')
    p.add_argument('--n-workloads', type=int, default=int(env('N_WORKLOADS', 1)))
    p.add_argument('--pod-index', type=int, default=int(env('POD_INDEX', 1)))
    p.add_argument('--hog-mem-mib', type=int, default=int(env('HOG_MEM_MIB', 0)),
                   help='hog only: extra GPU memory to hold')
    p.add_argument('--csv', default=env('CSV_OUT', ''), help='append the row to this file as well')
    args = p.parse_args()
    if args.precision == 'fp16' and args.workload != 'resnet18-infer':
        p.error('--precision fp16 is currently supported for resnet18-infer only')
    return args


def percentile(sorted_vals, q):
    """Linear interpolation, same as numpy's default."""
    if not sorted_vals:
        return float('nan')
    k = (len(sorted_vals) - 1) * q / 100
    lo, hi = math.floor(k), math.ceil(k)
    return sorted_vals[lo] + (sorted_vals[hi] - sorted_vals[lo]) * (k - lo)


def build_step(args, device):
    """Return (step function, items processed per step)."""
    if args.workload == 'hog':
        n = 4096
        a = torch.randn(n, n, device=device)
        b = torch.randn(n, n, device=device)
        held = torch.empty(args.hog_mem_mib * 2**20, dtype=torch.uint8, device=device) if args.hog_mem_mib else None

        def step():
            torch.mm(a, b)
            return held
        return step, 1  # throughput = matmuls per second

    model = torchvision.models.resnet18(weights=None).to(device)
    x = torch.randn(args.batch_size, 3, 224, 224, device=device)
    if args.workload == 'resnet18-infer':
        model.eval()

        def step():
            with torch.inference_mode():
                with torch.autocast(device_type='cuda', dtype=torch.float16,
                                    enabled=args.precision == 'fp16'):
                    model(x)
        return step, args.batch_size

    y = torch.randint(0, 1000, (args.batch_size,), device=device)
    opt = torch.optim.SGD(model.parameters(), lr=0.01, momentum=0.9)
    loss_fn = torch.nn.CrossEntropyLoss()
    model.train()

    def step():
        opt.zero_grad(set_to_none=True)
        loss_fn(model(x), y).backward()
        opt.step()
    return step, args.batch_size


def iso(ts):
    return datetime.fromtimestamp(ts, timezone.utc).isoformat(timespec='milliseconds')


def main():
    args = parse_args()
    if not torch.cuda.is_available():
        sys.exit('CUDA is not available')
    device = torch.device('cuda')
    print(f'# torch {torch.__version__}, cuda {torch.version.cuda}, cudnn {torch.backends.cudnn.version()}, '
          f'{torch.cuda.get_device_name(0)}, workload={args.workload}', file=sys.stderr)

    step, items = build_step(args, device)
    for _ in range(args.warmup):
        step()
    torch.cuda.synchronize()

    late = 0
    if args.start_at:
        wait = args.start_at - time.time()
        if wait > 0:
            time.sleep(wait)
        else:
            late = 1
            print(f'# WARNING: warm-up ended {-wait:.1f}s after START_AT; window is not aligned', file=sys.stderr)

    torch.cuda.reset_peak_memory_stats()
    latencies = []
    started = time.time()
    t0 = time.perf_counter()
    deadline = t0 + args.duration
    while True:
        s = time.perf_counter()
        step()
        torch.cuda.synchronize()
        e = time.perf_counter()
        latencies.append((e - s) * 1000)
        if e >= deadline:
            break
    measured = time.perf_counter() - t0
    finished = time.time()

    latencies.sort()
    row = {
        'mechanism': args.mechanism,
        'n_workloads': args.n_workloads,
        'workload': args.workload,
        'throughput': round(len(latencies) * items / measured, 2),
        'p50_ms': round(percentile(latencies, 50), 3),
        'p99_ms': round(percentile(latencies, 99), 3),
        'pod_index': args.pod_index,
        'batch_size': args.batch_size if args.workload != 'hog' else 0,
        'iterations': len(latencies),
        'measured_s': round(measured, 3),
        'started_at': iso(started),
        'finished_at': iso(finished),
        'peak_mem_mib': round(torch.cuda.max_memory_allocated() / 2**20),
        'late_start': late,
        'precision': args.precision,
    }
    buf = io.StringIO()
    csv.DictWriter(buf, COLUMNS, lineterminator='').writerow(row)
    # Collectors grep these prefixes from Pod logs.
    print('RESULT_HEADER,' + ','.join(COLUMNS))
    print(f'RESULT_CSV,{buf.getvalue()}', flush=True)
    if args.csv:
        new = not os.path.exists(args.csv) or os.path.getsize(args.csv) == 0
        with open(args.csv, 'a', newline='') as f:
            w = csv.DictWriter(f, COLUMNS)
            if new:
                w.writeheader()
            w.writerow(row)


if __name__ == '__main__':
    main()
