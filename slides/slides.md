---
theme: default
title: Kubernetes 上的 GPU 共享比較
info: |
  虛擬化技術與應用（11510CS541200）Final Project
  GPU Sharing in Kubernetes: Time-Slicing vs MPS, Observed with eBPF
layout: cover
colorSchema: light
canvasWidth: 1024
transition: none
mdc: true
fonts:
  sans: Noto Sans TC
  serif: EB Garamond,Noto Serif TC
  mono: IBM Plex Mono
  weights: '400,700'
---

# Kubernetes 上的 GPU 共享比較

GPU Sharing in Kubernetes: Time-Slicing vs MPS, Observed with eBPF

虛擬化技術與應用 Final Project · 2026 年 12 月 22 日

---

# 目錄

<Toc />

---
layout: section
part: Part 1
toc: true
---

# 動機與方法

---

# 為什麼要共用 GPU

<div class="cards">
<div class="card">

### 現況

Kubernetes 預設以整張卡為單位分配 GPU。ResNet-18 這類小模型的 inference 與短時間 training，用不滿一張 16GB 的卡。

</div>
<div class="card">

### 本專題

在 K8s 上設定 time-slicing 與 MPS，比較效能與隔離性，再用自己寫的 eBPF 工具觀察每個 container 怎麼使用 GPU。

</div>
</div>

<div class="takeaway">

要回答的是：多個 container 共用一張 GPU 時，效能和隔離各差多少，差異從哪裡來。

</div>

---

# 兩種共享機制

| | Time-slicing | MPS |
|---|---|---|
| 原理 | 多個 container 輪流使用 GPU | 多個 process 共用一個 GPU context，kernel 可同時執行 |
| K8s 設定 | device plugin `replicas: 4` | device plugin `replicas: 4`，另跑 MPS daemon |
| 記憶體隔離 | 無 | 每個 Pod 上限 = 總量 ÷ replicas（4 → 約 4GB） |
| 算力限制 | 不保證比例 | 每個 Pod 最多 100% ÷ replicas 的 SM（4 → 25%） |

<div class="note todo">

HAMi：TODO（C 試裝結果，能跑才加入比較）

</div>

---

# 實驗設計

| 實驗 | 做法 | 看什麼 |
|---|---|---|
| Baseline | 同一個 workload 在 bare metal 與 container 上跑 | 容器化的 overhead |
| 擴展性 | 同一張 GPU 同時跑 1、2、4 個 workload | throughput、p50、p99 latency |
| 隔離性 | 一個 container 故意吃滿 GPU | 其他 container 受多少影響 |

<div class="note">

Workload：ResNet-18 inference 與 training，batch 32，資料預先放在 GPU 上；暖機後所有 Pod 在同一時刻開始，各量 30 秒。

</div>

---
layout: section
part: Part 2
toc: true
---

# 環境與驗收

---

# 環境

<div class="cols">
<div>

1. Pod 申請 `nvidia.com/gpu: 1`
2. device plugin 依模式回報可分配數量：exclusive 為 1，共享模式為 4
3. Container Toolkit 把 GPU 裝置與 `libcuda.so` 掛進容器
4. MPS 模式下，Pod 再連到 MPS daemon 共用 context

</div>
<div>

| 元件 | 版本 |
|---|---|
| 主機 | Ubuntu 24.04，RTX 5070 Ti 16GB |
| 驅動 | 570.211.01（CUDA 12.8） |
| K8s | K3s v1.32.5 |
| Container Toolkit | 1.20.2 |
| device plugin | 0.17.1 |

</div>
</div>

<div class="takeaway">

切換模式只需 `scripts/03-mode.sh`；照 README 可在任何一台 Linux GPU 主機重建。

</div>

---

# 驗收結果

| 模式 | Pod 數 | 結果 | 證據 |
|---|---|---|---|
| Exclusive | 1 | 通過 | 可分配 GPU = 1 |
| Time-slicing | 1、2、4 | 通過 | 可分配 4，Pod 執行區間重疊 30 秒 |
| MPS | 2、4 | 通過 | 每個 Pod 都是 MPS client |

<div class="note">

2026-12-11 在原生 Linux 實測；測試程式為 300 次小 kernel，只驗證功能，不是效能數據。

</div>

---

# 怎麼確認真的走 MPS

<div class="cols">
<div>

- 分到 4 個 slot、CUDA 跑成功，都不能證明有用到 MPS
- MPS server log 出現每個 Pod 的 `ACTIVE` client
- 每個 Pod 內有 `CUDA_MPS_PIPE_DIRECTORY`
- `nvidia-smi` 中各 Pod 程序的類型是 `M+C`

</div>
<div>

```text
PID    Type  Process name             GPU Memory
35438  C     nvidia-cuda-mps-server        50MiB
44083  M+C   /tmp/smoke                    72MiB
44232  M+C   /tmp/smoke                    72MiB
44407  M+C   /tmp/smoke                    72MiB
44557  M+C   /tmp/smoke                    72MiB
```

</div>
</div>

<div class="takeaway">

原本規劃用 `get_client_list` 查 client，但 client 在其他 PID namespace，查出來永遠是空的。

</div>

---

# MPS 有記憶體隔離，Time-slicing 沒有

| 模式 | device plugin 設定 | `cudaMemGetInfo` 可用 | 實際配置上限 |
|---|---|---|---|
| MPS | 每個 client 4075M、25% thread | 4,007 MiB | 3,840 MiB |
| Time-slicing | 無 | 15,537 MiB | 15,360 MiB |

<div class="note">

用 `memlimit.cu` 每次配置 256 MiB 直到失敗，replicas = 4。

</div>

<div class="takeaway">

Time-slicing 下任一 Pod 都能吃光整張卡；MPS 下即使只跑 1 個 Pod，也只有 1/4 的記憶體與算力。

</div>

---
layout: section
part: Part 3
toc: true
---

# 實驗結果

---

# Baseline 與擴展性

<div class="cards">
<div class="card">

### Baseline

TODO（C）：bare metal 與 container 的 throughput 差異

</div>
<div class="card">

### 擴展性

TODO（C、E）：1、2、4 個 workload 下兩種機制的 throughput、p50、p99

</div>
</div>

<!--
圖片放在 slides/public/，用 ![](/檔名.png) 引用
-->

---

# 隔離性

<div class="cards">
<div class="card">

### Time-slicing

TODO（C）：搶資源 Pod 對其他 Pod 的 latency 影響

</div>
<div class="card">

### MPS

TODO（C）：同一情境下的結果

</div>
</div>

---
layout: section
part: Part 4
toc: true
---

# eBPF 觀測

---

# 觀測方法

<div class="cols">
<div>

- uprobe 掛在主機的 `libcuda.so`，容器內載入的是同一個檔案
- 依 cgroup 區分 Pod
- 在實驗中一起執行，解釋兩種機制的差異來源

</div>
<div>

| 觀測點 | 統計 |
|---|---|
| `cuLaunchKernel` | 次數、呼叫延遲 |
| `cuMemAlloc_v2` | 配置量 |

</div>
</div>

<div class="note">

可行性測試：2 個 Pod 各量到 300 次 `cuLaunchKernel`，與測試程式的迴圈次數一致。

</div>

<div class="takeaway todo">

TODO（D）：工具架構與 overhead

</div>

---
toc: true
---

# 結論

<div class="cards">
<div class="card">

### 效能

TODO

</div>
<div class="card">

### 隔離性

MPS 對每個 Pod 有記憶體與算力上限；time-slicing 沒有。TODO：補上實驗數據。

</div>
</div>
