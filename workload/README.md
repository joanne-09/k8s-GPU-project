# B：Workload 與量測腳本

把 ResNet-18 workload 容器化，在 bare metal、Docker、K8s 三種環境用同一支程式量測 throughput 與 latency，結果輸出成 CSV。環境建置見根目錄 [README](../README.md)。

## 檔案

| 路徑 | 用途 |
|---|---|
| `workload/bench.py` | 量測程式，每次執行輸出一列 CSV |
| `workload/serve.py`、`workload/loadgen.py` | 單 Pod 動態 batching HTTP service 與 open-loop request load generator |
| `scripts/19-dynamic-batching-summary.py` | 將請求量測 CSV 轉成可讀的 Markdown 摘要 |
| `workload/Dockerfile` | 映像 `gpu-bench:0.1`，基底 `pytorch/pytorch:2.10.0-cuda12.8-cudnn9-runtime` |
| `scripts/08-build-workload.sh` | 用 Docker 建映像並匯入 K3s |
| `scripts/09-run-workload.sh` | 在目前的共享模式下同時跑 n 個 Pod，收集 CSV |
| `scripts/10-baseline.sh` | 同一個 workload 在 bare metal 與 Docker 各跑一次 |
| `scripts/11-run-matrix.sh` | 一次跑完 baseline、擴展性、隔離性三個實驗，含小 batch 與 MPS 對照組 |

映像內的 torch 2.10.0+cu128、torchvision 0.25.0、cuDNN 9.10.2 與主機 conda 環境相同，所以 bare metal 與容器的差異只來自容器化。驅動 570 最高支援 CUDA 12.8，換映像時不能選 cu129 以上。

## Workload

| 名稱 | 內容 | throughput 單位 |
|---|---|---|
| `resnet18-infer` | ResNet-18 forward，`inference_mode`，batch 32，fp32 | images/s |
| `resnet18-train` | ResNet-18 forward + backward + SGD step，batch 32，fp32 | images/s |
| `hog` | 4096×4096 矩陣乘法不停執行，可另外佔住 `HOG_MEM_MIB` 的記憶體；隔離性實驗中當作搶資源的 container | matmuls/s |

輸入是一開始就放在 GPU 上的隨機資料，模型不載入預訓練權重，所以量到的只有 GPU 運算，不含資料讀取與 CPU 前處理。

量測方式：

1. 先跑 `WARMUP` 次（預設 20）不計入。
2. 等到 `START_AT`（Unix 時間）才開始量，讓同時執行的 Pod 量同一段時間。暖機結束時已超過 `START_AT` 會在 log 印 `WARNING`，CSV 的 `late_start` 記為 1，這筆不能當成同時執行的數據。
3. 量 `DURATION` 秒（預設 30）。每次迭代後 `torch.cuda.synchronize()`，記錄該次耗時。
4. throughput = 迭代次數 × batch size ÷ 實際量測秒數；p50、p99 為每次迭代耗時的百分位數（線性內插）。

## CSV 欄位

前 6 欄是和 E 約定的格式，之後是補充欄位。

| 欄位 | 說明 |
|---|---|
| `mechanism` | `baremetal`、`docker`、`exclusive`、`time-slicing`、`mps`、`mps-r2`；K8s 的值取自節點目前的模式 |
| `n_workloads` | 同時執行的 Pod 數，含 hog |
| `workload` | 見上表 |
| `throughput` | 見上表的單位 |
| `p50_ms`、`p99_ms` | 單次迭代（一個 batch）耗時 |
| `pod_index` | 第幾個 Pod，1 起算；隔離性實驗中 1 是 hog |
| `batch_size` | hog 為 0 |
| `iterations`、`measured_s` | 量測的迭代次數與秒數 |
| `started_at`、`finished_at` | 量測區間（UTC） |
| `peak_mem_mib` | PyTorch 配置的 GPU 記憶體峰值，不含 CUDA context |
| `late_start` | 1 代表沒趕上共同起點 |
| `precision` | `fp32` 為預設；inference 可用 `fp16` 啟用 CUDA autocast |
| `cudnn_benchmark`、`compiled` | 0／1，分別記錄 cuDNN algorithm autotune 與 `torch.compile` 是否啟用 |
| `max_abs_error`、`mean_abs_error`、`max_rel_error_pct`、`top1_match_pct` | FP16 inference 相對同一組 FP32 輸出的數值差與 top-1 類別一致率；FP32 留空 |

## 用法

```bash
bash scripts/08-build-workload.sh          # 改了 bench.py 後要重跑

# Baseline：bare metal、Docker（需在 exclusive 模式、GPU 上沒有其他程式）
bash scripts/10-baseline.sh resnet18-infer
# Baseline 的 K8s 部分
bash scripts/03-mode.sh exclusive && bash scripts/09-run-workload.sh resnet18-infer 1

# 擴展性：同時 1、2、4 個 Pod
bash scripts/03-mode.sh mps
bash scripts/09-run-workload.sh resnet18-train 4

# 隔離性：Pod 1 跑 hog，其餘跑 inference
bash scripts/09-run-workload.sh resnet18-infer 4 --hog

# 全部一次跑完（每輪約 50 分鐘）
REPEATS=3 bash scripts/11-run-matrix.sh
```

`11-run-matrix.sh` 的內容：

| 模式 | Pod 數 | Workload |
|---|---|---|
| bare metal、Docker（`10-baseline.sh`）、exclusive | 1 | inference batch 1、8、32；training batch 32 |
| time-slicing、`mps` | 1、2、4 | 同上，另加 hog 隔離性實驗（n = 2、4） |
| `mps-r2`（replicas 2，每個 Pod 50% SM） | 2 | 同上，另加 hog 隔離性實驗（n = 2） |

inference 的 batch size 由 `INFER_BATCHES` 決定（預設 `1 8 32`）。batch 1、8 單獨跑用不滿 GPU，用來看共用後合計 throughput 能否上升；batch 32 單獨跑已接近用滿。CSV 中 inference 的不同 batch size 都記為 `resnet18-infer`，要用 `batch_size` 欄位區分。

可用環境變數調整：`DURATION`、`BATCH_SIZE`、`WARMUP`、`START_DELAY`（建立 Pod 到開始量測的秒數，預設 30）、`HOG_MEM_MIB`、`OUT`（預設 `results/bench.csv`）。bare metal 預設用 `python3`，可用 `PYTHON` 指定。`--` 之後的參數直接傳給 `bench.py`，例如 `bash scripts/09-run-workload.sh resnet18-infer 2 -- --batch-size 64`。

結果：

- CSV 附加到 `OUT`；欄位不一致時腳本會拒絕寫入，要換新檔。
- 每次執行的 Pod log 與每秒 GPU 取樣（`gpu-samples.csv`，整張卡，無法分 Pod）存在 `results/raw/<時間>-<模式>-<workload>-b<batch>-n<數量>/`。
- `09` 成功後會刪除 Pod；失敗時保留 Pod 與 log 以便診斷，要先手動刪除才能換模式：`sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-bench`。

## 注意

- MPS 模式下每個 Pod 最多約 4GB 記憶體、25% SM，只跑 1 個 Pod 也一樣。目前 workload 的 `peak_mem_mib` 最大 852 MiB，加上 CUDA context 仍在上限內。
- Time-slicing 沒有記憶體隔離；`HOG_MEM_MIB` 設很大時其他 Pod 可能 OOM，`09` 會因 Pod 失敗而停止。
- 同一時間只讓一個人在主機上跑實驗，接電源。
