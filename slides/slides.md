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

<!--
[10 秒] 我們用單張 GPU 研究 Kubernetes 上兩種 GPU 共享機制，並實作 eBPF 工具觀察背後的 GPU 使用行為。
-->

---

# 目錄

<Toc />

<!--
[10 秒] 先介紹共享原理與部署環境，再說明效能和隔離性實驗，最後用 eBPF 解釋結果。
-->

---
toc: 動機與方法
part: Part 1
---

# 為什麼要共用 GPU

<div class="cards">
<div class="card">

### 現況

K8s 預設以整張 GPU 為分配單位。一個小 batch 的 inference Pod 可能只需要少部分算力。

</div>
<div class="card">

### 研究問題

多個 Pod 共用一張 GPU 時，整體吞吐量能否提升？個別 Pod 的延遲和資源隔離又有什麼取捨？

</div>
</div>

<div class="takeaway">

透過 NVIDIA device plugin 切換兩種共享機制，並實作 eBPF 觀測工具，將效能數據和 CUDA API 行為連結。

</div>

<!--
[25 秒] K8s 的 extended resource 以整張 GPU 配給 Pod。小 batch 的模型可能留下未利用的 GPU 執行資源，因此我們想知道共享能否提高整張卡的吞吐量，同時維持個別應用的效能與隔離性。
-->

---

# 兩種 GPU 共享機制

| | Time-slicing | MPS |
|---|---|---|
| 原理 | CUDA context 輪流使用 GPU | 多個 CUDA client 的 kernel 可並行 |
| K8s 設定 | replicas = 4 | replicas = 4 或 2，另啟動 MPS daemon |
| GPU 記憶體 | 共享，無每 client 硬上限 | 每 client 約 4 / 8 GiB |
| 算力 | 時間片共享 | Active thread 上限 25% / 50% |

<div class="takeaway">

replicas 決定 MPS 可分配的 Pod 數與每個 client 的資源上限。即使只跑 1 個 Pod，r=4 仍套用 25% active thread 上限。

</div>

<div class="source">來源　NVIDIA k8s-device-plugin v0.17.1、MPS 官方文件</div>

<!--
[40 秒] Time-slicing 讓工作輪流使用 GPU。MPS server 讓不同 CUDA client 的 kernel 有機會重疊執行。這裡的 MPS 是 device plugin 管理的設定，每個 client 的 active thread 上限由 replicas 決定。25% 是上限，實際 SM 使用量取決於工作負載，也沒有保留專屬 SM。實驗中每個 Pod 跑一個 CUDA 程序。
-->

---

# GPU 虛擬化還有哪些選擇？

| 技術 | 資源分配方式 | 本專題的範圍 |
|---|---|---|
| MIG（Multi-Instance GPU） | 硬體分割 GPU 的算力及記憶體 | RTX 4080 SUPER、5070 Ti 未列為支援型號 |
| NVIDIA vGPU | 將 GPU 虛擬裝置提供給 VM | 需要相容 GPU、hypervisor 與對應軟體授權 |
| HAMi | 透過 K8s 排程及 CUDA API 攔截，支援細粒度配額 | 目前 repo 無可供分析的驗證與效能數據 |

<div class="takeaway">

本次聚焦在原生 Linux 的 K8s 容器共享，比較可在實驗主機上完成的 time-slicing 與 MPS。

</div>

<div class="source">來源　NVIDIA MIG / vGPU 支援清單、Project-HAMi 文件</div>

<!--
[30 秒] MIG 提供硬體層級的分割，但官方支援清單未列出本組兩張 GeForce 卡。vGPU 主要面向 VM 部署，會牽涉不同的軟硬體條件。HAMi 沒有可引用的實測結果，因此此次正式比較以兩種已驗收機制為主。
-->

---
toc: 環境與驗收
part: Part 2
---

# 實驗環境與驗收

<div class="cols">
<div>

1. Pod 申請 `nvidia.com/gpu: 1`
2. device plugin 回報對應模式的可分配份數
3. Container Toolkit 掛入 GPU 裝置與 `libcuda.so`
4. MPS client 經 daemon 使用 GPU

</div>
<div>

| 元件 | 正式實驗（12/17–18） |
|---|---|
| GPU | RTX 4080 SUPER 16 GB |
| OS | Ubuntu 24.04.5 |
| Driver | 580.196.07 |
| K3s / plugin | v1.32.5 / 0.17.1（專案固定） |

</div>
</div>

| Exclusive | Time-slicing | MPS r=4 / r=2 |
|---|---|---|
| 1 slot，CUDA PASS | 4 slots，4 Pod 重疊 30 秒 | 4 / 2 ACTIVE clients，程序類型 M+C |

<div class="source">來源　results/acceptance-4080s/；12/11 RTX 5070 Ti 為先期驗證</div>

<!--
[40 秒] A 先在 5070 Ti 建置並驗證。正式數據由 C 在 4080 SUPER 上量測，以下圖表統一使用該卡。四種模式均完成對應驗收，MPS 有 server log、Pod MPS pipe 環境變數及 nvidia-smi 的 M+C 程序三項佐證。GPU slot 數是排程資源份數。
-->

---

# 實驗設計

| 實驗 | 方法 | 指標 |
|---|---|---|
| Baseline | Bare metal、Docker、K8s exclusive | 容器化 overhead |
| 擴展性 | 1、2、4 Pods 同時執行（MPS r=2 至多 2 Pods） | 合計 throughput、p50 / p99 |
| 隔離性 | 一個 Pod 執行 compute hog 或大量記憶體配置 | 受影響 Pod 的效能、OOM |
| eBPF | uprobe 追蹤 CUDA Driver API | 同步等待、launch 次數及 overhead |

<div class="note">

ResNet-18、fp32、資料預放 GPU。推論 batch 1 / 8 / 32、訓練 batch 32。正式效能每輪 30 秒，3 次重複，49 種情境共 147 次有效實驗。

</div>

<!--
[40 秒] B 用同一個 workload 程式比較 bare metal、Docker 和 K8s。先暖機，再讓所有 Pod 在共同時間開始量測。吞吐量加總同輪所有 inference 或 training Pods；p50 取各 Pod 平均，p99 取該輪最慢 Pod 的 p99，再以三輪平均與樣本標準差呈現。隔離性只分析 victim 的效能，不混入 hog 的 matmul/s。
-->

---
toc: 實驗結果
part: Part 3
---

# Baseline：容器化成本很小

<img src="/figures/baseline.png" class="result-chart" alt="Bare metal, Docker and exclusive throughput relative to bare metal">

<div class="result-note">K8s exclusive 相對 bare metal，batch 1 低 1.7%，其餘 workload 吞吐量差距小於 0.2%。</div>
<div class="source">RTX 4080 SUPER，3 輪平均 ± 樣本標準差；bench-4080s-20261217.csv</div>

<!--
[30 秒] 以 bare metal 各 workload 的平均值作 100%。推論 batch 1 有約 1.7% 差異，其餘幾乎重疊。這支持後續用 K8s exclusive 作共享機制比較基準。本實驗只量 GPU 工作負載。
-->

---

# MPS 顯著提升小 batch 的吞吐量

<img src="/figures/scaling-main.png" class="result-chart" alt="Total inference throughput by number of concurrent pods for batch one and thirty-two">

<div class="result-note">Batch 1、4 Pods：MPS 3,162 images/s（+72.4%），time-slicing 1,816（−1.0%）。</div>
<div class="source">百分比以同 batch 的 exclusive 1 Pod 為基準；3 輪平均 ± 樣本標準差</div>

<!--
[50 秒] 左圖 batch 1，整張卡獨占約 1834 images/s。四個時間切片 Pod 吞吐量近似不變，MPS 四個 client 的合計達 3162，提升 72.4%。batch 32 的 exclusive 已達 6284，MPS 四個 Pod 仍有 7.7% 提升，所以大 batch 的改善幅度比較小。batch 8 和 training 的圖在附錄。
-->

---

# MPS 的 replicas 設定影響效能

| Batch 1、2 Pods | Time-slicing | MPS r=4（25%） | MPS r=2（50%） |
|---|---:|---:|---:|
| 合計 throughput（images/s） | 1,812 | 1,772 | **2,671** |
| 每 Pod 平均 p50（ms） | 1.102 | 1.127 | **0.748** |
| 最慢 Pod 的 p99（ms） | 1.123 | 1.155 | **0.772** |

<div class="cards">
<div class="card">

### +50.8%

相同 2 Pods，r=2 提高合計 throughput，並降低延遲。

</div>
<div class="card">

### −32.1%

r=2 的 p50 相對 time-slicing 較低。r=4 只跑 1 Pod 時，合計吞吐量約為 exclusive 的一半。

</div>
</div>

<div class="source">3 次重複的平均值；完整 p50 / p99 圖表見附錄</div>

<!--
[45 秒] 同樣兩個推論 Pod，只把 MPS replicas 從 4 降到 2，active thread 上限從 25% 變 50%。總 throughput 從 1772 增為 2671，提升 50.8%。相較 time-slicing，p50 從 1.102 降為 0.748ms，約低 32%。可見 replicas 差異會影響公平比較。更低 replicas 同時減少可排程 Pod 數。
-->

---

# 算力隔離：鄰居面對 compute hog

<img src="/figures/compute-isolation.png" class="result-chart" alt="Victim throughput and worst p99 latency when all Pods run inference or one Pod is a compute hog">

<div class="result-note">2 Pods 時，time-slicing 的 victim throughput −4.6%，MPS r=4 為 +2.8%，MPS r=2 為 +11.5%。</div>
<div class="source">ResNet-18 inference batch 32；同模式、同 Pod 數、有 / 無 hog；3 輪平均 ± 樣本標準差</div>

<!--
[40 秒] 其中一個 Pod 換成持續做矩陣乘法的 hog。比較剩下 inference Pod 的平均 throughput 與最慢 p99，避免把 hog 的不同單位混入。time-slicing 的鄰居效能下降，MPS 則在這個情境維持甚至提高 victim throughput。MPS 可能讓不同 kernel 更有效利用資源，但還需要更多 workload 測試才能推廣到一般隔離性。
-->

---

# 記憶體隔離：誰會發生 OOM？

同一實驗中，hog 嘗試佔用 15,000 MiB，另一個 Pod 執行 inference batch 32。

| | Time-slicing | MPS r=4 |
|---|---|---|
| Hog | 完成，持有 15,200 MiB 約 40 秒 | CUDA OOM（每 client 約 4 GiB 上限） |
| Victim | **CUDA OOM**，配置 98 MiB 失敗 | **正常完成**，2,438 images/s |

<div class="takeaway">

MPS 的記憶體上限讓正常 Pod 在此案例中仍可完成工作。MPS r=4 的單 Pod 對照為 2,439 images/s。

</div>
<div class="source">單次記憶體壓力案例；memory-isolation-4080s.csv</div>

<!--
[40 秒] 在 time-slicing，hog 成功持有 15,200 MiB，鄰居只剩 21.25 MiB，要求 98 MiB 時失敗。MPS 先擋住 hog 的記憶體配置，正常 inference Pod 完成，throughput 跟單 Pod MPS r=4 接近。這是單次 OOM 行為展示，不能估算故障率。另注意 MPS 限制按 CUDA client 設定。
-->

---
toc: eBPF 觀測
part: Part 4
---

# eBPF 工具如何觀察每個 Pod？

<div class="flow">
  <div>CUDA workload<br><small>Pod / cgroup</small></div><span>→</span>
  <div>libcuda.so<br><small>uprobe / uretprobe</small></div><span>→</span>
  <div>bpftrace<br><small>每秒聚合</small></div><span>→</span>
  <div>Python parser<br><small>依 Pod 輸出 CSV</small></div>
</div>

| Driver API | 觀測指標 |
|---|---|
| cuLaunchKernel 及其變體 | kernel launch 次數 |
| cuCtx / cuStream / cuEventSynchronize | CPU thread 同步等待時間 |
| cuMemAlloc_v2 / cuMemFree_v2 | 配置請求、成功 bytes、釋放次數 |

<div class="source">自製工具 scripts/12-ebpf-trace.sh、scripts/ebpf_process.py；bpftrace 0.20.2</div>

<!--
[45 秒] 容器掛載的 libcuda.so 與 host 檔案共用，主機 uprobe 就能追蹤各 Pod 的 API 呼叫。以 cgroup ID 對應 Pod，entry 與 return 配對後累計同步等待與 launch 次數。同步巢狀要用最外層時間避免重複。C 實測 smoke 觀察 298、299 次 launch，期望是各 300 次，起始邊界可能漏記；memlimit 捕捉成功 61 次配置、15616 MiB，與 log 一致。
-->

---

# eBPF：Time-slicing 的同步等待隨 Pod 數上升

<img src="/figures/ebpf-sync.png" class="result-chart" alt="Mean sync wait ratio and total launch rate for batch one inference with eBPF enabled">

<div class="result-note">4 Pods：time-slicing 同步等待 69.9%，MPS r=4 為 48.0%，合計 launch 數約為前者的 1.75 倍。</div>
<div class="source">Batch 1，all probes，單輪、Pod 平均；ebpf-matrix-summary-4080s.csv</div>

<!--
[50 秒] exclusive 的同步等待比例約 0.28%，time-slicing 隨 Pod 從一個增加至四個而上升到 69.9%。MPS 在 25% 上限下，單 Pod 就有 40.4% 等待，四 Pod 增到 48.0%。四 Pod 的總 launch rate 由 time-slicing 的約 17.5 萬到 MPS 30.8 萬次每秒。這與吞吐量趨勢一致，反映可觀察的 CPU 等待及 API 活動。同步等待比率是外層同步 API 的累計時間除以觀測時間，不是 GPU 使用率，也無法直接量出 GPU 內的時間片或 kernel 執行時間。eBPF 矩陣每格只有一次。
-->

---

# eBPF 觀測成本

<img src="/figures/ebpf-overhead.png" class="result-chart" alt="Throughput and p99 latency change under sync-only and all-probe tracing">

<div class="result-note">Exclusive batch 1：all probes throughput −15.7%、p99 +19.0%。Sync-only 的 throughput −0.4%、p99 +0.6%。</div>
<div class="source">3 次 paired overhead 平均 ± 樣本標準差；百分比相對同情境 no-probe</div>

<!--
[40 秒] D/C 比較不掛 probe、只掛同步、全掛三種模式。高頻 launch 的 exclusive b1，全掛使吞吐量下降 15.7%，p99 多 19%。只掛同步的成本較低；其他三種情境的吞吐量變化都遠小於這個案例。因此主效能圖使用無 probe 三輪數據，eBPF 矩陣專門解釋 API 行為。數據也提醒 probe 本身可能影響觀察結果。
-->

---
toc: true
---

# 結論

| | Time-slicing | MPS |
|---|---|---|
| 小 batch 吞吐量 | 4 Pods 約等於 exclusive | 4 Pods 提升 72.4% |
| Compute hog（2 Pods） | Victim throughput −4.6% | r=2 +11.5% |
| 記憶體壓力案例 | Victim OOM | r=4 的 victim 完成 |
| 設定取捨 | 共享容易，配額不限制 VRAM | replicas 影響單 Pod 上限與可分配份數 |

<div class="takeaway">

本次 MPS 在多 Pod、小 batch 下取得較高整體吞吐量，並在記憶體壓力案例保護正常 Pod。部署時需依同時執行數量及工作負載選擇 replicas。

</div>

<div class="source">限制　單張 RTX 4080 SUPER、GPU-only workload、eBPF matrix 單輪、記憶體壓力案例單次</div>

<!--
[35 秒] 我們實作了 K8s GPU 共享環境、benchmark 及 eBPF 觀測工具，正式實驗顯示 MPS 在小 batch 的吞吐量更高，且設定的每 client 上限有助於限制記憶體搶占。Time-slicing 較簡單，但需要考慮延遲與 OOM。這些數字來自單張 GPU 和特定工作負載，後續可擴展到其他卡、多種模型及真實服務流量。謝謝。
-->

---

# 附錄：Batch 8 inference 與 training

<img src="/figures/scaling-extra.png" class="result-chart" alt="Total throughput for inference batch eight and training batch thirty-two">

<div class="result-note">4 Pods MPS 相對 exclusive：batch 8 +29.1%，training batch 32 +6.2%。</div>
<div class="source">3 輪平均 ± 樣本標準差；bench-4080s-20261217.csv、supp-4080s-20261218.csv</div>

<!--
備用：正式 RTX 4080 SUPER 數據中 MPS 在 batch 32 和 training 也有小幅增益，這與 5070 Ti 的先期試跑趨勢不同。
-->

---

# 附錄：推論 batch 1 / 32 延遲

<img src="/figures/latency-main.png" class="tall-chart" alt="Mean Pod p50 and worst Pod p99 by Pod count for inference batch one and thirty-two">

<div class="source">每輪 p50 為各 Pod p50 平均，p99 為各 Pod p99 最大值；3 輪平均 ± 樣本標準差</div>

---

# 附錄：Batch 8 inference / training 延遲

<img src="/figures/latency-extra.png" class="tall-chart" alt="Mean Pod p50 and worst Pod p99 by Pod count for inference batch eight and training">

<div class="source">每輪 p50 為各 Pod p50 平均，p99 為各 Pod p99 最大值；3 輪平均 ± 樣本標準差</div>

---

# 參考資料

- [NVIDIA Device Plugin for Kubernetes](https://github.com/NVIDIA/k8s-device-plugin)（repo 固定 v0.17.1）
- [NVIDIA Multi-Process Service](https://docs.nvidia.com/deploy/mps/)
- [NVIDIA MIG Supported GPUs](https://docs.nvidia.com/datacenter/tesla/mig-user-guide/latest/supported-gpus.html)
- [NVIDIA vGPU Supported GPUs](https://docs.nvidia.com/vgpu/gpus-supported-by-vgpu.html)
- [Project-HAMi](https://github.com/Project-HAMi/HAMi)
- [bpftrace](https://github.com/bpftrace/bpftrace)

<div class="note">本組實驗來源及統計方法見 docx/E_exp.md。圖表可透過 scripts/14-plot-results.py 重建。</div>
