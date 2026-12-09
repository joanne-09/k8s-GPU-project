# A：GPU 共享環境建置與驗收

## 目前結果

已準備可執行的分階段建置腳本，尚未在此電腦完成安裝。2026-12-09 實際執行 `wsl -d Ubuntu -- bash -lc ...` 時收到 `Wsl/E_ACCESSDENIED`，因此無法進入 Ubuntu。詳見 [驗證狀態](validation/STATUS.md)。

實際 GPU 為 RTX 4050 Laptop、6GB，Windows 驅動 610.91。計畫書的 RTX 5070 Ti 16GB 不適用於本機的記憶體預算。先做 CUDA 與共享可行性驗證，正式 baseline 和 MPS 比較使用原生 Linux；WSL 結果應另列為 WSL，不能稱為 bare metal。

這份流程針對單機 Ubuntu x86_64，使用 NVIDIA Container Toolkit → K3s 內建 containerd → NVIDIA device plugin。無須另外安裝 Docker、Podman、獨立 containerd 或 Helm CLI。K3s 會自動辨識 NVIDIA runtime；不要將通用 containerd 教學的 `/etc/containerd/config.toml` 誤當成 K3s 使用的設定檔。[K3s 官方說明](https://docs.k3s.io/advanced)

## 1. 在 Windows 手動開啟 Ubuntu

在你自己的 PowerShell 執行：

```powershell
wsl -d Ubuntu
```

若你的終端機也收到 `Wsl/E_ACCESSDENIED`，先停止安裝。保留錯誤文字，再檢查自己的 WSL／Windows 權限；此專案腳本不能修復該 Windows 存取限制。

進入 Ubuntu 後檢查：

```bash
cat /etc/os-release
ps -p 1 -o comm=
/usr/lib/wsl/lib/nvidia-smi
```

WSL 使用 Windows GPU 驅動，不要安裝 `cuda-drivers`、`nvidia-driver-*` 或會連帶安裝 Linux 顯示驅動的 CUDA meta package。容器中已含編譯工具，主機不用安裝完整 CUDA Toolkit。[NVIDIA WSL 指引](https://docs.nvidia.com/cuda/wsl-user-guide/)

若 PID 1 不是 `systemd`，用 `sudoedit /etc/wsl.conf`，在原有設定中加入或修改以下區段，保留其他內容：

```ini
[boot]
systemd=true
```

儲存工作並關閉 Ubuntu，在 PowerShell 執行 `wsl --terminate Ubuntu`，再重新開啟 Ubuntu。這會停止該 Ubuntu 發行版內的程序，不會停止其他發行版。再次確認 PID 1 為 systemd。

## 2. 複製專案腳本到 Linux 檔案系統

以下都在 Ubuntu 執行。建議放在 Linux 家目錄，避免 Windows 掛載磁碟的權限與效能差異：

```bash
mkdir -p ~/gpu-sharing-a
cp -r '/mnt/c/Virtualization technology and its applications/Final Project/environment' ~/gpu-sharing-a/
cd ~/gpu-sharing-a/environment
mkdir -p validation
bash scripts/01-preflight.sh
```

看到 `PREFLIGHT PASS` 才繼續。此檢查只代表主機基本條件通過。若目標目錄已存在，先保留舊的 validation 結果，避免複製時混用不同版本。

## 3. 安裝 Toolkit 與 K3s

```bash
set -o pipefail
bash scripts/02-install.sh 2>&1 | tee validation/install.txt
```

需要網路及 `sudo`。腳本會增加 NVIDIA apt repository、安裝固定版本 Toolkit、將 NVIDIA runtime 設為 legacy 模式、下載 K3s 安裝程式並建立 systemd 服務，最後提交 device plugin HelmChart。kubeconfig 保持 600 權限。它不安裝顯示驅動，也不覆蓋現有 K3s 叢集。

固定候選版本：K3s `v1.32.5+k3s1`、Toolkit `1.20.2-1`、device plugin `0.17.1`、CUDA 映像 `12.8.1-devel-ubuntu24.04`。這是重現用的起始組合，尚未在本機驗證。apt 找不到固定版本或映像不存在時，停止並保留錯誤，不能把安裝視為成功。修改版本需同步修改 `versions.env` 與 HelmChart 的 `spec.version`；正式交付應再記錄成功的映像 digest。

Toolkit 套件來源與安裝方式依 [NVIDIA 官方安裝文件](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)；K3s 安裝程式本身由官方站台下載，雜湊記錄於 validation，但該記錄不是事先驗證的信任憑證。

安裝中斷後若已有 K3s，腳本會拒絕重新安裝；先查看現況，不要為了重跑而直接移除叢集：

```bash
sudo systemctl status k3s --no-pager
sudo k3s kubectl get nodes
sudo k3s kubectl get pods -A
sudo grep nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml
sudo k3s kubectl get runtimeclass nvidia
```

## 4. 驗證獨立容器真的能執行 CUDA

```bash
bash scripts/02a-container-smoke.sh
```

這一步使用 K3s containerd 的 `ctr` 直接執行容器，不依賴 GPU resource 排程。映像含 nvcc，第一次下載可能較久。程式分配小量記憶體、執行 kernel、讀回資料檢查，並保留 context 約 30 秒。成功輸出為 `CUDA smoke PASS`。

編譯採用 `-arch=native`，依容器實際可見的 GPU 選擇架構。這是功能測試，不是效能 benchmark。

## 5. 驗證未共享模式

```bash
bash scripts/03-mode.sh exclusive
bash scripts/04-smoke.sh 1
bash scripts/05-collect.sh
```

預期單張卡的 `nvidia.com/gpu` 可分配數為 1，測試 Pod 完成，log 含 `CUDA smoke PASS`。

此處 exclusive 是「Kubernetes 每張 GPU 只提供一份資源」的設定名稱，不代表已啟用 NVIDIA `EXCLUSIVE_PROCESS` compute mode。

測試完成後清除本專案測試 Pod，才能切換模式：

```bash
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true
```

## 6. 驗證 Time-slicing

```bash
bash scripts/03-mode.sh time-slicing
bash scripts/04-smoke.sh 2
bash scripts/05-collect.sh
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true
bash scripts/04-smoke.sh 4
bash scripts/05-collect.sh
```

預期可分配 GPU 資源為 4，每個 Pod 申請 `nvidia.com/gpu: 1`。測試工具會檢查 CUDA 完成及容器執行時間區間是否重疊；重疊只證明容器同時存在並完成運算，不能證明 GPU kernel 同時執行。

Time-slicing 的 4 replicas 是排程配額數，不是四張實體卡，也不保證各得 25% 算力或隔離的顯示記憶體。兩種 sharing 設定不能同時啟用。[NVIDIA device plugin 文件](https://github.com/NVIDIA/k8s-device-plugin)

WSL 的 NVML／GPU 裝置介面與原生 Linux 存在差異。若插件無法發現 GPU，即使容器 CUDA 已通過，也不能宣稱 K8s Time-slicing 成功；保存日誌，再移到原生 Linux 驗證。

RTX 4050 只有 6GB；B 的模型先使用小 batch。四個 workload 的總記憶體包含每個 CUDA context 與框架成本，不能只估模型權重。

## 7. MPS：僅原生 Linux，尚待驗證

MPS 路徑為候選設定，腳本在 WSL 會直接拒絕。正式 Linux 主機先以 Ubuntu 的 Additional Drivers 或 `ubuntu-drivers devices` 選擇適用 NVIDIA 驅動，重新開機，確認 `nvidia-smi`，再執行上述流程；不要照搬 Windows 驅動版本。

在沒有 GPU 測試 Pod、沒有其他實驗程序使用 GPU 時：

```bash
bash scripts/03-mode.sh mps
sudo k3s kubectl get ds,pods -n nvidia-device-plugin -o wide
sudo k3s kubectl logs -n nvidia-device-plugin ds/nvdp-mps-control-daemon -c mps-control-daemon-ctr
bash scripts/04-smoke.sh 2
bash scripts/05-collect.sh
```

這份 chart 會管理 MPS daemon，不需另外在主機啟動另一個 daemon。MPS daemon Ready、GPU slots 為 4、CUDA 測試成功仍不足以單獨證明 client 已使用 MPS。應在測試進行的另一個終端機執行：

```bash
sudo k3s kubectl exec -n nvidia-device-plugin ds/nvdp-mps-control-daemon -c mps-control-daemon-ctr -- sh -lc 'find /mps -type p -name control -print'
```

從輸出取得 control pipe 的父目錄，設定該容器內的 `CUDA_MPS_PIPE_DIRECTORY`，透過 `nvidia-cuda-mps-control` 查詢 `get_server_list`、`get_client_list <server-pid>`；實際可用命令以安裝版本為準。保存 client PID 與測試容器的對應證據，才將 MPS 標記為驗收通過。若查不到 pipe 或 client，不得將其當成 MPS 結果。

device plugin 的 MPS 屬實驗功能，6GB 卡使用四份配置時也可能受記憶體限制。MPS 的 Linux 平台要求與限制見 [MPS 文件](https://docs.nvidia.com/deploy/mps/latest/when-to-use-mps.html)；不能假設所有 GeForce／驅動組合都已通過本專案驗證。

## 8. 診斷、停止與交付

卡住時先收集：

```bash
sudo k3s kubectl get pods -A -o wide
sudo k3s kubectl get events -A --sort-by=.lastTimestamp
sudo k3s kubectl describe helmchart nvdp -n kube-system
sudo k3s kubectl logs -n nvidia-device-plugin ds/nvdp -c nvidia-device-plugin-ctr
sudo journalctl -u k3s -n 100 --no-pager
bash scripts/05-collect.sh
```

常見狀況：

| 現象 | 檢查方向 |
|---|---|
| `PID 1 is not systemd` | 回到第 1 節設定 WSL systemd |
| `Insufficient nvidia.com/gpu` | 確認 plugin Ready、node allocatable、其他 GPU Pods 的配額 |
| `ImagePullBackOff` | 查看事件、網路及 registry 存取 |
| 找不到 NVML／GPU | 區分 WSL 主機、容器 runtime 與 plugin 的失敗層級 |
| `CUDA out of memory` | 降低 workload 記憶體需求，停止其他 GPU 工作 |
| slots 正確但 CUDA 失敗 | 不能視為驗收通過，保存 Pod log 及 runtime 錯誤 |

清除測試與恢復未共享模式：

```bash
sudo k3s kubectl delete pods -n gpu-lab -l app=gpu-smoke --wait=true
bash scripts/03-mode.sh exclusive
sudo systemctl stop k3s
# 下次恢復
sudo systemctl start k3s
```

交付 A 的成果時提供本目錄與 validation 實測結果。收集工具會保存版本、Pod imageID、共享設定及日誌，不收集 kubeconfig/token。日誌可能包含主機名稱、IP，分享前自行檢視。每個模式應標記「通過／失敗／未測」，不要以 YAML 寫好取代實機驗證。

腳本在 Linux 家目錄執行後，可將結果複製回 Windows 專案：

```bash
cp -r validation '/mnt/c/Virtualization technology and its applications/Final Project/environment/'
```

正式實驗固定 GPU、驅動、映像與工作負載，接電源並維持相同功耗條件。同一時間只有一位組員執行實驗。WSL、原生 Linux 或不同 GPU 的結果分開記錄。
