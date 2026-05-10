# Claude GCP Besu — 用 Claude 管理 GCP 企業私鏈

> 一次設定，之後只需要和 Claude 對話，就能管理 GCP 上的 Hyperledger Besu 私鏈。

## 這個 Repo 做什麼

傳統上操作 GCP 需要手動開終端機、SSH、輸入指令。  
這個 Repo 提供一個 **一次性設定腳本**，讓 Claude Code 取得操作 GCP 的能力，之後你只需要：

```
你：「幫我啟動 Besu 私鏈」
Claude：直接幫你操作 GCP，不需要你手動做任何事
```

## 架構

```
Windows 電腦
├── bootstrap-claude-gcp.ps1   ← 一次性設定（安裝 gcloud、設定 SSH）
├── claude-gcp-config.json     ← 自動生成的設定檔（git-ignored）
└── besu-gcp/
    ├── setup-infra.sh         ← 建立 GCP 資源（VPC、VM、GCS、IAM）
    ├── setup-node.sh          ← 在 VM 上安裝並啟動 Besu 節點
    ├── check-node.sh          ← 確認節點狀態（peers、區塊高度、餘額）
    └── get-enode.sh           ← 取得 bootnode enode URL
```

## 快速開始

### 前提

- Windows 10/11
- [Claude Code](https://claude.ai/code)（桌面版或 VS Code 擴充）
- Google 帳號 + GCP 專案（有 billing 帳號）

### Step 1：下載 Repo

```powershell
git clone https://github.com/YOUR_USERNAME/claude-gcp-besu.git
cd claude-gcp-besu
```

### Step 2：執行一次性設定

```powershell
.\bootstrap-claude-gcp.ps1 -ProjectId "your-gcp-project-id"
```

腳本會自動：
- 確認 gcloud CLI 已安裝（未安裝會提示下載）
- 引導瀏覽器登入 Google 帳號
- 設定 SSH Key 並修正 Windows 權限
- 生成 `claude-gcp-config.json`

### Step 3：告訴 Claude 你的環境

在 Claude Code 對話中說：

> 「請讀取 `claude-gcp-config.json`，這是我的 GCP 設定」

之後就可以直接說：
- 「幫我在 GCP 上建一條 Besu 私鏈」
- 「幫我確認三個節點的狀態」
- 「把三台 VM 停機」
- 「幫我重啟私鏈」

## Besu 私鏈規格

| 項目 | 值 |
|------|-----|
| 共識機制 | QBFT（企業級 PoA）|
| 節點數量 | 3（跨 US East / Central / West）|
| Chain ID | 1337 |
| 出塊頻率 | 15 秒 |
| VM 規格 | e2-small（約 $0.08/小時）|
| 自動啟動 | systemd 服務 |

## 費用估算

| 項目 | 費用 |
|------|------|
| 3 × e2-small（運行中）| ~$0.08/小時 |
| GCS bucket | 幾乎免費 |
| 停機中的 VM | 只收磁碟費（極低）|

> 不使用時讓 Claude 幫你停機，費用趨近於零。

## 手動建立私鏈流程（首次）

1. 在 GCP Console 手動建立 VPC + 3 個 subnet
2. 執行 `setup-infra.sh`（Claude 會幫你跑）
3. 在每台 VM 執行 `setup-node.sh`（Claude 會幫你跑）

詳細流程請直接詢問 Claude。

## 腳本說明

### `bootstrap-claude-gcp.ps1`
Windows 一次性環境設定。執行後生成 `claude-gcp-config.json`，Claude 讀取此檔案即可知道如何操作 GCP。

### `besu-gcp/setup-infra.sh`
建立 GCP infra 層資源：GCS bucket、Service Account、IAM、Firewall rules、3 台 VM。冪等設計（已存在則略過）。

### `besu-gcp/setup-node.sh`
通用節點腳本。自動偵測 VM label（`node-role=bootnode/member`）決定角色。
- **Bootnode**：生成 genesis（含 funded 帳號）、上傳 GCS、啟動 Besu
- **Member**：從 GCS 下載 genesis + enode、連上私鏈

### `besu-gcp/check-node.sh`
快速健康檢查：peer 數、區塊高度、funded 帳號餘額。

## 測試帳號（PoC 用）

> ⚠️ 此為公開測試私鑰，僅供本地 PoC 使用，請勿用於生產環境。

- 地址：`0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`
- 私鑰：`0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80`
- 餘額：1,000,000 ETH（genesis 預設）

## License

MIT
