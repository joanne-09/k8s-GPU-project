# Final Project：Kubernetes 上的 GPU 共享比較

英文題目：GPU Sharing in Kubernetes: Time-Slicing vs MPS, Observed with eBPF

課程：虛擬化技術與應用（11510CS541200）

組員：5 人（A、B、C、D、E）

硬體：至少 1 台 Linux GPU 主機（目前確定有 RTX 5070 Ti，16GB VRAM），實際台數待確認，見 4.1

## 1. 評分方式（取自 eeclass 公告的表單說明）

1. 難度 50%：要有實作和實驗。
2. 完成度 30%。
3. 報告清楚程度與時間控制 20%：每組 10 分鐘。

報告排在 12/8、12/15、12/22 這三週，規劃時以最早的 12/8 為準。

## 2. 要做什麼

一張 GPU 常常用不滿，Kubernetes 預設卻一次分配整張卡。本專題在 K8s 上設定兩種讓多個 container 共用一張 GPU 的機制，比較它們的效能和隔離性，再自己寫一個 eBPF 小工具，觀察每個 container 實際怎麼使用 GPU，用來解釋實驗結果。

### 2.1 比較的 GPU 共享機制

| 機制 | 原理 |
|---|---|
| Time-slicing | 多個 container 輪流使用 GPU |
| MPS | 多個 process 共用同一個 GPU context，kernel 可以同時執行 |
| HAMi（能跑才加） | 攔截 CUDA API，限制每個 container 能用的記憶體和算力 |

HAMi 對 5070 Ti 這種新架構的支援還不確定，第一週試裝，不行就只比前兩種。

### 2.2 實驗

1. Baseline：同一個 workload 分別在 bare metal 和 container 上跑，看容器化有沒有 overhead。
2. 擴展性：同一張 GPU 同時跑 1、2、4 個 workload，比較兩種機制的 throughput 和 latency。
3. 隔離性：其中一個 container 故意吃滿 GPU，看其他 container 受多少影響。

Workload 使用小模型，例如 ResNet-18 的 inference 與短時間 training，以免超過 16GB VRAM。

### 2.3 自己實作的部分：eBPF GPU 觀測工具

1. 用 bcc（Python）或 bpftrace 寫 uprobe，掛在 `libcuda.so` 的 `cuLaunchKernel`、`cuMemAlloc` 等函式上。
2. 依 container（cgroup）統計 kernel launch 次數、GPU 記憶體配置量和呼叫延遲。
3. 在 2.2 的實驗中一起執行，用數據說明兩種機制的差異來源，例如 time-slicing 下 kernel 延遲的變化。
4. 附帶量測這個工具本身的 overhead。

## 3. 對應的課程主題

| 本專題的部分 | 對應課程主題 |
|---|---|
| Time-slicing、MPS、HAMi | GPU virtualization（Virtual Machine 單元） |
| 容器化 workload、bare metal 與 container 比較 | Container（10/20） |
| 在 K8s 上部署與分配 GPU | Orchestration / Kubernetes（10/27、11/3），延續 HW2 Podman & Kubernetes |
| 多個使用者共用 GPU 以提高使用率 | Cloud Computing、Modern Data Center、PaaS |
| eBPF 觀測工具 | eBPF（11/10、11/24、12/1） |

## 4. 分工

每個人負責一個獨立的工作包，只透過「交付物」銜接，不需要等別人做完才能開始。

| 成員 | 工作包 | 交付物 | 需要 GPU 主機嗎 |
|---|---|---|---|
| A | 環境：K8s、NVIDIA device plugin，以及 time-slicing、MPS 的設定 | 安裝步驟文件與設定檔，讓其他人照著做就能重建環境 | 需要 |
| B | Workload 與量測腳本：把 workload 容器化，寫輸出 throughput、latency 的腳本 | workload 映像檔與量測腳本，結果輸出成 CSV | 開發時不用，最後在主機上測 |
| C | 實驗：照 A 的環境、用 B 的腳本執行 2.2 的實驗，並試裝 HAMi | 實驗原始數據（CSV） | 需要 |
| D | eBPF 工具（2.3） | 工具程式碼與 overhead 數據 | 開發時用任一 Linux 環境，掛 `libcuda.so` 時才需要 |
| E | 分析與報告：畫圖腳本、背景知識整理、投影片主軸 | 圖表與投影片 | 不用，先用假資料把畫圖腳本做好 |

銜接方式：

1. B 和 E 第一週先約定 CSV 欄位，例如 `mechanism, n_workloads, workload, throughput, p50_ms, p99_ms`。之後 B、C 輸出這個格式，E 直接讀。
2. A 的安裝文件寫完後，任何一台 GPU 主機都能照著重建環境，C 和 D 就不必依賴 A 本人。

### 4.1 依 GPU 主機數量調整

GPU 主機的數量還不確定，上面的分工在不同數量下都能用，只差在實驗怎麼跑：

| 主機數量 | 做法 |
|---|---|
| 1 台 | 其他人用 SSH 遠端連入。跑實驗時同一時間只讓一個人跑，以免數據互相干擾，所以要排時段 |
| 2 台以上 | 每台照 A 的文件裝好環境。C 可以把實驗拆開，例如一台跑 time-slicing、一台跑 MPS；D 在另一台開發 eBPF，不和實驗搶機器。不同型號的 GPU 也可以當成額外的比較維度 |

## 5. 時程

| 週次 | 目標 |
|---|---|
| 11/6 – 11/12 | 填報名表單；確認 GPU 主機數量；A 建好環境並寫安裝文件；B 決定 workload，和 E 約定 CSV 欄位；D 熟悉 eBPF 和 uprobe |
| 11/13 – 11/19 | C 跑 baseline 與擴展性實驗；D 讓 uprobe 在 GPU 主機上成功運作 |
| 11/20 – 11/26 | C 跑隔離性實驗，D 的工具一起收集數據；E 開始畫圖 |
| 11/27 – 12/3 | 補實驗、整理結果，開始做投影片 |
| 12/4 – 12/7 | 投影片完成與彩排 |

## 6. 參考資料

1. NVIDIA k8s-device-plugin（GPU time-slicing）：https://github.com/NVIDIA/k8s-device-plugin
2. NVIDIA Multi-Process Service：https://docs.nvidia.com/deploy/mps/
3. HAMi：https://github.com/Project-HAMi/HAMi
4. bcc（BPF Compiler Collection）：https://github.com/iovisor/bcc
5. bpftrace：https://github.com/bpftrace/bpftrace
