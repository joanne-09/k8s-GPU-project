# 最基本實驗：單一 Pod 與 Time-slicing 共享 GPU

## 實驗目的與範圍

驗證同一個 CUDA 工作在「單一 Pod 使用 GPU」及「兩個 Pod 透過 Time-slicing 共用 GPU」時，是否都能成功完成。

本流程使用原生 Ubuntu、K3s 與 NVIDIA device plugin，WSL2 亦可執行。MPS 驗收見 README 的 `scripts/07-mps-verify.sh`。環境建置及故障排除見 [README](../README.md)。

現有 smoke 程式包含 CUDA 編譯、少量運算及固定等待時間，只適合功能驗證。不要使用腳本總耗時比較 GPU 效能，也不要將 WSL 結果稱為 bare metal baseline。

第 2、3 節可用 `bash scripts/06-basic-experiment.sh 1 2 4` 一次完成。

## 1. 確認環境

以下指令均在 Ubuntu 執行：

```bash
cd k8s-GPU-project
set -o pipefail

sudo k3s kubectl get nodes
sudo k3s kubectl get pods -n nvidia-device-plugin
```

確認 Node 為 `Ready`，一般 device plugin Pod（`nvdp-...`）為 `2/2 Running`，再繼續。

實驗期間停止其他 GPU 工作、接上電源，並避免其他組員同時執行實驗。

多行指令不會因前一行失敗而自動停止；以下相依步驟用 `&&` 串接。遇到錯誤時停止下一階段，依 README 排查。

## 2. 實驗一：單一 Pod 使用 GPU

若之前已有實驗結果，先收集保存，再清除本專案的舊測試 Pod：

```bash
if sudo k3s kubectl get namespace gpu-lab >/dev/null 2>&1; then
  sudo k3s kubectl delete pods -n gpu-lab \
    -l app=gpu-smoke --wait=true
fi
```

切換為未共享模式，執行單一 Pod，成功後收集紀錄：

```bash
bash scripts/03-mode.sh exclusive &&
bash scripts/04-smoke.sh 1 &&
bash scripts/05-collect.sh
```

成功條件：

- 顯示 `GPU allocation count PASS: 1`。
- CUDA log 顯示 `CUDA smoke PASS`。
- 測試 Pod 狀態為 `Succeeded`。

可再次查看 Pod：

```bash
sudo k3s kubectl get pods -n gpu-lab -l app=gpu-smoke
```

記下收集腳本輸出的 `Saved ...` 路徑。若測試失敗，先排除錯誤，不進入實驗二；仍可單獨執行 `bash scripts/05-collect.sh` 保存診斷資訊，但收集成功不表示實驗成功。

此處 `exclusive` 指 Kubernetes 對每張 GPU 只提供一份可分配資源，不表示啟用了 NVIDIA `EXCLUSIVE_PROCESS` compute mode。

## 3. 實驗二：兩個 Pod 共享 GPU

確認實驗一的結果已保存，再清除舊測試、啟用 Time-slicing，並執行兩個 Pod：

```bash
sudo k3s kubectl delete pods -n gpu-lab \
  -l app=gpu-smoke --wait=true &&
bash scripts/03-mode.sh time-slicing &&
bash scripts/04-smoke.sh 2 &&
bash scripts/05-collect.sh
```

成功條件：

- 顯示 `GPU allocation count PASS: 4`，表示一張實體 GPU 提供四份邏輯資源。
- 兩個 Pod 都顯示 `CUDA smoke PASS`，且均為 `Succeeded`。
- `Container execution overlap` 大於零。

四份配額不代表四張 GPU，也不保證每份取得 25% 算力或隔離的顯示記憶體。本次只啟動兩個 Pod，不必用滿四份配額。

容器時間重疊且 CUDA 成功，表示兩個容器在重疊的執行期間完成了 CUDA 工作；不能據此證明 GPU kernel 同時執行。

如果容器未觀察到重疊，可能受第一次下載映像或啟動延遲影響。保存此次結果，確認映像已快取，再清除舊測試 Pod 並重跑實驗二；不得把未重疊的結果記為通過。

## 4. 實驗結果

| 項目 | 原生 Linux | WSL2 |
|---|---|---|
| 實驗日期 | 2026-12-11 | 2026-12-10 |
| 執行者 | A | A |
| 主機／核心 | Ubuntu 24.04.4，6.17.0-35-generic | Ubuntu 26.04.1，6.18.58.1-microsoft-standard-WSL2 |
| GPU／顯示記憶體 | RTX 5070 Ti，16GB | RTX 4050 Laptop，6GB |
| NVIDIA 驅動 | 570.211.01 | Windows 610.91 |
| K3s／device plugin | v1.32.5+k3s1／0.17.1 | v1.32.5+k3s1／0.17.1 |
| CUDA 映像 | `nvidia/cuda:12.8.1-devel-ubuntu24.04`，`sha256:520292db…` | 同左 |

| 環境 | 設定 | GPU 邏輯配額 | 測試 Pod 數 | CUDA 全部成功 | 容器時間重疊 |
|---|---|---:|---:|---|---|
| 原生 Linux | exclusive | 1 | 1 | 通過 | 不適用 |
| 原生 Linux | time-slicing | 4 | 1／2／4 | 通過 | 30–31 秒 |
| 原生 Linux | MPS | 4 | 2／4 | 通過，皆為 MPS client（`M+C`） | 30 秒 |
| WSL2 | exclusive | 1 | 1 | 通過 | 不適用 |
| WSL2 | time-slicing | 4 | 4 | 通過 | 31 秒 |

異常與處理紀錄（原生 Linux）：

| 實驗 | 錯誤訊息 | 處理方式 | 重測結果 |
|---|---|---|---|
| 安裝 | `kubectl wait`：`no matching resources found` | K3s 剛啟動時節點尚未註冊；`02-install.sh` 改為先等節點出現 | 通過 |
| MPS 2 Pods | `Only 0 GPU slots available` | 切換模式後舊配額值殘留，新 plugin 未註冊；`03-mode.sh` 改為等 `Registered device plugin` | 通過 |
| MPS 驗證 | `get_client_list` 回傳空白 | client 在其他 PID namespace；改用 MPS server log 與 `nvidia-smi` 的 `M+C` | 通過 |

原始紀錄位於 `validation/`（未納入 git）。每次 `05-collect.sh` 會建立含時間戳記的資料夾；smoke log 則可能在重測時覆寫，若需要保留每次嘗試，請在重測前另行複製保存。

## 5. 結束與還原

確認實驗結果已保存，清除測試 Pod，恢復未共享模式：

```bash
sudo k3s kubectl delete pods -n gpu-lab \
  -l app=gpu-smoke --wait=true &&
bash scripts/03-mode.sh exclusive
```

兩項測試皆通過後，可將 A 的基本環境功能驗證標記為完成。後續接上 B 的實際 workload，固定模型、batch size、暖機與量測方式，再比較 throughput、p50、p99；本次 smoke 結果不作為效能比較數據。

