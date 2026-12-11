# A 環境驗收實驗：發現與問題

實驗日期：2026-12-11
執行者：A
操作步驟與完整版本資訊見 [README](../README.md) 與 [basic-experiment.md](basic-experiment.md)。

## 1. 實驗環境

| 項目 | 內容 |
|---|---|
| 主機 | 原生 Ubuntu 24.04.4，kernel 6.17.0-35-generic，cgroup v2 |
| GPU | RTX 5070 Ti，16GB，驅動 570.211.01（CUDA 12.8） |
| K8s | K3s v1.32.5+k3s1，單節點 |
| GPU 分配 | NVIDIA Container Toolkit 1.20.2（legacy 模式）、device plugin 0.17.1 |
| 共享設定 | time-slicing 與 MPS 都設 replicas = 4 |
| 測試程式 | `cuda/smoke.cu`（300 次小 kernel，保留 context 約 30 秒）、`cuda/memlimit.cu`（配置記憶體到失敗） |

## 2. 驗收結果

| 模式 | Pod 數 | 結果 | 備註 |
|---|---:|---|---|
| Exclusive | 1 | 通過 | 可分配 `nvidia.com/gpu` = 1 |
| Time-slicing | 1／2／4 | 通過 | 可分配 4；Pod 執行區間重疊 30–31 秒 |
| MPS | 2／4 | 通過 | 可分配 4；確認每個 Pod 都是 MPS client |
| MPS 對照組 `mps-r2`（replicas 2） | 2 | 通過 | 可分配 2；每個 client 50% SM；2 個 Pod 皆為 MPS client（12/11 補做） |

先前在 WSL2（RTX 4050 Laptop 6GB）只驗證了 exclusive 與 time-slicing，MPS 這次是第一次實測。

## 3. 重要發現

### 3.1 MPS 會自動限制每個 Pod 的記憶體與算力

device plugin 在 MPS 模式啟動 daemon 時，會依 replicas 對每個 client 設定上限：

```
set_default_device_pinned_mem_limit 0 4075M
set_default_active_thread_percentage 25
```

也就是每個 Pod 最多約 4GB 記憶體（16GB ÷ 4）、25% 的 SM（100% ÷ 4）。這是預設值，只跑 1 個 Pod 也一樣受限。對照組 `mps-r2`（replicas 2）則設定 `8151M` 與 `50`。

用 `memlimit.cu` 實測單一 Pod 能配置的 GPU 記憶體：

| 模式 | `cudaMemGetInfo` free／total | 實際配置上限 |
|---|---|---|
| MPS（replicas 4） | 4007／15847 MiB | 3840 MiB |
| MPS（replicas 2，`mps-r2`） | 8034／15847 MiB | 7936 MiB |
| Time-slicing | 15537／15847 MiB | 15360 MiB |

意義：

- MPS 有記憶體隔離：一個 Pod 吃不到超過自己那份的記憶體，不會讓其他 Pod OOM。
- Time-slicing 完全沒有記憶體隔離：任一 Pod 都能吃光整張卡。
- 這是兩種機制在隔離性上最直接的差異，可以當報告的重點之一。
- 25% SM 上限已由 B 的試跑實際量到：replicas 4 只跑 1 個 Pod 時，inference 只有 exclusive 的 36%，hog 的矩陣乘法速度約為單獨執行的 1/4，見 `docx/B_exp.md` 3.3、3.4。

### 3.2 Time-slicing 的 replicas 只是排程配額

replicas = 4 代表 K8s 讓 4 個 Pod 各申請 1 份 `nvidia.com/gpu`，不是把 GPU 切成 4 份。它不保證每個 Pod 得到 25% 算力，也沒有記憶體隔離（見 3.1）。

### 3.3 MPS 要用正確的方法才能證明有在用

「分到 4 個 slot」和「CUDA 跑成功」都不能證明 Pod 有走 MPS。這次確認 MPS 生效的證據有三項：

1. 主機上的 MPS server log（`/run/nvidia/mps/nvidia.com/gpu/log/server.log`）出現對應數量的 `Status of client ... is ACTIVE`，Pod 結束後 active client 數依序降到 0。
2. 每個 Pod 內有 device plugin 注入的 `CUDA_MPS_PIPE_DIRECTORY=/mps/nvidia.com/gpu/pipe`。這個變數不會出現在 Pod spec 中，只能進 Pod 查。
3. `nvidia-smi` 顯示 `nvidia-cuda-mps-server`，而各 Pod 的程序類型為 `M+C`（MPS client），time-slicing 下則是 `C`。

原本 README 寫的方法是用 `nvidia-cuda-mps-control` 的 `get_client_list` 查 client，但在容器環境會回傳空白，因為 client 在其他 PID namespace。照原方法 MPS 永遠驗不過。

另外，MPS server 本身佔約 50MiB 的 GPU 記憶體。

### 3.4 eBPF 觀測可行（給 D）

- 容器內載入的 `libcuda.so.570.211.01` 與主機檔案的 inode 相同（8133718），因為 Toolkit 是 bind mount 主機的檔案。所以在主機路徑掛 uprobe，就能抓到所有 Pod 的 CUDA 呼叫。
- bpftrace 的 `cgroup` 值等於 Pod 容器 cgroup 目錄的 inode，可以用來區分每個 Pod。
- 實測 time-slicing 2 Pods：每個容器各 300 次 `cuLaunchKernel`（與 `smoke.cu` 迴圈次數一致），各 16384 bytes 的 `cuMemAlloc_v2`（4096 個 int）。
- 這個版本的 bpftrace 不能把 `cgroup_path()` 當 map key，要先用 cgroup id 統計再對應路徑。
- 用 `timeout` 強制結束 bpftrace 會 core dump，改用 `interval:s:N { exit(); }` 自行結束。

## 4. 遇到的問題與修正

這些都不是 WSL 造成的，而是原本就存在、先前測試沒有觸發的問題。

| 問題 | 現象 | 原因 | 修正 |
|---|---|---|---|
| 切換模式後檢查太早通過 | MPS 第一次跑出現 `Only 0 GPU slots available` | 切完模式後，節點上還是舊模式的 GPU 數量。從 time-slicing（4）切到 MPS（4）時數字相同，檢查直接通過，但新的 plugin 還沒註冊。WSL 上只在 1 與 4 之間切換，所以沒發生 | `03-mode.sh` 改為先等新 plugin 的 log 出現 `Registered device plugin`，再檢查數量 |
| 安裝時節點還沒出現 | `kubectl wait` 回報 `no matching resources found`，安裝中斷 | K3s 剛啟動時節點尚未註冊，屬於時序問題，看機器快慢決定會不會遇到 | `02-install.sh` 先等節點出現再 wait |
| `ds/...` 挑錯 Pod | `kubectl logs ds/nvdp-mps-control-daemon` 報錯 container 不存在 | device plugin 與 MPS daemon 兩個 DaemonSet 的 selector 相同 | 新增 `common.sh` 的 `ds_pod`，用 Pod 名稱查詢；README 指令一併修正 |
| MPS client 查不到 | `get_client_list` 回傳空白 | 見 3.3 | 新增 `scripts/07-mps-verify.sh`，改用 server log、Pod 環境變數與 `nvidia-smi` 驗證 |
| 實驗報告缺段落 | `06-basic-experiment.sh` 的報告只有 exclusive 的證據 | 腳本沒有寫出 time-slicing 的 `test.txt` | 改為把 smoke 輸出存成 `ts-<n>/test.txt` |
| 自動執行時 `sudo -v` 失敗 | 設定免密碼後仍要求密碼 | `sudo -v` 在使用者同時屬於 sudo 群組時仍需密碼 | 改用 `sudo true`；人工執行時兩者行為相同 |

## 5. 對其他組員的影響

| 組員 | 需要注意 |
|---|---|
| B | workload 在 MPS 下每個 Pod 只有約 4GB 記憶體，batch size 要能在 4GB 內跑完；所有 Pod 用相同使用者執行（目前皆為 root） |
| C | MPS 跑 1 個 Pod 也只有 25% SM，擴展性實驗的 1 Pod 數據要特別說明；隔離性實驗中，time-slicing 下的搶資源 Pod 可能讓其他 Pod OOM，MPS 則不會；切換模式前要先刪除所有 GPU Pod |
| D | 直接在主機 `libcuda` 路徑掛 uprobe，以 cgroup id 區分 Pod，範例在 README 第 5 節 |
| E | 3.1 的記憶體上限表格與 3.3 的 `M+C` 證據可直接放進投影片 |

## 6. 尚未驗證與限制

- `02-install.sh` 的等待修正只做過語法檢查，沒有從頭重裝驗證，因為要先移除 K3s 才能重跑。
- MPS 25% SM 上限已由 B 的試跑間接量到（見 3.1），但尚未用專門的算力測試程式直接量測。
- smoke 程式只驗證功能，執行時間不能當效能數據；throughput、latency 要等 B 的 workload。
- HAMi 尚未測試（C 的工作）。
- WSL2 的結果要另外標示，不能當成 bare metal baseline。
- 原始紀錄在 `validation/`，未納入 git，內含主機名稱與 IP。
