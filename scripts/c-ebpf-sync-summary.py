#!/usr/bin/env python3
import csv, glob, os, re, statistics, sys

ROOT = os.path.expanduser('~/Desktop/k8s-GPU-project')
os.chdir(ROOT)
BENCH = 'results/bench-ebpf-sync-4080s.csv'
OLD = 'results/ebpf-matrix-summary-4080s.csv'
OUT = 'results/ebpf-sync-summary-4080s.csv'
PER_RUN = 'results/ebpf-sync-per-run-4080s.csv'
DIR_RE = re.compile(r'^(\d{8}-\d{6})-(exclusive|time-slicing|mps-r2|mps)-resnet18-infer-b1-n(\d)$')

runs = []
for path in sorted(glob.glob('results/raw/20261221-*/ebpf/pod-summary.csv')):
    name = path.split('/')[2]
    m = DIR_RE.match(name)
    if not m:
        continue
    pods = list(csv.DictReader(open(path)))
    if any(p['probe_scope'] != 'sync' for p in pods):
        sys.exit('non-sync scope in ' + path)
    runs.append({'dir': name, 'mode': m.group(2), 'n': int(m.group(3)), 'pods': pods})

bench = list(csv.DictReader(open(BENCH)))
i = 0
problems = []
for run in runs:
    group = bench[i:i + run['n']]
    i += run['n']
    if len(group) != run['n'] or any(g['mechanism'] != run['mode'] or int(g['n_workloads']) != run['n'] for g in group):
        problems.append('bench rows do not match ' + run['dir'])
    if len(run['pods']) != run['n']:
        problems.append('%s has %d traced pods, expected %d' % (run['dir'], len(run['pods']), run['n']))
    run['late'] = sum(int(g['late_start']) for g in group)
    run['throughput'] = sum(float(g['throughput']) for g in group)
    run['wait'] = statistics.mean(float(p['sync_wait_ratio']) for p in run['pods'])
    run['avg_us'] = statistics.mean(float(p['sync_avg_ns']) for p in run['pods']) / 1000
if i != len(bench):
    problems.append('bench has %d rows, runs used %d' % (len(bench), i))

old = {}
for row in csv.DictReader(open(OLD)):
    if row['wl'] == 'infer' and row['b'] == '1' and row['hog'] == '0':
        old[(row['mode'], int(row['n']))] = row['sync_wait_ratio']

with open(PER_RUN, 'w', newline='') as fh:
    w = csv.writer(fh)
    w.writerow(['mode', 'n', 'raw_dir', 'pods_traced', 'late_start_pods', 'sync_wait_ratio', 'sync_avg_us', 'total_throughput'])
    for r in runs:
        w.writerow([r['mode'], r['n'], 'results/raw/' + r['dir'], len(r['pods']), r['late'], round(r['wait'], 6), round(r['avg_us'], 2), round(r['throughput'], 2)])

order = [('exclusive', 1), ('time-slicing', 1), ('time-slicing', 2), ('time-slicing', 4), ('mps', 1), ('mps', 2), ('mps', 4), ('mps-r2', 2)]
with open(OUT, 'w', newline='') as fh:
    w = csv.writer(fh)
    w.writerow(['mode', 'n', 'repeats', 'sync_wait_ratio_mean', 'sync_wait_ratio_sd', 'sync_avg_us_mean', 'total_throughput_mean', 'allprobe_single_run_wait_ratio'])
    for mode, n in order:
        rs = [r for r in runs if r['mode'] == mode and r['n'] == n and r['late'] == 0]
        if not rs:
            problems.append('no runs for %s n=%d' % (mode, n))
            continue
        waits = [r['wait'] for r in rs]
        sd = statistics.stdev(waits) if len(waits) > 1 else 0.0
        w.writerow([mode, n, len(rs), round(statistics.mean(waits), 6), round(sd, 6),
                    round(statistics.mean(r['avg_us'] for r in rs), 2),
                    round(statistics.mean(r['throughput'] for r in rs), 2), old.get((mode, n), '')])

print('runs found:', len(runs))
print('problems:', problems if problems else 'none')
for line in open(OUT):
    print(line.rstrip())
