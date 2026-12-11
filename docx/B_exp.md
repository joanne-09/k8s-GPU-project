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
| 試跑資料 | `results/pilot-20261211.csv`（90 列），原始 log 在 `results/raw/` |

## 2. 設計重點

- **環境一致**：映像與主機 conda 環境的 torch 2.10.0+cu128、torchvision 0.25.0、cuDNN 9.10.2 完全相同，baseline 的差異只來自容器化。驅動 570 最高支援 CUDA 12.8，不能用 cu129 以上的映像。
- **只量 GPU**：輸入是預先放在 GPU 的隨機資料，不含資料讀取與 CPU 前處理。
- **對齊量測區間**：多個 Pod 啟動時間不同，所以先各自暖機，再等到共同的 `START_AT` 才開始量 `DURATION` 秒。試跑的 90 列 `late_start` 都是 0。
- **小 batch**：inference 跑 batch 1、8、32。batch 32 單獨跑就接近用滿 GPU，batch 1、8 用不滿，用來驗證「共用能提高使用率」這個動機。
- **MPS 對照組**：`mps`（replicas 4）每個 Pod 上限 25% SM；`mps-r2`（replicas 2）上限 50% SM、約 8GB，用來區分 MPS 機制本身與上限設定的影響。
- **隔離性實驗**：Pod 1 跑 `hog`（不停做 4096×4096 矩陣乘法），提早 5 秒開始、延後 5 秒結束，涵蓋其他 Pod 的整個量測區間。

## 3. 試跑結果

條件：`DURATION=10`、`REPEATS=1`、fp32。每格只跑一次，只用來驗證腳本與看趨勢，正式數據要用預設 30 秒、`REPEATS=3` 重跑。

### 3.1 Baseline：容器化幾乎沒有 overhead

| Workload | bare metal | Docker | K8s exclusive |
|---|---:|---:|---:|
| inference batch 1（images/s） | 1,170 | 1,169 | 1,165 |
| inference batch 8 | 4,673 | 4,672 | 4,702 |
| inference batch 32 | 6,256 | 6,247 | 6,240 |
| training batch 32 | 1,804 | 1,804 | 1,800 |

差距都在 1% 以內，p50 也相同。

### 3.2 GPU 用不滿時，只有 MPS 能提高合計 throughput

所有 Pod 合計的 inference throughput（images/s），括號內為相對 exclusive 單一 Pod：

| 情境 | batch 1 | batch 8 | batch 32 |
|---|---:|---:|---:|
| exclusive，1 Pod | 1,165 | 4,702 | 6,240 |
| time-slicing，2 Pods | 1,117（−4%） | 4,561（−3%） | 5,921（−5%） |
| time-slicing，4 Pods | 1,117（−4%） | 4,675（−1%） | 5,917（−5%） |
| `mps-r2`，2 Pods | **1,832（+57%）** | **5,796（+23%）** | 5,551（−11%） |
| `mps`，4 Pods | 1,636（+40%） | 5,299（+13%） | 5,108（−18%） |

觀察：

- **Time-slicing 不會提高使用率**：不論 batch 大小，合計 throughput 都和單一 Pod 差不多，只是由 n 個 Pod 平分。輪流使用 GPU 時，同一時間只有一個 Pod 的 kernel 在跑，空出來的算力沒有被別人用到。
- **MPS 能讓多個 Pod 的 kernel 同時執行**：batch 1 時 2 個 Pod 合計多出 57%，這就是「GPU 用不滿、共用有好處」的證據。
- **GPU 已用滿時（batch 32）共用沒有好處**：MPS 甚至比 time-slicing 低，因為每個 Pod 被上限鎖住，加總也用不滿整張卡。

延遲也有同樣趨勢。batch 1、2 個 Pod 時的 p50：time-slicing 1.79 ms，`mps-r2` 1.09 ms。

### 3.3 MPS 的效能主要受上限設定影響

同樣 2 個 Pod，只改 replicas（每個 Pod 的 SM 上限），合計 throughput：

| Workload | `mps`（25% SM） | `mps-r2`（50% SM） | 差異 |
|---|---:|---:|---:|
| inference batch 1 | 1,275 | 1,832 | +44% |
| inference batch 32 | 3,945 | 5,551 | +41% |
| training batch 32 | 1,263 | 1,822 | +44% |

只跑 1 個 Pod 時，`mps` 的上限更明顯：batch 32 inference 只有 exclusive 的 36%，training 39%，batch 1 為 53%。

結論：原本看到的「MPS 比 time-slicing 慢」主要來自 replicas 4 的 25% 上限，不是 MPS 機制本身。replicas 要依實際同時執行的 Pod 數設定；設太大會浪費算力，設太小則能排程的 Pod 數變少。

### 3.4 隔離性：MPS 擋得住 hog，time-slicing 擋不住

被干擾的 inference Pod（batch 32）平均 throughput（images/s）：

| 情境 | Time-slicing | `mps` | `mps-r2` |
|---|---:|---:|---:|
| 旁邊 1 個正常 inference Pod（n=2） | 2,960 | 1,973 | 2,776 |
| 旁邊 1 個 hog（n=2，含 hog） | 2,709（−8%） | 2,160（+9%） | 3,625（+31%） |
| 旁邊 3 個正常 Pod（n=4） | 1,479 | 1,277 | — |
| 旁邊 2 個正常 Pod ＋ 1 個 hog（n=4，含 hog） | 1,429（−3%） | 1,480（+16%） | — |

括號內為相對「鄰居是正常 Pod」的變化。hog 本身拿到的算力（matmuls/s）：在 bare metal 單獨執行為 237；time-slicing 下 183（n=2）、152（n=4）；`mps` 下 57、49（約 1/4）；`mps-r2` 下 111（約 1/2），都符合各自的 SM 上限。

意義：

- Time-slicing 下 hog 照樣分走自己的時間片，鄰居的 throughput 下降。
- MPS 下 hog 被鎖在自己的 SM 上限內，鄰居不會因此變慢。鄰居是 hog 時反而比鄰居是另一個 inference 還快，可能是矩陣乘法與 ResNet-18 搶的資源不同、比較容易同時執行；這只跑過一次，要用正式數據確認。
- 和 A 量到的記憶體隔離（`mps` 每個 Pod 約 4GB、`mps-r2` 約 8GB、time-slicing 無上限）一致。

### 3.5 整理：兩種機制的取捨

| | Time-slicing | MPS |
|---|---|---|
| GPU 用不滿時的合計 throughput | 不變 | 上升（batch 1 最多 +57%） |
| GPU 已用滿時 | 平分，合計約 95% | 受上限影響，合計較低 |
| 算力與記憶體隔離 | 無 | 有，上限由 replicas 決定 |
| 設定的取捨 | 無 | replicas 大：隔離細、但 Pod 少時浪費算力；replicas 小：反之 |

## 4. 過程中的問題

| 問題 | 原因 | 處理 |
|---|---|---|
| Docker 輸出沒有 CSV header | 映像在加入 `RESULT_HEADER` 前建好，舊映像沒有這行 | 重建映像；改了 `bench.py` 後要重跑 `08-build-workload.sh` |
| 多個 Pod 啟動時間不一致 | Pod 依序建立、載入模型時間不同 | 加入共同起點 `START_AT`，晚到的會標 `late_start=1` |
| `mps` 與 `mps-r2` 互相切換時上限沒更新的風險 | MPS daemon 只在啟動時套用上限 | `03-mode.sh` 切換 MPS 模式時先重啟 daemon，並從 log 確認新的 SM 上限 |

## 5. 給其他組員

| 組員 | 需要注意 |
|---|---|
| C | `REPEATS=3 bash scripts/11-run-matrix.sh` 一次跑完所有實驗，約 2.5 小時；`late_start=1` 的列要排除；換模式前 Pod 必須清空（腳本會自動處理） |
| D | eBPF 工具可和 `09-run-workload.sh` 同時執行；CSV 的 `started_at`／`finished_at` 可用來對齊 eBPF 數據的時間區間。3.2 的「time-slicing 合計不變、MPS 上升」是最值得用 eBPF 解釋的現象 |
| E | 可先用 `results/pilot-20261211.csv` 寫畫圖腳本；inference 要用 `batch_size` 欄位區分；隔離性實驗用 `pod_index`（1 是 hog）和 `workload` 欄位區分。3.2 的表適合畫成「合計 throughput 對 Pod 數」的折線圖，每個 batch 一張 |

## 6. 限制

- 試跑每格只有一次、10 秒，數字只代表趨勢。
- 只量 GPU 運算，不含資料讀取，和實際服務的延遲不同。
- `peak_mem_mib` 只含 PyTorch 配置的記憶體，不含 CUDA context。
- `gpu-samples.csv` 是整張卡的使用率，無法分到各 Pod；分 Pod 的觀測要靠 D 的 eBPF 工具。
- `mps-r2` 只跑 2 個 Pod（replicas 2 最多只能排 2 個）。
