# E：分析、圖表與報告

日期：2026-12-19
基礎版本：`1794c07`（C 的 RTX 4080 SUPER 實驗結果已合併）

## 1. 交付物

| 路徑 | 內容 |
|---|---|
| `scripts/14-plot-results.py` | 從 B/C 的 CSV 計算各情境平均、樣本標準差，輸出 8 張圖表 |
| `slides/public/figures/` | 繪圖結果和完整的 `benchmark-summary.csv` |
| `slides/slides.md` | 16 頁報告主體、4 頁附錄及逐頁講者備註 |
| `slides/style.css` | 沿用原白底襯線樣式，新增實驗圖表與來源區塊 |

GPU 主機由 A/C/D 操作。E 的分析與繪圖在本機離線執行。

## 2. 資料與統計

正式效能使用 2026-12-17 至 12-18 的 RTX 4080 SUPER 16 GB 主機數據（Ubuntu 24.04.5，Driver 580.196.07）。RTX 5070 Ti 的 12/11 pilot 只作先期驗證。

| 輸入 | 用途 |
|---|---|
| `results/bench-4080s-20261217.csv` | 270 列、正式無 probe benchmark |
| `results/supp-4080s-20261218.csv` | 12 列、補 MPS r=2 的 1 Pod |
| `results/summary-4080s.csv` | C 提供的 49 格彙整，用於交叉檢查 |
| `results/memory-isolation-4080s.csv` | 記憶體 hog 單次展示 |
| `results/ebpf-matrix-summary-4080s.csv` | all-probe 單輪 eBPF 情境摘要 |
| `results/ebpf/20261218-140946-overhead/overhead.csv` | 三輪 paired overhead |

### 彙整方法

1. 腳本依 B 的 CSV 列順序及 `pod_index` 辨識每輪實驗，每輪包含 `n_workloads` 列。發現 `late_start=1` 即排除該輪，讓合計吞吐量仍代表實際完整 Pod 數。
2. 每輪 throughput 為該輪 inference 或 training Pods 的吞吐量加總。隔離性情境另記被干擾 Pod 的每 Pod 平均 throughput。hog 的 matmuls/s 保持獨立。
3. 每輪 p50 為各測試 Pod 的 p50 平均，p99 為各測試 Pod 的 p99 最大值，代表最慢 Pod 的尾端延遲。這兩個量來自各 Pod 的統計摘要，沒有合併逐次 latency 樣本。
4. 以每輪結果為統計單位計算跨輪平均與樣本標準差（SD, ddof=1）。只有一輪的 SD 留空。所有正式 benchmark 282 列皆為 late_start=0，共 147 次有效實驗、49 種情境，每種 3 次。
5. 正式 benchmark 結果與 C 的原彙整 CSV 逐欄比較到來源的四捨五入精度。相對效能以同 workload/batch 的 exclusive 1 Pod 為基準。Baseline 另外以 bare metal 為 100%。
6. eBPF `sync_wait_ratio` 是觀測區間內的外層同步 API 等待時間 / elapsed，圖上取各測試 Pod 的平均。Launch rate 是每秒 Driver API launch 次數加總。單輪 eBPF 矩陣圖無 SD，overhead 圖讀取原三輪 paired mean ± SD。

## 3. 正式實驗結果

### 3.1 Baseline

| Workload | Bare metal | Docker | K8s exclusive |
|---|---:|---:|---:|
| Inference batch 1 | 1,865.2 | 1,835.3 | 1,834.3 |
| Inference batch 8 | 5,582.3 | 5,576.3 | 5,581.6 |
| Inference batch 32 | 6,275.4 | 6,279.9 | 6,283.7 |
| Training batch 32 | 1,735.9 | 1,737.1 | 1,737.0 |

單位皆為 images/s，三輪平均。K8s b1 相對 bare metal 約 −1.7%，其他三種差異在 0.2% 內，因此後續比較以 exclusive 為基準。圖表：`baseline.png`。

### 3.2 擴展性

以下為正式合計吞吐量（images/s）。

| 情境 | Inference b1 | Inference b8 | Inference b32 | Training b32 |
|---|---:|---:|---:|---:|
| Exclusive 1 Pod | 1,834.3 | 5,581.6 | 6,283.7 | 1,737.0 |
| Time-slicing 2 Pods | 1,812.4 | 5,373.8 | 5,883.4 | 1,633.2 |
| Time-slicing 4 Pods | 1,816.0 | 5,372.7 | 5,880.9 | 1,633.6 |
| MPS r=4，4 Pods | 3,161.8 | 7,205.6 | 6,768.5 | 1,844.2 |
| MPS r=2，2 Pods | 2,671.2 | 6,988.5 | 6,837.1 | 1,855.1 |

- MPS r=4、4 Pods 在 b1 取得 +72.4%，b8 +29.1%，b32 +7.7%，training +6.2%。Time-slicing 的合計吞吐量大致持平或下降。
- MPS r=2 與 r=4 同樣跑 2 Pods、batch 1，r=2 合計 throughput 比 r=4 高約 50.8%（2,671.2 vs 1,771.6），顯示 replicas 對結果有重要影響。
- B 的 5070 Ti 試跑顯示 b32 MPS 較慢。正式 4080 SUPER 上 b32 MPS 有小幅提升。不同硬體、試跑條件與重複數均可能影響結果，目前資料無法辨別各因素的單獨影響。

圖表：`scaling-main.png`、`scaling-extra.png`、`latency-main.png`、`latency-extra.png`。完整平均與 SD 見 `slides/public/figures/benchmark-summary.csv`。

### 3.3 算力及記憶體隔離

每個情境內比較一個 hog 替換一個正常 inference Pod 前後，victim 的平均 throughput：

| 模式 | 2 Pods | 4 Pods |
|---|---:|---:|
| Time-slicing | −4.6% | −2.0% |
| MPS r=4 | +2.8% | +11.5% |
| MPS r=2 | +11.5% | — |

Time-slicing 有 hog 時，victim 延遲上升。MPS 的 compute hog 案例中 victim 維持或提升效能，可能和兩種工作負載的 kernel 並行及 SM cap 有關，仍要更多 workload 才能推廣。

在 15,000 MiB hog 單次記憶體測試中，time-slicing 的 hog 持有 15,200 MiB，victim 配置 98 MiB 時 CUDA OOM。MPS r=4 使 hog 先 CUDA OOM，victim 正常完成（2,438.38 images/s，對照單 Pod MPS 約 2,439.4）。該上限由 device plugin 的 MPS client 設定提供。

圖表：`compute-isolation.png`；記憶體結果以投影片上的表格呈現。

### 3.4 eBPF 觀測

C 在 GPU 主機使用 bpftrace 0.20.2 實測 D 的工具。Smoke 的兩個 Pod 量到 298 / 299 次 launch（程式各 300 次，追蹤邊界存在少量漏記），memlimit 紀錄 61 次成功配置，共 15,616 MiB，與 Pod log 一致。

Batch 1 inference、all probes 單輪摘要：

| 情境 | 平均同步等待比例 | 平均同步 API latency（µs） | 合計 launch/s |
|---|---:|---:|---:|
| Exclusive 1 Pod | 0.28% | 1.9 | 150,111 |
| Time-slicing 2 Pods | 39.97% | 448.2 | 174,726 |
| Time-slicing 4 Pods | 69.89% | 1,561.1 | 175,482 |
| MPS r=4，1 Pod | 40.42% | 437.7 | 90,513 |
| MPS r=4，4 Pods | 47.98% | 610.5 | 307,885 |
| MPS r=2，2 Pods | 14.97% | 117.7 | 249,307 |

Time-slicing 4 Pods 的超額等待比例為 69.89 − 0.28 = 69.61 個百分點。MPS r=4 在 4 Pods 為 47.70 個百分點，等待較少，合計 launch rate 更大，與無 probe benchmark 的 throughput 趨勢相符。MPS r=4 單 Pod 的等待較高也反映 25% 上限的影響。這些指標描述 CPU 端 API 活動與等待，工具的觀測範圍無法直接量出 GPU kernel 的實際執行時間或 GPU 時間片切換。

### 3.5 eBPF overhead

Exclusive batch 1 為 overhead 最明顯的情境，all probes 相對無 probe：

- Throughput −15.75%（SD 0.96 個百分點）
- p50 +18.82%（SD 1.47 個百分點）
- p99 +19.01%（SD 0.79 個百分點）

Sync-only 的 throughput −0.44%、p50 +0.44%、p99 +0.59%。其他三個情境的 throughput 變化幅度均小於 0.1%。因此性能結論使用無 probe 數據，eBPF 指標用來補充對同步等待及 API 活動的解讀。圖表：`ebpf-sync.png`、`ebpf-overhead.png`。

## 4. 背景知識與課程連結

- Kubernetes device plugin 提供 extended resource，在 time-slicing 模式讓多個 Pod 排程到同張 GPU，MPS 模式則由控制服務管理 client，支援 kernel 並行與資源上限。專案中的 r=4 / r=2 分別配置 active thread 25% / 50%，以及每 client 約 4 / 8 GiB。Active thread percentage 是可用執行資源的上限，實際資源會依工作負載使用。
- MIG 可在支援 GPU 上建立硬體級算力與記憶體分割。NVIDIA 的支援清單沒有本組使用的 GeForce RTX 4080 SUPER、5070 Ti。
- NVIDIA vGPU 透過相容 GPU 與 hypervisor 讓 VM 取得虛擬 GPU，部署還需適用的 vGPU 軟體授權。本專題的部署層次是原生 Linux 上的 K8s 容器。
- HAMi 支援 K8s 的細粒度 GPU 共享及記憶體配額。本版本沒有 HAMi 安裝驗證或 benchmark 資料，正式比較涵蓋 time-slicing 與 MPS。
- 對應課程 GPU virtualization、container、Kubernetes、cloud data center 與 eBPF。

參考資料：[NVIDIA device plugin](https://github.com/NVIDIA/k8s-device-plugin)、[MPS](https://docs.nvidia.com/deploy/mps/)、[MIG supported GPUs](https://docs.nvidia.com/datacenter/tesla/mig-user-guide/latest/supported-gpus.html)、[vGPU supported GPUs](https://docs.nvidia.com/vgpu/gpus-supported-by-vgpu.html)、[vGPU Licensing Guide](https://docs.nvidia.com/vgpu/support/packaging-pricing-licensing-guide/overview-guide)、[HAMi](https://github.com/Project-HAMi/HAMi)、[bpftrace](https://github.com/bpftrace/bpftrace)。

## 5. 報告流程與限制

Slidev 的講者備註含逐頁講稿，主體第 1–16 頁約 9 分 30 秒，留給換頁及交接約 30 秒。第 17–20 頁為附錄與參考資料，供提問時使用。

正式結果來自單台 RTX 4080 SUPER、GPU-only ResNet-18 workload。不能直接推論端到端服務延遲、其他 GPU 或模型。記憶體 OOM 與 eBPF 矩陣皆為單輪案例。eBPF 的 histogram percentile 為 bucket 上界估值，同步等待也包括執行完成所需時間。簡報沒有使用假數據。

## 6. 重新產生圖表

Python 3.9+、matplotlib。由 repo 根目錄執行：

```bash
python -m pip install matplotlib
python scripts/14-plot-results.py
```

正式輸出位於 `slides/public/figures/`。若要用先期試跑驗證腳本，可輸出到不同資料夾：

```bash
python scripts/14-plot-results.py --bench results/pilot-20261211.csv --benchmark-only --out pilot-figures
```

Slidev 預覽與 PDF 匯出見 [slides/README.md](../slides/README.md)。
