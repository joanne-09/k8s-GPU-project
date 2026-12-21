---
theme: default
title: Kubernetes 上的 GPU 共享比較
info: |
  虛擬化技術與應用（11510CS541200）Final Project
  GPU Sharing in Kubernetes: Time-Slicing vs MPS, Observed with eBPF
  講者順序：E → A → B → C → D → E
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
[E｜10 秒] 大家好，我們這組比較 Kubernetes 上讓多個 Pod 共用一張 GPU 的兩種機制，也自己寫了一個 eBPF 工具來看差異從哪裡來。
-->

---

# 目錄

<Toc />

<!--
[E｜5 秒] 我們五個人照分工輪流上台，各自講自己負責的部分。
-->

---
layout: section
toc: 動機與背景
part: Part 1
---

# 動機與背景

<!--
[E｜3 秒] 先講動機。
-->

---

# 一張 GPU 常常用不滿，K8s 卻整張分配

<div class="cards">
<div class="card">

### 現況

Pod 申請 `nvidia.com/gpu: 1` 就獨占整張卡。batch 1 推論這類線上服務，單獨執行時只用到 GPU 的一部分算力。

我們自己的推論 HTTP 服務，合批後每秒處理 400 個請求，GPU 使用率最高也只有 33%。

</div>
<div class="card">

### 三個問題

1. 共用一張 GPU，整體 throughput 能提高嗎？
2. 代價是什麼：延遲、互相干擾、OOM、錯誤擴散？
3. 差異從哪裡來？能不能從每個 Pod 觀察到？

</div>
</div>

<div class="takeaway">

我們在同一張 GPU 上分別開 time-slicing 和 MPS，量效能和隔離性，再用自己寫的 eBPF 工具看差異從哪來。

</div>

<div class="source">實測　RTX 4080 SUPER，單一 Pod ResNet-18 推論服務，每秒送 100–1,600 個請求；results/dynamic-batching-20261221-181450/</div>

<!--
[E｜35 秒] K8s 的 GPU 是整張分配的。小 batch 的推論用不滿一張卡，剩下的算力就浪費了。我們自己做了一個推論服務來測：把請求合批後，每秒能處理 400 個請求，但 GPU 使用率最高也只有 33%。所以我們想回答三個問題：共用能不能提高整張卡的吞吐量、代價是什麼、差異從哪裡來。後面就照這三個問題講。

（備用）被問到「第 12 頁說使用率看不出算力，為什麼這裡拿使用率當證據」：使用率算的是 GPU 上有 kernel 在跑的時間，kernel 再小也算，所以只會把 GPU 算得比實際忙。33% 表示至少三分之二的時間 GPU 上一個 kernel 都沒有。
-->

---

# 在 GeForce 卡上能比較哪些 GPU 共享方式

| 技術 | 怎麼分享 GPU | 本專題 |
|---|---|---|
| MIG | 硬體切分算力與記憶體 | RTX 4080 SUPER 不在支援清單 |
| NVIDIA vGPU | 把虛擬 GPU 提供給 VM | 需要相容 GPU、hypervisor 與軟體授權 |
| **Time-slicing** | 多個 Pod 輪流使用 GPU | **比較** |
| **MPS** | 多個 process 經 MPS server 共用 GPU，kernel 可同時執行 | **比較** |
| HAMi | 攔截 CUDA API，限制每個 Pod 的記憶體與算力 | 未納入 |

<div class="takeaway">

GeForce 卡加上原生 Linux 的 K8s，能用的是 NVIDIA device plugin 提供的 time-slicing 與 MPS。

</div>

<div class="source">來源　NVIDIA MIG / vGPU 支援清單、k8s-device-plugin。對應課程：GPU virtualization、Container、Kubernetes、eBPF</div>

<!--
[E｜33 秒] 課堂上介紹過幾種 GPU 虛擬化。MIG 是硬體切分，但我們用的 GeForce 卡不支援。vGPU 是給 VM 用的，需要授權。HAMi 我們沒有完成安裝驗證，這次沒放進來。剩下能比的就是 device plugin 內建的 time-slicing 和 MPS。接下來請 A 講這兩種在 K8s 上怎麼設定。
-->

---
layout: section
toc: 共享機制與環境
part: Part 2
---

# 共享機制與環境

<!--
[A｜3 秒] 換 A 上台。
-->

---

# 同樣設 replicas = 4，兩種機制的意思不一樣

<div class="cols">
<div>

### Time-slicing

- K8s 看到 4 份 `nvidia.com/gpu`，可排 4 個 Pod
- 只是排程配額：不切算力，也不限記憶體
- 各 Pod 輪流使用 GPU
- 單一 Pod 實測可配置 14,848 MiB（幾乎整張卡）

</div>
<div>

### MPS

- MPS daemon 依 replicas 設定每個 client 的上限：

```
set_default_active_thread_percentage 25
set_default_device_pinned_mem_limit 0 4094M
```

- 只跑 1 個 Pod 也受限，實測可配置 3,840 MiB
- r=2 時上限為 50%，實測可配置 7,936 MiB

</div>
</div>

<div class="takeaway">

所以我們比的其實是「有上限的 MPS」和「沒有上限的 time-slicing」。為了分開看機制和上限各自的影響，另外加做 MPS r=2。

</div>

<div class="source">RTX 4080 SUPER 環境驗收（12/17），cuda/memlimit.cu；results/acceptance-4080s/</div>

<!--
[A｜45 秒] device plugin 用同一個 replicas 參數設定兩種機制，但意思不一樣。time-slicing 的 replicas 只是讓 K8s 能排 4 個 Pod，不切算力也不限記憶體，一個 Pod 就能配置整張卡。MPS 的 daemon 會依 replicas 自動設定每個 client 的上限，r=4 就是 25% 的 active thread 和約 4 GiB 記憶體，而且只跑一個 Pod 也受限。這是建環境時才發現的，所以後面的實驗多加了 r=2 的對照組。
-->

---

# 怎麼確認 Pod 真的在用 MPS

<div class="cols">
<div>

| 模式 | 可分配份數 | 驗收結果 |
|---|---:|---|
| Exclusive | 1 | CUDA 測試通過 |
| Time-slicing | 4 | 4 個 Pod 同時執行 30 秒 |
| MPS r=4 | 4 | 4 個 ACTIVE client |
| MPS r=2 | 2 | 2 個 ACTIVE client |

</div>
<div>

MPS 生效的三個證據：

1. MPS server log 出現 `client ... is ACTIVE`
2. Pod 內有 `CUDA_MPS_PIPE_DIRECTORY`
3. `nvidia-smi` 的程序類型是 `M+C`，time-slicing 則是 `C`

</div>
</div>

<div class="note">

原本用 `get_client_list` 查 client，但 client 在別的 PID namespace，在容器環境一律回傳空白。

</div>

<div class="source">K3s v1.32.5、NVIDIA device plugin 0.17.1，照 README 與 scripts/01–07 可重建。GPU 為 RTX 4080 SUPER 16 GB（Driver 580.196.07）；results/acceptance-4080s/</div>

<!--
[A｜45 秒] 環境是單節點 K3s 加 NVIDIA device plugin，用腳本在四種模式間切換，四種都通過驗收。比較麻煩的是確認 MPS 真的有生效：分到 slot、CUDA 能跑都不算數。官方的 get_client_list 在容器裡永遠是空的，因為 client 在別的 PID namespace。我們改用三個證據：server log 的 ACTIVE client、Pod 內注入的 MPS 環境變數，以及 nvidia-smi 的 M+C 程序類型。正式數據在 4080 SUPER 上量。接著換 B 講 workload 和量測方法。

（備用）切換模式時新的 plugin 還沒註冊就開始檢查、兩個 DaemonSet 的 selector 相同等問題，都已在腳本中修正。
-->

---
layout: section
toc: 方法與效能
part: Part 3
---

# 方法與效能

<!--
[B｜3 秒] 換 B 上台。
-->

---

# Workload 與量測方法

<div class="cols">
<div>

| Workload（ResNet-18、hog） | 用途 |
|---|---|
| 推論 batch 1 / 8 | 用不滿 GPU（像線上服務） |
| 推論 batch 32、訓練 batch 32 | 接近用滿 GPU |
| hog：不停做 4096×4096 矩陣乘法 | 算力隔離 |
| hog：佔住 15,000 MiB | 記憶體隔離 |
| 補充：推論 batch 16，FP32 / FP16 | 擴展性、使用率 |
| 補充：推論 HTTP 服務 | 實際請求下的使用率 |

</div>
<div>

- 主實驗：fp32，資料預先放在 GPU，只量 GPU 運算
- 各 Pod 暖機後，等共同時間 `START_AT` 再量 30 秒
- 合計 throughput 加總所有 Pod；p50 取 Pod 平均，p99 取最慢的 Pod
- 49 種情境 × 3 次 = 147 次有效實驗；補充實驗各 3 次

</div>
</div>

<div class="takeaway">

試跑後補了兩組：batch 32 單獨就用滿 GPU，所以加 batch 1、8；MPS r=4 有 25% 上限，所以加 r=2 對照組。

</div>

<div class="source">workload/bench.py、scripts/08–11；正式數據由 C 在 RTX 4080 SUPER 執行（12/17–18，補充實驗 12/21），每格 3 次平均 ± 樣本標準差</div>

<!--
[B｜50 秒] 我們用 ResNet-18，資料預先放在 GPU 上，只量 GPU 運算。推論 batch 1 和 8 代表用不滿 GPU 的線上服務，batch 32 和訓練接近用滿。hog 用來測隔離性。多個 Pod 啟動時間不同，所以每個 Pod 先暖機，再等同一個時間點一起開始量 30 秒。試跑時發現 batch 32 單獨就用滿 GPU，證明不了共用的好處，所以補了小 batch；也補了 A 提到的 r=2 對照組。最後兩列是補充實驗：batch 16 的 FP32 和 FP16，以及一個推論 HTTP 服務，用來檢查使用率。
-->

---

# Baseline：放進容器和 K8s 幾乎不會變慢

<img src="/figures/baseline.png" class="result-chart" alt="Bare metal, Docker and exclusive throughput relative to bare metal">

<div class="result-note">K8s exclusive 相對 bare metal：batch 1 低 1.7%，其餘 workload 差距小於 0.2%。</div>
<div class="source">RTX 4080 SUPER，3 次平均 ± 樣本標準差；bench-4080s-20261217.csv</div>

<!--
[B｜30 秒] 同一個 workload 在 bare metal、Docker 和 K8s 獨占模式下跑，以 bare metal 為 100%。差距幾乎都在 0.2% 以內，只有 batch 1 低 1.7%。所以容器化本身不是問題，後面都用 K8s exclusive 當基準。
-->

---

# 共用 GPU 後，只有 MPS 的合計吞吐量變高

<img src="/figures/scaling-main.png" class="result-chart" style="max-height: 214px" alt="Total inference throughput by number of concurrent pods for batch one and thirty-two">

| 4 Pods，相對 exclusive | 推論 b1 | 推論 b8 | 推論 b16 | 推論 b32 | 訓練 b32 | b1 每 Pod p50 |
|---|---:|---:|---:|---:|---:|---:|
| Time-slicing | −1.0% | −3.7% | −5.1% | −6.4% | −6.0% | 0.54 → 2.20 ms |
| MPS r=4 | **+72.4%** | **+29.1%** | 未測 | **+7.7%** | **+6.2%** | 0.54 → 1.26 ms |

<div class="result-note">4 Pods 時兩種的 nvidia-smi 使用率都約 98%，但只有 MPS 跑得更多；b16 單一 Pod 已 98%，改 FP16 還快 56%。</div>
<div class="source">前五欄為合計 throughput 變化，基準為同 workload 的 exclusive 1 Pod，3 次平均。b16、FP16 為補充實驗，FP16 只量速度。使用率為 nvidia-smi 整卡取樣。benchmark-summary.csv、results/exploratory-optimization-20261221-175843/、results/gpu-utilization-analysis/</div>

<!--
[B｜60 秒] 這頁回答第一個問題。batch 1 時，time-slicing 不論幾個 Pod，合計都和獨占一樣，只是大家平分；MPS 讓多個 Pod 的 kernel 同時執行，4 個 Pod 合計多了 72%。表格整理 4 個 Pod 的結果：batch 越大，GPU 本來就越滿，MPS 多出來的就越少，batch 32 和訓練只多 6% 到 8%；time-slicing 全部略降，補測的 batch 16 也一樣少 5%。延遲的部分，time-slicing 每個 Pod 的 p50 從 0.54 ms 變成 2.2 ms，大約 4 倍，因為要輪流；MPS 是 1.26 ms。另外，nvidia-smi 的使用率在 4 個 Pod 時兩種機制都接近 100%，但只有 MPS 真的跑得更多。〔超時可刪〕batch 16 單一 Pod 時使用率也已經 98%，但改用 FP16 還能快 56%。所以這個指標只看有沒有 kernel 在跑，不代表算力用滿。不過 MPS 有上限，上限怎麼設、隔離性怎麼樣，交給 C。
-->

---
layout: section
toc: 上限設定與隔離性
part: Part 4
---

# 上限設定與隔離性

<!--
[C｜3 秒] 換 C 上台。
-->

---

# MPS 的 replicas 要配合實際 Pod 數

| Batch 1 推論 | 合計 throughput（images/s） | 相對 exclusive | 每 Pod p50（ms） |
|---|---:|---:|---:|
| Exclusive，1 Pod | 1,834 | 100% | 0.54 |
| MPS r=4，1 Pod | 931 | 51% | 1.07 |
| MPS r=2，1 Pod | 1,457 | 79% | 0.69 |
| Time-slicing，2 Pods | 1,812 | 99% | 1.10 |
| MPS r=4，2 Pods | 1,772 | 97% | 1.13 |
| **MPS r=2，2 Pods** | **2,671** | **146%** | **0.75** |

<div class="takeaway">

同樣 2 個 Pod，r=2 比 r=4 高 50.8%。replicas 設太大，Pod 少時浪費算力；設太小，能排程的 Pod 變少。

</div>

<div class="source">RTX 4080 SUPER，3 次平均；benchmark-summary.csv</div>

<!--
[C｜35 秒] 正式數據是我在 4080 SUPER 上跑的，共 147 次。先看 MPS 的上限。r=4 只跑一個 Pod 時，只有獨占的一半。同樣兩個 Pod，r=4 合計跟 time-slicing 差不多，換成 r=2 就高了 50.8%，延遲也最低。所以 replicas 應該設成實際同時執行的 Pod 數。
-->

---

# 算力 hog 只拖慢 time-slicing 的鄰居

<img src="/figures/compute-isolation.png" class="result-chart" alt="Victim throughput and worst p99 latency when all Pods run inference or one Pod is a compute hog">

<div class="result-note">2 Pods 時鄰居的 throughput：time-slicing −4.6%，MPS r=4 +2.8%，MPS r=2 +11.5%。</div>
<div class="source">ResNet-18 推論 batch 32；同模式、同 Pod 數，比較鄰居是正常 Pod 或 hog；3 次平均 ± 樣本標準差</div>

<!--
[C｜35 秒] 第二個問題是隔離性。我們把其中一個 Pod 換成不停做矩陣乘法的 hog，只看其他推論 Pod。time-slicing 下 hog 照樣分走它的時間片，鄰居變慢。MPS 下 hog 被鎖在自己的上限內，鄰居沒有變慢，甚至更快，可能是矩陣乘法和 ResNet-18 比較容易同時執行，這點還需要更多 workload 才能確認。
-->

---

# time-slicing 的鄰居 OOM，MPS 的鄰居跟著出錯

記憶體：hog 嘗試佔用 15,000 MiB，另一個 Pod 執行推論 batch 32。錯誤：一個 Pod 跑 20 秒後寫入 null 指標，另一個 Pod 持續執行小 kernel。

| | Time-slicing | MPS r=4 |
|---|---|---|
| 記憶體 hog 本身 | 完成，持有 15,200 MiB 約 40 秒 | CUDA OOM（每 client 上限約 4 GiB） |
| 記憶體 hog 的鄰居 | **CUDA OOM**，配置 98 MiB 時只剩 21–88 MiB | **正常完成**，2,438–2,442 images/s |
| 3 次中鄰居 OOM 的次數 | **3 / 3** | **0 / 3** |
| 發生致命錯誤的 Pod 的鄰居 | **不受影響**，3 次都跑完 60 秒 | **跟著出錯**，3 次都在 1 ms 內收到 `illegal memory access` |

<div class="takeaway">

MPS 的記憶體上限保護了正常的 Pod，throughput 與單獨執行時（2,439 images/s）相同。但 MPS 的 client 共用同一個 server，一個 Pod 的致命錯誤會讓鄰居一起失敗；time-slicing 的鄰居不受影響。

</div>

<div class="source">記憶體與錯誤各 3 次。兩種模式的錯誤都留下 Xid 31；MPS server log 記錄 fatal GPU error，未重啟 daemon 即恢復。對照 NVIDIA MPS 文件〈When to Use MPS〉。results/memory-isolation-4080s.csv、results/fault-isolation-4080s.csv、cuda/fault.cu</div>

<!--
[C｜40 秒] 記憶體更明顯。time-slicing 下 hog 吃掉 15 GB，鄰居要 98 MB 時只剩不到 100 MB，直接 OOM。MPS 下是 hog 自己先 OOM，鄰居正常完成，速度和單獨跑一樣。三次結果都一樣。但 MPS 也有代價：我們讓一個 Pod 故意寫入非法位址。time-slicing 的鄰居照常跑完；MPS 的鄰居在 1 毫秒內收到同樣的 illegal memory access 錯誤，三次都是。NVIDIA 的文件也有寫：MPS 的 client 共用一個 server，一個 client 的致命錯誤會影響同一張 GPU 上的其他 client。MPS server 之後自己恢復，新的 Pod 可以正常執行。這些差異是怎麼來的，接下來 D 用 eBPF 來看。
-->

---
layout: section
toc: eBPF 觀測
part: Part 5
---

# eBPF 觀測

<!--
[D｜3 秒] 換 D 上台。
-->

---

# 我們寫的 eBPF 工具，依 Pod 記錄 CUDA 呼叫

<div class="flow">
  <div>CUDA workload<br><small>Pod / cgroup</small></div><span>→</span>
  <div>libcuda.so<br><small>主機與容器同一個檔案</small></div><span>→</span>
  <div>bpftrace<br><small>uprobe，每秒聚合</small></div><span>→</span>
  <div>Python parser<br><small>依 Pod 輸出 CSV</small></div>
</div>

| 掛載的 Driver API | 觀測指標 |
|---|---|
| `cuCtx` / `cuStream` / `cuEventSynchronize` | 同步等待：CPU 等 GPU 做完的時間 |
| `cuLaunchKernel` 及其變體 | kernel launch 次數 |
| `cuMemAlloc_v2` / `cuMemFree_v2` | 配置與釋放的記憶體 |

<div class="note">

只量 launch 不夠：launch 是非同步的，GPU 被佔用時照樣立刻回傳，等待時間出現在同步呼叫上。

</div>

<div class="source">scripts/12-ebpf-trace.sh、scripts/ebpf_process.py，bpftrace 0.20.2。驗證：smoke 每 Pod 300 次 launch，量到 298 / 299 次；memlimit 61 次配置共 15,616 MiB，與 Pod log 一致</div>

<!--
[D｜40 秒] 容器裡的 libcuda.so 和主機是同一個檔案，所以在主機掛 uprobe 就能看到所有 Pod 的 CUDA 呼叫，再用 cgroup ID 對應到 Pod，不用改 workload。一開始只想掛 cuLaunchKernel，但 launch 是非同步的，GPU 忙的時候它照樣馬上回傳，所以加掛同步函式，量 CPU 等 GPU 的時間。我們用 smoke 和 memlimit 驗證過計數和配置量。
-->

---

# Time-slicing 的 Pod 大多時間在等 GPU

<img src="/figures/ebpf-sync.png" class="result-chart" style="max-height: 280px" alt="Mean sync wait ratio and total launch rate for batch one inference with eBPF enabled">

<div class="result-note">Batch 1、4 Pods：同步等待 time-slicing 75.1%、MPS r=4 57.4%（exclusive 4.6%）；MPS 的合計 launch 數是 1.75 倍。</div>
<div class="source">Batch 1，Pod 平均。同步等待：sync-only，3 次平均 ± 樣本標準差（皆 ≤ 1 個百分點），results/ebpf-sync-summary-4080s.csv。Launch 數：all probes 單輪，results/ebpf-matrix-summary-4080s.csv</div>

<!--
[D｜40 秒] 這頁回答第三個問題。同步等待比例是 CPU 停在同步呼叫的時間占觀測時間的比例，這裡用只掛同步、幾乎沒有成本的模式跑了三次。獨占時只有 5%；time-slicing 從 1 個到 4 個 Pod 升到 75%，因為大家輪流用 GPU，每個 Pod 大部分時間在排隊。MPS 等待較少，合計 launch 數是 1.75 倍，跟吞吐量變高對得上。限制是 eBPF 只看得到 CPU 端的 API，看不到 GPU 內部的時間片切換。

（備用）全部掛 probe 時的等待比例比較低（time-slicing 69.9%、MPS 48.0%、exclusive 0.3%），因為每次 launch 都多了 probe 成本，CPU 變慢，等 GPU 的時間就變少。所以同步等待改用 sync-only 量，launch 數只能用全部掛的那一輪。
-->

---

# 全部掛 probe 慢 15.7%，只掛同步不到 1%

<img src="/figures/ebpf-overhead.png" class="result-chart" alt="Throughput and p99 latency change under sync-only and all-probe tracing">

<div class="result-note">Exclusive batch 1：all probes 的 throughput −15.7%、p99 +19.0%；sync-only 的 throughput −0.4%、p99 +0.6%。</div>
<div class="source">3 次 paired overhead 平均 ± 樣本標準差；百分比相對同情境不掛 probe</div>

<!--
[D｜20 秒] 工具本身也有成本。每秒十幾萬次 launch 的 batch 1，全部掛會掉 15.7%；只掛同步不到 1%。所以效能數據都用不掛 probe 的那三輪；上一頁的同步等待另外用只掛同步的模式跑三輪，只有 launch 數用全部掛的單輪。最後請 E 總結。
-->

---
toc: 結論
---

# 結論

| 問題 | Time-slicing | MPS |
|---|---|---|
| 共用能提高 throughput 嗎？ | 不能，只是平分（batch 1、4 Pods −1.0%） | 能，batch 1、4 Pods +72.4% |
| 代價：延遲 | 每 Pod p50 約 ×4（4 Pods） | 每 Pod p50 約 ×2.3（4 Pods） |
| 代價：算力與記憶體隔離 | 鄰居被 hog 拖慢，記憶體被吃光時 OOM（3 / 3） | 依 replicas 限制算力與記憶體，鄰居 OOM 0 / 3 |
| 代價：錯誤隔離 | 一個 Pod 出錯，鄰居照常完成（3 / 3） | 一個 Pod 出錯，鄰居跟著失敗（3 / 3） |
| 差異從哪來（eBPF） | 4 Pods 同步等待 75.1% | 同步等待 57.4%，launch 數 1.75 倍 |

<div class="takeaway">

小 batch、多 Pod 的推論選 MPS，replicas 設成實際同時執行的 Pod 數，並只讓可以一起失敗的 workload 共用一張卡。Time-slicing 設定簡單，單一 Pod 時能用整張卡，但 Pod 一多延遲就變高，記憶體也可能被鄰居吃光而 OOM。

</div>

<div class="source">限制　單張 RTX 4080 SUPER、ResNet-18 fp32 GPU-only workload；eBPF 的 launch 數只跑一輪；eBPF 看不到 GPU 內部的時間片與 kernel 執行時間</div>

<!--
[E｜50 秒] 回到開頭的三個問題。第一，只有 MPS 能把用不滿的算力拿來用，batch 1 多 72%；time-slicing 只是平分。第二，time-slicing 的代價是延遲隨 Pod 數增加，而且沒有算力和記憶體隔離；MPS 的代價是上限要設對，而且一個 Pod 發生致命錯誤，同一張卡上的鄰居會一起失敗，time-slicing 則不會。第三，eBPF 看到 time-slicing 4 個 Pod 時，每個 Pod 有 75% 的時間在等 GPU。所以小 batch、多 Pod 的推論建議用 MPS，replicas 依實際 Pod 數設定，並只讓可以一起失敗的 workload 共用一張卡。謝謝大家。
-->
