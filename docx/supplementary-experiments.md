# 補做實驗：分工與步驟

日期：2026-12-20
報告日期：12/22。投影片為 `slides/slides.md`。

## 1. 為什麼要補

目前的報告有兩個弱點：

1. 隔離性只量了算力與記憶體，結論容易寫成「MPS 隔離較好」。NVIDIA 文件提到 MPS 有另一面：一個 client 發生致命 GPU 錯誤時，會通知同一張 GPU 上的所有 client，這些 client 都必須結束（[When to Use MPS](https://docs.nvidia.com/deploy/mps/when-to-use-mps.html)，"Memory Protection and Error Containment" 一節）。我們沒有驗證過。
2. 有兩個結果只跑了一次：記憶體隔離（第 16 頁）與 eBPF 矩陣（第 19 頁）。另外，第 19 頁的圖是在全部掛 probe 時量的，而 exclusive batch 1 正是 overhead −15.7% 的情境。
3. 報告尚未整理每個 workload 量測區間內的 GPU utilization samples，無法把小 batch 的 throughput 結果與整卡 kernel-active time 並列。`09-run-workload.sh` 已保存整卡 samples，可從既有 raw runs 分析，不必新增 GPU workload。

## 2. 總覽

| 優先 | 實驗 | 負責 | 佔用主機 | 產出 | 更新投影片 |
|---|---|---|---|---|---|
| 1 | MPS 錯誤隔離 | A | 約 30 分鐘 | `results/fault-isolation-4080s.csv` | 第 16、21 頁 |
| 2 | eBPF batch 1 只掛同步，3 輪 | C 跑，D 整理 | 約 40 分鐘 | `results/ebpf-sync-summary-4080s.csv` | 第 19 頁 |
| 3 | 記憶體隔離再跑 2 次 | C | 約 30 分鐘 | `results/memory-isolation-4080s.csv` 追加列 | 第 16 頁 |
| 4 | GPU utilization samples 分析 | E | 不佔 GPU 主機（分析既有資料） | `results/gpu-utilization-analysis/` | 動機、擴展性與結論頁 |
| 5 | Throughput optimization: batch 16 scaling and FP16 | A/B | WSL2 RTX 4050 or native Linux GPU | `results/exploratory-optimization-*/` | GPU efficiency and tuning conclusions |
| 6 | Dynamic batching HTTP service | B/E | WSL2 RTX 4050 or native Linux GPU | `results/dynamic-batching-*/` | Request throughput and p50/p99 latency |
| — | 重畫圖、更新投影片 | — | 不需要 | `slides/public/figures/`、`slides/slides.md` | 第 16、19、21 頁 |

只跑現有腳本不夠，以下程式要先寫好，都不需要 GPU 主機，可以和實驗同時進行：

| 要寫的程式 | 誰 | 用在 |
|---|---|---|
| `cuda/fault.cu`（規格見 4.2） | A | 實驗 1 |
| 把多個 run 的 `pod-summary.csv` 彙整成平均 ± 標準差。`ebpf_process.py` 目前只有 `process` 與 `overhead` 兩個子命令，沒有跨 run 的彙整；原本的 `ebpf-matrix-summary-4080s.csv` 也沒有腳本可以重新產生 | D | 實驗 2 |
| `scripts/14-plot-results.py` 的 `build_ebpf` 改為讀新的 summary 並畫誤差線 | E | 實驗 2 |

## 3. 開始前檢查（每次登入主機都做）

```bash
git pull
sudo true                             # 輸入密碼，先快取 sudo
sudo k3s kubectl get pods -A          # 除了 kube-system、nvidia-device-plugin 以外不能有 Pod
pgrep -a nvidia-cuda-mps              # 目前不是 MPS 模式時，不能有輸出
nvidia-smi --query-compute-apps=pid,process_name --format=csv,noheader   # 應為空
```

有別人的 Pod 或 GPU 程序就停下來，在群組確認後再開始。跑完一律執行 `bash scripts/03-mode.sh exclusive`。

**實驗 2 需要整段都能免密碼 sudo。** `12-ebpf-trace.sh` 用 `sudo -n` 啟動 bpftrace，sudo 快取預設約 15 分鐘就過期，但實驗 2 要跑約 40 分鐘，過期後會在中途停下，出現 `Passwordless sudo is required`。主機若沒有設定 NOPASSWD，開始前在同一個終端機執行：

```bash
sudo true
while true; do sudo -n true; sleep 60; kill -0 "$$" 2>/dev/null || exit; done 2>/dev/null &
keepalive=$!
# …實驗結束後
kill "$keepalive"
```

## 4. 實驗 1：MPS 錯誤隔離（A）

### 4.1 要回答的問題

一個 Pod 發生致命 GPU 錯誤時，同一張 GPU 上的另一個 Pod 會不會跟著失敗？在 time-slicing 和 MPS r=4 下各測一次。

依 NVIDIA 文件，MPS 下鄰居應該也會收到錯誤；time-slicing 下鄰居使用自己的 context，預期不受影響。**這只是預期，以實測為準；結果和預期不同就照實記錄。**

### 4.2 程式規格：新增 `cuda/fault.cu`

沿用 `scripts/04-smoke.sh`，它會在每個 Pod 裡用 `nvcc` 編譯並執行同一支程式。Pod 名稱就是 hostname（`gpu-smoke-1`、`gpu-smoke-2`），程式依此決定角色：

| 角色 | Pod | 行為 |
|---|---|---|
| faulter | `gpu-smoke-1` | 先正常跑 20 秒小 kernel，再啟動一個寫入非法位址的 kernel（例如寫入 null 指標），印出 `cudaDeviceSynchronize()` 回傳的錯誤 |
| neighbor | 其他 Pod | 連續 60 秒反覆執行「小 kernel + `cudaDeviceSynchronize()`」，每次檢查錯誤；遇到第一個錯誤就結束 |

要求：

1. 每一行輸出都加上 **UTC 絕對時間**（到毫秒，例如用 `clock_gettime(CLOCK_REALTIME)`）。兩個 Pod 是各自啟動的，不能用「程式啟動後幾秒」互相對照。
2. neighbor 開始迴圈時印出 `NEIGHBOR start <時間>`；結束時印出 `NEIGHBOR ok <時間> iterations=<n>`，或 `NEIGHBOR error <時間> err=<cudaGetErrorString>`。
3. faulter 印出 `FAULT injected <時間> err=<錯誤字串>`。
4. **兩個角色都要 `return 0`。** `04-smoke.sh` 用 `kubectl wait` 等 Pod 變成 Succeeded；程式回傳非 0 時，會等到 600 秒逾時才中止。回傳 0 才能讓兩個 Pod 的 log 都正常保存。結果看 log 內容判斷，不看 exit code。
5. 時間抓得比較寬：`04-smoke.sh` 依序建立 Pod，每個 Pod 都要先用 `nvcc` 編譯，啟動時間會差好幾秒。判讀時先確認 `FAULT injected` 的時間落在 `NEIGHBOR start` 之後、neighbor 結束之前；不是的話，這次不算，重跑一次。
6. 遇到錯誤就結束，是因為 MPS 在發生致命錯誤後，要等所有受影響的 client 都結束才會恢復。

### 4.3 步驟

```bash
bash scripts/03-mode.sh time-slicing
bash scripts/04-smoke.sh 2 fault
mkdir -p results/fault-isolation/time-slicing
cp validation/fault-2-*.txt results/fault-isolation/time-slicing/
sudo dmesg -T | grep -i xid | tail -5 > results/fault-isolation/time-slicing/xid.txt
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true

bash scripts/03-mode.sh mps
bash scripts/04-smoke.sh 2 fault
mkdir -p results/fault-isolation/mps
cp validation/fault-2-*.txt results/fault-isolation/mps/
sudo dmesg -T | grep -i xid | tail -5 > results/fault-isolation/mps/xid.txt
sudo tail -50 /run/nvidia/mps/nvidia.com/gpu/log/server.log > results/fault-isolation/mps/server-log.txt
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true
bash scripts/07-mps-verify.sh         # 確認 MPS server 恢復正常；會再跑一組 smoke Pod
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true   # 07 不會刪 Pod，不刪的話下一行會失敗

bash scripts/03-mode.sh exclusive
```

注意：

- `validation/` 不進 git，所以要把結果複製到 `results/fault-isolation/`。
- `dmesg` 可能包含以前的 Xid 紀錄，要用 `-T` 顯示的時間對照這次實驗。
- 如果 MPS server 卡住、新的 Pod 起不來，重新執行 `bash scripts/03-mode.sh mps` 會重啟 daemon，並把這件事記到結果裡，因為這本身就是一個發現。
- `04-smoke.sh` 最後的 overlap 檢查必須通過，代表兩個 Pod 確實同時執行。

### 4.4 結果格式：`results/fault-isolation-4080s.csv`

欄位比照 `memory-isolation-4080s.csv`：

```
mechanism,pod,role,outcome,detail
time-slicing,1,faulter,<結果>,<錯誤字串與時間>
time-slicing,2,neighbor,<completed 或 error>,<iterations 或錯誤字串與時間>
mps,1,faulter,...
mps,2,neighbor,...
```

完成後在群組貼出這 4 列，並說明 MPS server log 裡有沒有 fault 的紀錄。

## 5. 實驗 2：eBPF batch 1 只掛同步，3 輪（C 跑、D 整理）

### 5.1 目的

讓第 19 頁的同步等待比例有 3 輪的平均與標準差，並改用 overhead 小於 1% 的 sync-only 模式量測。launch rate 需要全部掛 probe，所以那半張圖維持原本的單輪數據，在圖上註明。

### 5.2 步驟（C）

情境和原圖相同：exclusive 1 Pod；time-slicing、MPS r=4 各 1、2、4 Pods；MPS r=2 2 Pods。共 8 種情境，各 3 輪，約 40 分鐘。

```bash
OUT=results/bench-ebpf-sync-4080s.csv
bench() { EBPF=1 EBPF_SCOPE=sync BATCH_SIZE=1 OUT=$OUT bash scripts/09-run-workload.sh resnet18-infer "$1"; }

bash scripts/03-mode.sh exclusive;    for r in 1 2 3; do bench 1; done
bash scripts/03-mode.sh time-slicing; for r in 1 2 3; do for n in 1 2 4; do bench $n; done; done
bash scripts/03-mode.sh mps;          for r in 1 2 3; do for n in 1 2 4; do bench $n; done; done
bash scripts/03-mode.sh mps-r2;       for r in 1 2 3; do bench 2; done
bash scripts/03-mode.sh exclusive
pgrep -a bpftrace || echo none        # 確認沒有殘留的 bpftrace
```

每次執行的 eBPF 結果在 `results/raw/<時間>-<情境>/ebpf/pod-summary.csv`。完成後 commit `results/bench-ebpf-sync-4080s.csv`，以及這 24 個 run 的 `results/raw/` 目錄。

### 5.3 整理（D）

需要寫一個小程式（見第 2 節），例如在 `ebpf_process.py` 加一個子命令：

1. 讀取每個 run 的 `results/raw/<時間>-<模式>-resnet18-infer-b1-n<n>/ebpf/pod-summary.csv`，模式與 Pod 數從目錄名稱取得（`mps-r2` 本身含有 `-`，解析時要注意）。
2. `09` 呼叫 `ebpf_process.py process --bench-csv` 時，已經排除 `late_start=1` 的 Pod。確認每個 run 的 Pod 數和目錄名稱的 n 一致，不一致就在群組回報。
3. 每個 run：取各 Pod `sync_wait_ratio` 的平均。
4. 每種情境：取 3 個 run 的平均與樣本標準差（ddof=1）。
5. 輸出 `results/ebpf-sync-summary-4080s.csv`，欄位為 `mode,n,repeats,sync_wait_ratio_mean,sync_wait_ratio_sd`。
6. 和原本 all-probes 的單輪數值並列比較，在群組說明差異。例如 exclusive 的 0.28% 有沒有改變、time-slicing 4 Pods 是否仍約 70%。

## 6. 實驗 3：記憶體隔離再跑 2 次（C）

做法和 12/18 相同（見 `results/supp-mem-20261218.log`），time-slicing 與 MPS r=4 各再跑 2 次：

```bash
bash scripts/03-mode.sh time-slicing
HOG_MEM_MIB=15000 OUT=results/bench-mem-repeat.csv bash scripts/09-run-workload.sh resnet18-infer 2 --hog
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-bench --wait=true
# 再跑一次上面兩行

bash scripts/03-mode.sh mps
# 同樣的兩行跑兩次
bash scripts/03-mode.sh exclusive
```

注意：

- 有 Pod OOM 時，`09-run-workload.sh` 會印 `ERROR ... Pods kept for diagnosis` 並中止。這是預期行為，每次都要手動刪除 Pod 才能跑下一次。
- **每次約 6–7 分鐘，中途不要按 Ctrl-C。** `09` 用 `kubectl wait` 等 Pod 變成 Succeeded，OOM 的 Pod 不會變成 Succeeded，要等 `START_DELAY + DURATION + 300` 秒（360 秒）逾時，之後才會保存所有 Pod 的 log。12/18 的兩次也是相隔約 7 分鐘。
- 失敗的那一輪不會寫入 `OUT`，結果要從 `results/raw/<run>/pod-1.log`、`pod-2.log` 讀取，和 12/18 一樣。
- 在 `results/memory-isolation-4080s.csv` 加一欄 `repeat`：原有 4 列填 1，新的填 2、3。

## 7. 實驗結果要放的位置（E）

`slides/slides.md` 已經預留好位置，以淡灰色的「待補」「待更新」標示（`class="todo"`）。在檔案裡搜尋 `todo` 就能全部找到（第 16、19、21 頁，共 14 個標示）。結果出來後，把文字換成實際數據，並拿掉 `todo`。

| 頁 | 預留的位置 | 填入什麼 | 來源 |
|---|---|---|---|
| 16 記憶體與錯誤隔離 | 表格「3 次中鄰居 OOM 的次數」那列 | time-slicing 與 MPS r=4 各自 3 次中鄰居 OOM 幾次 | 實驗 3 |
| 16 | 表格「發生致命錯誤的 Pod 的鄰居」那列 | 鄰居是否收到錯誤、錯誤字串（簡短） | 實驗 1 |
| 16 | 來源欄的「3 次（待補，目前 1 次）」與 `fault-isolation-4080s.csv` | 實際次數與檔名 | 實驗 1、3 |
| 16 | 結論句後面的「待補：加上錯誤隔離的結果」 | 一句話說明錯誤隔離的結果 | 實驗 1 |
| 16 | 「待補：把標題改成結論句」 | 依結果寫標題，例如「time-slicing 的鄰居 OOM，MPS 的鄰居跟著出錯」（照實測寫），然後刪掉這行 | 實驗 1、3 |
| 19 eBPF 同步等待 | 圖下方的待補說明 | 重畫 `ebpf-sync.png`，左半張改用 sync-only 3 輪平均 ± 標準差；更新粗體結論句的數字與來源欄，右半張 launch rate 註明「all probes、單輪」，然後刪掉這行 | 實驗 2 |
| 21 結論 | 「代價：錯誤隔離」那列 | 兩種機制的錯誤隔離結果，一句話 | 實驗 1 |
| 21 | 「差異從哪來」那列的「待更新」 | 換成 sync-only 的平均值 | 實驗 2 |
| 21 | 限制欄的「記憶體壓力與 eBPF 矩陣各只跑一次」 | 補跑完成的就刪掉 | 實驗 2、3 |

講者備註裡也標了「待補」「待更新」（第 16、20、21 頁），請一起改。第 16 頁加了兩列，C 的時間會多約 10 秒，彩排時確認總長。

`scripts/14-plot-results.py` 的 `build_ebpf` 目前只讀 `ebpf-matrix-summary-4080s.csv`，沒有誤差線。要改成：同步等待比例讀新的 summary 並畫誤差線，launch rate 維持讀舊檔。改完執行 `python scripts/14-plot-results.py`。

### 備案（來不及完成時）

| 沒完成的實驗 | 投影片怎麼改 |
|---|---|
| 1 錯誤隔離 | 刪掉第 16 頁與第 21 頁的錯誤隔離那列、第 16 頁開頭「錯誤：一個 Pod 故意存取非法記憶體。」那句、結論句後的待補，以及來源欄的 `fault-isolation-4080s.csv`；第 16 頁標題改回「記憶體隔離：time-slicing 的鄰居 OOM」；第 21 頁限制欄加一句：「MPS 的錯誤隔離較弱：依 NVIDIA 文件，一個 client 的致命錯誤會通知同一張 GPU 上的所有 client」 |
| 2 eBPF | 刪掉第 19 頁的待補說明與第 21 頁的「待更新」，其餘維持現狀 |
| 3 記憶體 | 刪掉第 16 頁「3 次中鄰居 OOM 的次數」那列，來源欄改回「單次案例」 |

不論哪一項沒完成，第 21 頁限制欄都只刪掉已補跑的部分；沒補跑的保留原文，只拿掉淡灰色的 `todo`。講者備註裡對應的「待補」也要刪掉。

## 8. 共通規則

- 只有一台 GPU 主機，同一時間只能有一個人跑實驗。
- 不估算、不補值。結果和預期不同就照實記錄，失敗的 run 也要保留 log。
- 原始 log 與 CSV 都要 commit 到 `results/`，主機名稱與 IP 要先遮掉。
- 跑完在群組回報：做了哪些、產出檔名、有沒有異常。

## 9. 實驗 4：GPU utilization samples 分析（E）

### 9.1 要回答的問題

1. Exclusive 單 Pod 的小 batch inference 是否比較常出現沒有 kernel 執行的取樣區間？
2. 增加 Pod 後整卡 kernel-active time 是否改變？這個改變是否伴隨合計 throughput 增加？
3. `nvidia-smi` 的整卡 utilization 能支持到什麼程度的「GPU 使用率低」判斷？

此分析使用既有 `results/raw/<run>/gpu-samples.csv` 與 Pod log，不重跑 workload。它是整卡資料，無法指出是哪個 Pod 使用 GPU。

### 9.2 執行分析

在 `k8s-GPU-project` repo 根目錄執行；可在 Windows 或 Linux 上用 Python 分析已保存資料，不需要連 GPU 主機：

```bash
python scripts/16-gpu-utilization-analysis.py \
  --timezone Asia/Taipei \
  --device "RTX 4080 SUPER"
```

預設參考 `results/bench-4080s-20261217.csv` 與 `results/supp-4080s-20261218.csv`，只保留對應正式 benchmark 的 run，並排除含 `ebpf/` 子目錄的 tracing runs。若取樣時間戳記不是台北時區，請將 `--timezone` 改成 GPU 主機當時的時區。

輸出預設在 `results/gpu-utilization-<時間>/`：

| 檔案 | 內容 |
|---|---|
| `per-run.csv` | 每輪量測區間內的 utilization、顯存與功耗摘要，並附 benchmark throughput 欄位 |
| `summary.csv` | 依 GPU、模式、workload、batch 與 Pod 數彙整跨輪平均、標準差及範圍 |
| `analysis.md` | 主要情境表格、資料範圍及解讀限制 |

腳本會用每輪所有 Pod `started_at`／`finished_at` 的交集篩選 GPU samples，排除暖機、Pod 建立與結束後的取樣。也會依 GPU 型號分組，避免 RTX 5070 Ti pilot 與 RTX 4080 SUPER 正式資料混在一起。

### 9.3 目前結果

使用本 repo 目前保存的 RTX 4080 SUPER 正式 raw data，主要 inference 情境如下。GPU busy-time 為每輪平均後再取三輪平均；SD 是三輪 run-mean 的樣本標準差。throughput 相對 exclusive 的百分比取正式 benchmark summary。

| 情境 | 整卡 GPU busy-time 平均 ± SD | 三輪平均範圍 | 合計 throughput 相對 exclusive |
|---|---:|---:|---:|
| Exclusive，1 Pod，batch 1 | 86.4% ± 3.2 個百分點 | 82.7–88.6% | 基準 |
| Exclusive，1 Pod，batch 8 | 97.9% ± 1.9 個百分點 | 95.7–99.0% | 基準 |
| Exclusive，1 Pod，batch 32 | 98.9% ± 1.9 個百分點 | 96.7–100.0% | 基準 |
| Time-slicing，4 Pods，batch 1 | 97.8% ± 1.9 個百分點 | 96.7–100.0% | −1.0% |
| MPS r=4，4 Pods，batch 1 | 98.9% ± 1.9 個百分點 | 96.7–100.0% | +72.4% |

正式 benchmark 中 batch 1 exclusive 的整卡 busy-time 低於 batch 8／32；與 MPS 4 Pod 的 throughput 增幅合看，結果支持「小 batch workload 可能留下可共享的時間空檔」。Time-slicing 4 Pod 的 busy-time 上升、throughput 卻約持平，表示 GPU busy-time 增加本身不保證完成更多工作。

### 9.4 解讀限制

- NVIDIA `utilization.gpu` 表示過去取樣期間內至少一個 kernel 在 GPU 上執行的時間比例；它不是 SM occupancy，也不是算力使用百分比。參考 [NVIDIA nvidia-smi 文件](https://docs.nvidia.com/deploy/nvidia-smi/)。
- MPS r=4 單 Pod 受 25% active-thread 上限時，整卡 busy-time 仍接近 98%；這正說明 kernel-active time 不能當作 GPU 算力用量。
- 取樣約每秒一次，無法解析短於取樣週期的 kernel 閒置／執行細節。
- 整卡 samples 不能拆成 per-Pod utilization，也不能證明多個 GPU kernels 同時執行。Pod 級 GPU 指標及 kernel overlap 仍需額外 profiler／instrumentation 實驗。
- 本次原始資料有 123 個符合參考資料的有效 raw runs；其中每個列出的主要 inference 情境均有三輪。eBPF run 預設排除，因 tracing overhead 會改變測試條件。

本實驗能補充對整卡 kernel-active time 的觀察，但不把「GPU 使用率低」擴大解讀成 SM 算力未充分使用。對假設的判斷應與 throughput、latency 及更直接的 GPU profiling 證據一併呈現。

## 10. 實驗 5：Throughput optimization（batch scaling 與 FP16）

### 10.1 實驗問題

本機 WSL2 RTX 4050 的探索資料顯示，單 Pod batch 16 約 1,622 images/s，高於 batch 8 的約 1,503；batch 32 約 1,459。batch 2／4／8 增加到 2／4 Pods 時總 throughput 下降，因此本實驗補測 batch 16 的 Pod scaling，並另測 FP16 autocast。這些本機結果只用來提出下一個測試，不列入正式報告。

1. batch 16 的 ResNet-18 inference 在 time-slicing 下，1、2、4 Pods 的總 throughput、每 Pod throughput 與延遲如何變化？
2. 固定 exclusive 單 Pod 與 batch 16 時，FP16 autocast 是否比 FP32 提高 throughput，增加多少顯存？
3. throughput 提升是否伴隨 batch iteration latency 上升，或出現 OOM／晚啟動？

### 10.2 執行方式

`workload/bench.py` 新增 `--precision fp32|fp16`；FP16 僅用於 inference，透過 CUDA autocast 執行。參考 [PyTorch AMP 文件](https://docs.pytorch.org/docs/stable/amp.html)。修改 workload 後先重新建置並匯入 K3s image，再執行腳本：

```bash
sudo bash scripts/08-build-workload.sh
REPEATS=5 PRECISION_REPEATS=3 OPT_REPEATS=3 BATCH_SIZE=16 DURATION=30 WARMUP=20 START_DELAY=30 \
  bash scripts/17-throughput-optimization.sh all
```

分段執行時，可指定 `scaling` 或 `precision`：

```bash
REPEATS=5 BATCH_SIZE=16 bash scripts/17-throughput-optimization.sh scaling
PRECISION_REPEATS=3 BATCH_SIZE=16 bash scripts/17-throughput-optimization.sh precision
OPT_REPEATS=3 BATCH_SIZE=16 bash scripts/17-throughput-optimization.sh backend
DOCKER="sudo docker" PYTHON=/path/to/torch/python OPT_REPEATS=5 BATCH_SIZE=16 DURATION=30 WARMUP=20 START_DELAY=60 \
  bash scripts/17-throughput-optimization.sh layers
```

`all` 會先在 time-slicing 下以 batch 16 測 1／2／4 Pods（預設五輪），再以 exclusive 單 Pod 交錯測 FP32／FP16（預設三輪），並比較 cuDNN autotune 與 `torch.compile` 的 2×2 組合，最後跑 bare-metal／Docker／Kubernetes 對照。backend 與跨層對照預設各三輪。WSL2 可執行 scaling、precision 與 backend；`layers` 需要主機 Python 有 torch／torchvision，Docker 能用 GPU。腳本不啟用 MPS。

結果輸出至 `results/exploratory-optimization-<時間>/`：`batch16-pod-scaling.csv`、`precision.csv`、`backend-ab.csv`、`execution-layers.csv`、`session.log`，以及各輪 `results/raw/<run>/` 的 Pod log 和 GPU samples。CSV 會記錄 `precision`、`cudnn_benchmark`、`compiled`、FP16 相對 FP32 的輸出誤差與 top-1 類別一致率。

### 10.3 判讀方式

- concurrent Pods 的總 throughput 要把同一輪各 Pod 的 `throughput` 相加；不要把每 Pod 平均 throughput 當成整卡總 throughput。
- 將 batch 16 scaling、FP32／FP16 與 backend A/B 分開比較。先看吞吐，再看 p50／p99 batch iteration 時間、`peak_mem_mib`、是否 OOM 與 `late_start`。
- FP16 誤差與 top-1 一致率欄位量同一模型與輸入下的 FP32／FP16 輸出差；這是數值一致性檢查，不等於真實模型 accuracy 驗證。
- `torch.compile` 的首次編譯會在 warmup 期發生。若 `late_start=1`，提高 `COMPILE_WARMUP` 或 `COMPILE_START_DELAY` 後重跑；穩態 throughput 不包含編譯耗時，冷啟動成本應另行記錄。
- `layers` 需使用 `PYTHON=/path/to/python` 指定含 torch／torchvision 的主機 Python；Docker GPU runtime 不通時，這一 stage 會停止，其他 stage 可分開執行。
- p50／p99 是每次 batch iteration 的計算時間，不是線上服務每筆請求的延遲。此 benchmark 使用隨機初始化權重（`weights=None`）及 GPU 上的合成輸入，只驗證執行效能，不驗證模型準確率或資料管線效能。
- 整卡 GPU samples 無法歸因到個別 Pod；GPU busy-time 接近 100% 也不代表 SM occupancy 或有效算力已滿。

### 10.4 限制

本測試是單機探索性 microbenchmark，結果依賴 GPU、PyTorch、CUDA 與 WSL／Linux 環境。若要得出可用於服務部署的結論，需以實際模型與固定驗證資料檢查 FP16 數值品質。與原生 Linux 或其他 GPU 的結果分開報告。

## 11. 實驗 6：動態 batching 與請求負載

### 11.1 實驗問題

在固定 request arrival rate 下，等待少量請求組成 microbatch 是否能提高每秒完成請求數？吞吐改善是否值得增加的排隊延遲？

### 11.2 執行方式

`workload/serve.py` 是單 Pod 合成 ResNet inference HTTP service；`workload/loadgen.py` 以固定 offered rate 發送 POST 請求。先建置包含 server 的 GPU image，再執行：

```bash
sudo bash scripts/08-build-workload.sh
REPEATS=3 REQUEST_RATES="100 400 800" BATCH_SIZES="1 2 4 8" DURATION=30 CONCURRENCY=128 MAX_WAIT_MS=5 bash scripts/18-dynamic-batching.sh
```

預設會在 exclusive 模式比較 batch 1、2、4、8；batch 1 使用 0 ms 等待，其餘使用 `MAX_WAIT_MS`，每個 offered rate 各跑三輪。若要改設定，可用 `BATCH_SIZES`、`REQUEST_RATES`、`MAX_WAIT_MS`、`DURATION` 與 `CONCURRENCY` 環境變數。例如：

```bash
BATCH_SIZES="1 2 4 8" REQUEST_RATES="100 250 300 350 400 450" \
  REPEATS=3 DURATION=30 CONCURRENCY=256 MAX_WAIT_MS=5 \
  bash scripts/18-dynamic-batching.sh
```

輸出在 `results/dynamic-batching-<時間>/`：`requests.csv`、`summary.md`、每種 repeat／batch／offered-rate 條件獨立的 `gpu-r<repeat>-b<batch>-rate<rate>.csv`、GPU 取樣窗口時間、server log、port-forward log 與 session log。GPU sampler 在固定請求到達時間結束時停止，不會等候 loadgen 清空未完成請求，避免把尾端排隊清空時的閒置樣本併入 GPU 使用率平均值；仍有約一秒取樣解析度及窗口邊界誤差。`requests.csv` 記錄排定／完成／失敗／丟棄請求數、throughput、每筆請求 p50/p99 及實際平均 batch size；`summary.md` 將請求指標和每條件 GPU 平均／中位／峰值利用率、非零樣本比例及顯存摘要放在一起。

實驗結束時 `scripts/19-dynamic-batching-summary.py` 會自動依 offered rate 與 max batch 彙整重複輪次平均值，另存 `summary.md`。也可對既有資料手動產生摘要：

```bash
python3 scripts/19-dynamic-batching-summary.py \
  --csv results/dynamic-batching-<時間>/requests.csv
```

### 11.3 判讀與限制

- 同一 offered rate 對照 batch 1 與 batch 8，檢查完成 throughput 是否增加，並同時看 p50/p99、failed／dropped requests 與平均實際 batch size。
- 這個服務使用隨機權重及合成 GPU 輸入；HTTP body 不含真實影像。它量到請求佇列、batch 等待及模型推論，不代表真實資料搬移、模型精度或 production serving 效能。
- 只有一個服務 Pod，整卡 GPU samples 不能歸因到每筆 request。需在真實模型與資料管線下再驗證，並明確設定可接受的 latency SLA。
- WSL2 可執行此對照；結果只代表該 WSL2／RTX 4050 環境，不與原生 Linux 或 RTX 4080 SUPER 的正式數據合併。

### 11.4 WSL2 RTX 4050 初步結果

`results/dynamic-batching-20261221-031823/requests.csv` 共 3 輪，固定 `max_batch=8`、`max_wait_ms=5`，與 `max_batch=1` 比較。下表為三輪算術平均：

| Offered load | 設定 | 完成吞吐量 (req/s) | p50 (ms) | p99 (ms) | 平均 batch | 平均丟棄請求/輪 |
|---:|---|---:|---:|---:|---:|---:|
| 100 req/s | batch 1 | 100.00 | 7.9 | 10.4 | 1.00 | 0 |
| 100 req/s | batch 8 | 100.00 | 13.8 | 18.4 | 1.01 | 0 |
| 400 req/s | batch 1 | 26.88 | 5511.5 | 13470.2 | 1.00 | 11194 |
| 400 req/s | batch 8 | 400.00 | 13.6 | 26.3 | 4.10 | 0 |
| 800 req/s | batch 1 | 29.44 | 5062.5 | 10453.0 | 1.00 | 23118 |
| 800 req/s | batch 8 | 35.60 | 4112.1 | 14504.6 | 6.94 | 22933 |

初步觀察：100 req/s 時 batching 沒提高吞吐，並增加約 6 ms 的 p50 延遲；400 req/s 時 batch 8 完成所有已排定請求，而 batch 1 僅約 26.9 req/s 且有大量丟棄，顯示合批在此負載區間大幅改善服務承載能力；800 req/s 時 batch 8 僅小幅增加吞吐，兩種設定都丟棄大部分請求，表示已超出目前服務與負載產生器設定的可承載範圍。

丟棄數是負載產生器因併發上限 128 已滿而未送出的排定請求，不是服務端 HTTP 錯誤。p50/p99 只根據完成請求計算；800 req/s 的延遲因此不能代表全部 offered load。這組數據支持「動態 batching 可在適當負載下提高吞吐，但低負載會增加延遲、極高負載仍會超載」的初步結論，尚不能證明 GPU utilization 已提高。GPU samples 是整卡取樣，且 workload 為合成輸入與隨機權重。

舊一輪只保存整場實驗的 GPU samples，無法按 batch 條件回推利用率。下一輪腳本已改為每個 batch／offered-rate 條件獨立取樣，建議在 250–500 req/s 間增加負載點，並調整 `MAX_BATCH`、`MAX_WAIT_MS` 與 `CONCURRENCY`，記錄成功率、丟棄率和 latency SLA；併發上限應足以承載測試負載，避免把負載產生器的送出上限誤認為服務容量。

## 12. 實驗 7：Time-slicing Pod 級 GPU 指標可行性

### 12.1 目的與量測邊界

測試 DCGM Exporter 能否把共享 GPU 的 process 指標映射到 `gpu-bench-*` Pod。新版 DCGM Exporter 支援 time-sharing 的 per-process GPU utilization 與記憶體指標；GPU utilization ratio 不是 SM occupancy。`DCGM_FI_PROF_SM_ACTIVE` 只有在樣本本身帶有 workload Pod label 時，才可當成 Pod 級 SM 活躍度；沒有 Pod label 的值仍是整卡值。

### 12.2 執行方式

腳本以官方 Helm chart 安裝/更新 DCGM Exporter，開啟 `--kubernetes-virtual-gpus`，再切到 time-slicing，測 1、2、4 個 inference Pods，逐秒保存 exporter Prometheus 指標。需要 `helm`、可用的 k3s、已建置 `gpu-bench:0.1` image，以及可讀取的 Kubelet PodResources socket。

```bash
bash scripts/20-pod-gpu-metrics.sh
```

可調整實驗參數：

```bash
POD_COUNTS="1 2 4" DURATION=30 BATCH_SIZE=16 WARMUP=20 START_DELAY=30 \
  bash scripts/20-pod-gpu-metrics.sh
```

輸出在 `results/pod-gpu-metrics-<時間>/`，包含每個 Pod 數量的 `pods-<n>.prom` 原始 metrics、benchmark CSV、Exporter log、port-forward log 及 session log。檢查指標是否帶 workload Pod 標籤：

```bash
grep -E 'DCGM_FI_DEV_GPU_UTIL_RATIO.*pod="gpu-bench-' results/pod-gpu-metrics-*/pods-*.prom
grep -E 'DCGM_FI_PROF_SM_ACTIVE.*pod="gpu-bench-' results/pod-gpu-metrics-*/pods-*.prom
```

### 12.3 判讀與限制

- `DCGM_FI_DEV_GPU_UTIL_RATIO` 若按 Pod 分開輸出，可作為 per-process GPU utilization 指標；記憶體可看 `DCGM_FI_DEV_FB_USED_BYTES`。先確認不同 Pod 的數值不是同一個整卡值被重複標記。
- 要聲稱取得 Pod 級 SM 活躍度，必須看到帶 `pod="gpu-bench-N"` 標籤的 `DCGM_FI_PROF_SM_ACTIVE`。沒有 Pod 標籤的 SM_ACTIVE 只能說明整卡狀態。
- GeForce 上 DCGM 有功能限制，WSL2 也可能無法提供 process visibility。若沒有 workload Pod label，腳本會警告並保留原始資料；這表示目前平台無法完成歸因，不能拿整卡數據代替 Pod 級結果。
- 若 WSL2 無法歸因，較可靠的後續方式是在原生 Linux GPU 主機驗證；若研究問題要求 kernel 級 SM 活動，再用 CUPTI/Nsight 對每個 Pod 的 CUDA process 做 profiling，並記錄 profiler overhead。

### 12.4 WSL2 RTX 4050 初步結果

`results/pod-gpu-metrics-20261221-125605/`、`130536/` 與 `131126/` 中，DCGM Exporter 啟動，但沒有取得可靠的 workload Pod 指標。第一輪有 Pod labels、值為 0；後兩輪沒有 Pod-labeled samples。整卡 GPU utilization ratio 曾非零，因此不能把 Pod 級零值解讀成 Pod 沒有用 GPU。

第三輪的 DaemonSet YAML 確認 `hostPID: true`，並把 hostPath `/var/lib/kubelet/pod-resources` 掛到 Exporter Pod；使用者也確認 `kubelet.sock` 存在。因此 PodResources socket 缺失與 hostPID 未設都已排除。Exporter log 仍出現 NVML `GetComputeRunningProcesses` 的 `slice bounds out of range` panic，以及 PID 到 Pod 映射警告；目前主要的 per-process 歸因阻礙是 exporter 的 NVML process-query 路徑在此環境失敗。

Exporter 另明確回報 RTX 4050 所屬 GPU group 不支援 DCP profiling，並略過 profiling metrics；三輪都沒有 Pod-labeled `DCGM_FI_PROF_SM_ACTIVE`。所以目前無法用 DCGM 在此 RTX 4050/WSL2 環境取得 Pod 級 SM activity。後續若必須量 kernel 級 SM 活動，需改用 CUPTI/Nsight 並記錄 profiling overhead；若只要 process GPU utilization，也要先解決 exporter 的 NVML process-query panic，再驗證各 Pod 值是否非零且彼此可區分。

## 13. 實驗 8：PyTorch Profiler/CUPTI Pod 級 CUDA kernel trace

### 13.1 目的與量測定義

在每個 benchmark Pod 自己的 PyTorch process 內啟用 `torch.profiler` CUDA activity，輸出 CUPTI-backed Chrome trace。每個 trace 按 Pod 分開，可量出 kernel event 數、kernel duration 分布，以及 `sum(kernel duration) / Pod profile wall time`。這個 `kernel-time ratio` 是 per-Pod kernel 活動 proxy，不是 SM active、SM occupancy 或整卡 GPU utilization；若多 stream kernel 重疊，ratio 也可能超過 100%。Profiler 本身會增加 overhead，因此數據作為探索性結果，需與未 profiling 的 `09-run-workload.sh` benchmark 對照。PyTorch Profiler 支援 CUDA activity 與 Chrome trace 匯出。[PyTorch Profiler](https://docs.pytorch.org/docs/stable/profiler.html)

### 13.2 執行方式

先把 profiler workload 加入 image 並匯入 k3s，接著在 time-slicing 下同步跑 1、2、4 Pods：

```bash
sudo bash scripts/08-build-workload.sh
POD_COUNTS="1 2 4" REPEATS=3 DURATION=30 BATCH_SIZE=16 \
  WARMUP_STEPS=10 START_DELAY=90 \
  bash scripts/21-pod-kernel-profile.sh
```

輸出在 `results/pod-kernel-profile-<時間>/`：`pod-kernel-profile.csv` 是每個 Pod 每輪的摘要，`summary.md` 按併發 Pod 數彙整，`r*-n*-pod*.json` 保存每個 Pod 的數值，`*-pod*.log` 保存完成日誌。腳本從 Pod logs 擷取 `PROFILE_SUMMARY` JSON；完整 Chrome trace 在 Pod 內產生後即刪除，不需用 `kubectl cp` 連接已完成的 Pod。若 PyTorch/CUPTI 沒匯出 CUDA kernel events，Pod 會失敗並留下 log，不應把空 trace 解讀成 GPU 閒置。

### 13.3 判讀與限制

- 比較 Pod 數增加時每個 Pod 的 kernel-time ratio、kernel 次數與 kernel duration 分布，並同時查看 `summary.md` 與原先未 profiling 的 throughput/latency。
- 這測得的是每個 Pod process 的 CUDA kernel trace，不會讀取 GPU SM hardware counters，所以不能直接回答每個 Pod 的 SM occupancy。此方法在目前 GeForce/WSL2 上是否能輸出 CUPTI CUDA kernel events，必須先以實際 trace 驗證。
- 若要讀 SM hardware counters，Nsight Compute 可量 kernel counters，但會序列化受 profiling 的 kernel launches，並帶來額外 overhead；不應用這些受干擾的數值宣稱原本 time-slicing 的自然重疊行為。[Nsight Compute Profiling Guide](https://docs.nvidia.com/nsight-compute/ProfilingGuide/index.html)

## 14. 實驗 9：未 profiling 的 Pod 擴展與整卡 GPU 取樣

### 14.1 目的

使用一般 benchmark 執行 ResNet-18 inference，不開 PyTorch Profiler，重複比較 time-slicing 下 1、2、4 Pods 的總 throughput、Pod latency 與整卡 GPU 使用率。此實驗用來判斷增加 Pod 是否增加實際處理量，以及這個 workload 下是否存在整卡 GPU 忙碌度低的現象。GPU 取樣是整卡資料，不會指認個別 Pod 或提供 SM occupancy。

### 14.2 執行方式

先建立 workload image，再執行新增的 `scripts/23-unprofiled-pod-scaling.sh`。腳本固定 batch size、warmup 和測量時間，輪替 1、2、4 Pods 的執行順序，以降低測試順序造成的時鐘、溫度和 GPU clock 影響。

```bash
sudo bash scripts/08-build-workload.sh
bash scripts/23-unprofiled-pod-scaling.sh
```

可調整重複數、測量時間與 batch size：

```bash
POD_COUNTS="1 2 4" REPEATS=5 DURATION=30 BATCH_SIZE=16 \
  WARMUP=20 START_DELAY=60 bash scripts/23-unprofiled-pod-scaling.sh
```

結果寫入 `results/unprofiled-pod-scaling-<時間>/`：`summary.md` 含各 Pod 數的平均 throughput、latency 與 GPU 取樣；各輪 CSV、log 和原始 GPU samples 也會一併保留。GPU 統計依 Pod 的 `started_at` 和 `finished_at` 裁切取樣窗口，不把預熱前的等待時間算入平均。

### 14.3 WSL2 RTX 4050 實測結果

`results/unprofiled-scaling-20261221-141421/` 為 5 輪未 profiling 測試，ResNet-18 inference、batch 16、time-slicing。總 throughput 是同一輪所有 Pod 的 throughput 相加；Pod p50 是各 Pod p50 平均；p99 取該輪最慢 Pod 的 p99。

| 同時 Pods | 總 throughput 平均（images/s） | 總 throughput 範圍 | Pod p50 平均（ms） | 最慢 Pod p99 平均（ms） | 整卡 GPU 平均使用率 | GPU memory 平均（MiB） |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 1,622.5 | 1,608.1–1,633.1 | 9.73 | 10.27 | 98.36% | 319 |
| 2 | 1,200.0 | 1,196.1–1,205.2 | 26.34 | 29.11 | 99.94% | 638 |
| 4 | 1,196.3 | 1,193.9–1,199.4 | 52.75 | 57.92 | 100.00% | 1,275 |

在這組設定下，1 Pod 的整卡 GPU 平均使用率已達 98.36%。增加到 2 Pods 時，總 throughput 比 1 Pod 低約 26%；4 Pods 的 throughput 仍與 2 Pods 接近，但 Pod latency 繼續上升。這代表目前 workload 已接近整卡忙碌，增加 time-slicing Pods 沒增加總完成量，反而增加延遲。結果不支持「此 workload 下 GPU 使用率低」，也不能單獨證明 Kubernetes 相對裸機或 Docker 有額外成本。

### 14.4 與其他實驗的對照與限制

- 結果和 `scripts/17-throughput-optimization.sh scaling` 既有的 batch 16 Pod 擴展測試趨勢相同：1 Pod 約 1,615 images/s、2 Pods 約 1,199 images/s、4 Pods 約 1,190 images/s。這次再以 5 輪測量重現，增加了對趨勢可重現性的信心。
- 這與前次 PyTorch Profiler/CUPTI 看到 Pod 增加時 kernel 延遲變長的方向一致；本節不開 profiler，因此 throughput/latency 適合用來描述正常執行表現。
- Dynamic batching 是網路請求服務工作負載，過去取得約 30–40% 整卡 GPU utilization；本節是持續送入推論的 benchmark，測得約 98–100%。兩者說明 GPU 使用率受請求模式與 workload 影響，不能混成同一條件比較。
- 測得的 GPU utilization 是整卡 `nvidia-smi` 樣本，不是每 Pod 使用率、SM utilization 或 SM occupancy。對照裸機、Docker 與 Kubernetes 需用相同 workload、batch、precision 及重複次數另行實驗。

### 14.5 裸機／Docker／Kubernetes 對照

Pod scaling 腳本只比較 Kubernetes 內的 Pod 數量，不包含裸機或 Docker。專案已有的 `scripts/17-throughput-optimization.sh layers` 會用相同 `workload/bench.py`、batch、precision、warmup 和測量時間，交錯量裸機 Python、Docker container 和 Kubernetes exclusive 單 Pod。下列執行需要可用的 CUDA 主機 Python，以及支援 `--gpus all` 的 Docker runtime：

```bash
DOCKER="sudo docker" \
PYTHON="$HOME/miniconda3/envs/k8s_exp/bin/python" \
OPT_REPEATS=5 BATCH_SIZE=16 DURATION=30 WARMUP=20 START_DELAY=60 \
  bash scripts/17-throughput-optimization.sh layers
```

`PYTHON` 請指向你的 Conda environment 中已安裝 torch/torchvision 的 Python。`DOCKER="sudo docker"` 可用於目前需要 sudo 才能連線 Docker socket 的 WSL 環境。輸出在 `results/exploratory-optimization-<時間>/execution-layers.csv`；三個執行層的每輪 throughput、p50/p99 都保留在 CSV。目前尚無這組 WSL2 裸機／Docker／Kubernetes 實測結果，完成後才能估計 container/Kubernetes overhead；且這是單 Pod exclusive 基準，不代表 time-slicing 多 Pod 的對照。
