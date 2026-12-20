# GPU utilization sample analysis

- Source: `C:\Virtualization technology and its applications\Final Project\k8s-GPU-project\results\raw`
- Reference benchmark CSVs: C:\Virtualization technology and its applications\Final Project\k8s-GPU-project\results\bench-4080s-20261217.csv, C:\Virtualization technology and its applications\Final Project\k8s-GPU-project\results\supp-4080s-20261218.csv
- Valid runs: 123; skipped runs: 67
- Low-sample threshold: GPU utilization below 50%
- Window: intersection of the Pods' `started_at`–`finished_at` intervals; samples outside that interval are excluded.
- Interpretation: NVIDIA `utilization.gpu` is the share of the sample period during which one or more kernels ran. It is not SM occupancy, compute capacity utilization, or per-Pod utilization.
- NVIDIA definition: https://docs.nvidia.com/deploy/nvidia-smi/

## Selected inference scenarios

| GPU | Mode | Pods | Batch | Runs | GPU busy-time mean ± between-run SD | Run-mean range | Below-threshold samples | Throughput mean | vs exclusive |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| NVIDIA GeForce RTX 4080 SUPER | exclusive | 1 | 1 | 3 | 86.4% ± 3.2 pp | 82.7–88.6% | 1.1% | 1834.3 images/s | +0.0% |
| NVIDIA GeForce RTX 4080 SUPER | exclusive | 1 | 8 | 3 | 97.9% ± 1.9 pp | 95.7–99.0% | 1.1% | 5581.6 images/s | +0.0% |
| NVIDIA GeForce RTX 4080 SUPER | exclusive | 1 | 32 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 6283.7 images/s | +0.0% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 1 | 1 | 3 | 97.9% ± 1.9 pp | 95.7–99.0% | 1.1% | 931.4 images/s | -49.2% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 1 | 8 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 2119.0 images/s | -62.0% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 1 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 2439.4 images/s | -61.2% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 2 | 1 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 1771.6 images/s | -3.4% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 2 | 8 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 4165.5 images/s | -25.4% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 2 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 4602.4 images/s | -26.8% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 4 | 1 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 3161.8 images/s | +72.4% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 4 | 8 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 7205.6 images/s | +29.1% |
| NVIDIA GeForce RTX 4080 SUPER | mps | 4 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 6768.5 images/s | +7.7% |
| NVIDIA GeForce RTX 4080 SUPER | mps-r2 | 2 | 1 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 2671.2 images/s | +45.6% |
| NVIDIA GeForce RTX 4080 SUPER | mps-r2 | 2 | 8 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 6988.5 images/s | +25.2% |
| NVIDIA GeForce RTX 4080 SUPER | mps-r2 | 2 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 6837.1 images/s | +8.8% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 1 | 1 | 3 | 85.7% ± 2.7 pp | 83.1–88.5% | 2.2% | 1846.6 images/s | +0.7% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 1 | 8 | 3 | 97.9% ± 1.9 pp | 95.7–99.0% | 1.1% | 5582.7 images/s | +0.0% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 1 | 32 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 6286.1 images/s | +0.0% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 2 | 1 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 1812.4 images/s | -1.2% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 2 | 8 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 5373.8 images/s | -3.7% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 2 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 5883.4 images/s | -6.4% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 4 | 1 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 1816.0 images/s | -1.0% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 4 | 8 | 3 | 98.9% ± 1.9 pp | 96.7–100.0% | 1.1% | 5372.7 images/s | -3.7% |
| NVIDIA GeForce RTX 4080 SUPER | time-slicing | 4 | 32 | 3 | 97.8% ± 1.9 pp | 96.7–100.0% | 2.2% | 5880.9 images/s | -6.4% |

## Notes

- A higher GPU busy-time percentage means kernels were active during more sample intervals; it does not show how many SMs were active. An MPS client limited to 25% active threads can still show high GPU busy time.
- Compare utilization with throughput and latency. High busy time with flat throughput can indicate that kernels are active more continuously without increasing completed work proportionally.
- Whole-device samples cannot identify which Pod used the GPU. Per-Pod utilization and kernel overlap require separate instrumentation/profiling.

## Skipped runs (67)

- `20261218-011024-time-slicing-resnet18-infer-b32-n2-hog`: expected 2 Pod result logs, found 1
- `20261218-011750-mps-resnet18-infer-b32-n2-hog`: expected 2 Pod result logs, found 1
- `20261218-135750-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141053-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141156-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141259-exclusive-resnet18-infer-b1-n1`: not present in the selected authoritative benchmark CSVs
- `20261218-141402-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141504-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141607-exclusive-resnet18-infer-b1-n1`: not present in the selected authoritative benchmark CSVs
- `20261218-141709-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141812-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-141930-exclusive-resnet18-infer-b32-n1`: not present in the selected authoritative benchmark CSVs
- `20261218-142032-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142135-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142238-exclusive-resnet18-infer-b32-n1`: not present in the selected authoritative benchmark CSVs
- `20261218-142341-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142443-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142546-exclusive-resnet18-infer-b32-n1`: not present in the selected authoritative benchmark CSVs
- `20261218-142648-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142751-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-142908-time-slicing-resnet18-infer-b1-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-143011-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143115-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143219-time-slicing-resnet18-infer-b1-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-143323-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143426-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143530-time-slicing-resnet18-infer-b1-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-143633-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143737-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-143847-time-slicing-resnet18-infer-b32-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-143951-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-144055-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-144200-time-slicing-resnet18-infer-b32-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-144303-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-144407-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-144511-time-slicing-resnet18-infer-b32-n4`: not present in the selected authoritative benchmark CSVs
- `20261218-144614-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-144718-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-145158-exclusive-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-145301-exclusive-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-145404-exclusive-resnet18-train-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-145522-time-slicing-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-145625-time-slicing-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-145728-time-slicing-resnet18-train-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-145832-time-slicing-resnet18-infer-b1-n2`: eBPF-instrumented run excluded by default
- `20261218-145935-time-slicing-resnet18-infer-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-150038-time-slicing-resnet18-train-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-150141-time-slicing-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-150245-time-slicing-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-150349-time-slicing-resnet18-train-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-150453-time-slicing-resnet18-infer-b32-n2-hog`: eBPF-instrumented run excluded by default
- `20261218-150602-time-slicing-resnet18-infer-b32-n4-hog`: eBPF-instrumented run excluded by default
- `20261218-150725-mps-resnet18-infer-b1-n1`: eBPF-instrumented run excluded by default
- `20261218-150828-mps-resnet18-infer-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-150931-mps-resnet18-train-b32-n1`: eBPF-instrumented run excluded by default
- `20261218-151034-mps-resnet18-infer-b1-n2`: eBPF-instrumented run excluded by default
- `20261218-151137-mps-resnet18-infer-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-151240-mps-resnet18-train-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-151344-mps-resnet18-infer-b1-n4`: eBPF-instrumented run excluded by default
- `20261218-151448-mps-resnet18-infer-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-151553-mps-resnet18-train-b32-n4`: eBPF-instrumented run excluded by default
- `20261218-151657-mps-resnet18-infer-b32-n2-hog`: eBPF-instrumented run excluded by default
- `20261218-151805-mps-resnet18-infer-b32-n4-hog`: eBPF-instrumented run excluded by default
- `20261218-151922-mps-r2-resnet18-infer-b1-n2`: eBPF-instrumented run excluded by default
- `20261218-152025-mps-r2-resnet18-infer-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-152129-mps-r2-resnet18-train-b32-n2`: eBPF-instrumented run excluded by default
- `20261218-152233-mps-r2-resnet18-infer-b32-n2-hog`: eBPF-instrumented run excluded by default
