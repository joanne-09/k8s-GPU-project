# B Workload 與量測腳本：試跑結果與發現

日期：2026-12-11
執行者：B
用法與 CSV 欄位定義見 [workload/README.md](../workload/README.md)。

## 1. 交付物

| 項目 | 內容 |
|---|---|
| 量測程式 | `workload/bench.py`：`resnet18-infer`、`resnet18-train`、`hog` 三種 workload，每次輸出一列 CSV |
| 映像 | `gpu-bench:0.1`，基底 `pytorch/pytorch:2.10.0-cuda12.8-cudnn9-runtime`，已匯入 K3s |
| 腳本 | `08-build-workload.sh`（建映像）、`09-run-workload.sh`（K8s 多 Pod 量測）、`10-baseline.sh`（bare metal 與 Docker）、`11-run-matrix.sh`（全部實驗） |
| CSV | 前 6 欄為和 E 約定的 `mechanism, n_workloads, workload, throughput, p50_ms, p99_ms`，後面有補充欄位 |
| 試跑資料 | `results/pilot-20261211.csv`（46 列），原始 log 在 `results/raw/` |

## 2. 設計重點

- **環境一致**：映像與主機 conda 環境的 torch 2.10.0+cu128、torchvision 0.25.0、cuDNN 9.10.2 完全相同，baseline 的差異只來自容器化。驅動 570 最高支援 CUDA 12.8，不能用 cu129 以上的映像。
- **只量 GPU**：輸入是預先放在 GPU 的隨機資料，不含資料讀取與 CPU 前處理。
- **對齊量測區間**：多個 Pod 啟動時間不同，所以先各自暖機，再等到共同的 `START_AT` 才開始量 `DURATION` 秒。試跑的 46 列 `late_start` 都是 0，量測區間都有對齊。
- **隔離性實驗**：Pod 1 跑 `hog`（不停做 4096×4096 矩陣乘法），提早 5 秒開始、延後 5 秒結束，涵蓋其他 Pod 的整個量測區間。

## 3. 試跑結果

條件：`DURATION=10`、`REPEATS=1`、batch 32、fp32。每格只跑一次，只用來驗證腳本與看趨勢，正式數據要用預設 30 秒、`REPEATS=3` 重跑。

### 3.1 Baseline：容器化幾乎沒有 overhead

| Workload | bare metal | Docker | K8s exclusive |
|---|---:|---:|---:|
| inference（images/s） | 6,265 | 6,261 | 6,241 |
| training（images/s） | 1,808 | 1,805 | 1,797 |

差距都在 1% 以內，p50 也相同（inference 5.1 ms、training 17.7 ms）。

### 3.2 擴展性

inference，每個 Pod 的 throughput／所有 Pod 合計（images/s），以及 p50：

| Pod 數 | Time-slicing | MPS |
|---:|---|---|
| 1 | 6,252／6,252，5.1 ms | 2,239／2,239，14.2 ms |
| 2 | 2,969／5,938，10.8 ms | 1,995／3,990，16.0 ms |
| 4 | 1,481／5,922，21.6 ms | 1,295／5,180，24.7 ms |

training：

| Pod 數 | Time-slicing | MPS |
|---:|---|---|
| 1 | 1,799／1,799，17.7 ms | 700／700，45.4 ms |
| 2 | 859／1,718，37.2 ms | 628／1,256，50.8 ms |
| 4 | 429／1,717，74.4 ms | 442／1,770，72.0 ms |

觀察：

- **Time-slicing 是平分**：合計 throughput 維持單一 Pod 的約 95%，每個 Pod 分到 1/n，p50 隨 Pod 數等比例變長。
- **MPS 的 25% SM 上限實際生效**：只跑 1 個 Pod 時，inference 只有 exclusive 的 36%，training 39%。A 的實驗只在 daemon log 看到這個設定，這次是第一次量到它的影響。
- **MPS 要 Pod 多才划算**：4 個 Pod 時 training 合計 1,770，略高於 time-slicing 的 1,717；inference 合計 5,180，仍低於 time-slicing 的 5,922。

### 3.3 隔離性：MPS 擋得住 hog，time-slicing 擋不住

被干擾的 inference Pod 平均 throughput（images/s）：

| 情境 | Time-slicing | MPS |
|---|---:|---:|
| 單獨執行（n=1） | 6,252 | 2,239 |
| 旁邊 1 個正常 inference Pod（n=2） | 2,969 | 1,995 |
| 旁邊 1 個 hog（n=2，含 hog） | 2,708（比正常鄰居低 9%） | 2,159（比單獨執行低 4%） |
| 旁邊 3 個正常 Pod（n=4） | 1,481 | 1,295 |
| 旁邊 2 個正常 Pod ＋ 1 個 hog（n=4，含 hog） | 1,426 | 1,470 |

hog 本身拿到的算力（matmuls/s）：在 bare metal 單獨執行為 237；time-slicing 下 183（n=2）、153（n=4）；MPS 下 57、49，約為單獨執行的 1/4。

意義：

- Time-slicing 下 hog 會照樣分走自己的時間片，鄰居的 throughput 下降。
- MPS 下 hog 被限制在 25% SM，鄰居幾乎不受影響；n=2 時 hog 鄰居的影響甚至比正常 inference 鄰居還小。
- 這和 A 量到的記憶體隔離（MPS 每個 Pod 約 4GB、time-slicing 無上限）一致，可以一起當成隔離性的結論。

## 4. 過程中的問題

| 問題 | 原因 | 處理 |
|---|---|---|
| Docker 輸出沒有 CSV header | 映像在加入 `RESULT_HEADER` 前建好，舊映像沒有這行 | 重建映像；改了 `bench.py` 後要重跑 `08-build-workload.sh` |
| 多個 Pod 啟動時間不一致 | Pod 依序建立、載入模型時間不同 | 加入共同起點 `START_AT`，晚到的會標 `late_start=1` |

## 5. 給其他組員

| 組員 | 需要注意 |
|---|---|
| C | `REPEATS=3 bash scripts/11-run-matrix.sh` 一次跑完所有實驗，約 1.5 小時；`late_start=1` 的列要排除；換模式前 Pod 必須清空（腳本會自動處理） |
| D | eBPF 工具可和 `09-run-workload.sh` 同時執行；CSV 的 `started_at`／`finished_at` 可用來對齊 eBPF 數據的時間區間 |
| E | 可先用 `results/pilot-20261211.csv` 寫畫圖腳本；隔離性實驗用 `pod_index`（1 是 hog）和 `workload` 欄位區分 |

## 6. 限制

- 試跑每格只有一次、10 秒，數字只代表趨勢。
- 只量 GPU 運算，不含資料讀取，和實際服務的延遲不同。
- `peak_mem_mib` 只含 PyTorch 配置的記憶體，不含 CUDA context。
- `gpu-samples.csv` 是整張卡的使用率，無法分到各 Pod；分 Pod 的觀測要靠 D 的 eBPF 工具。
