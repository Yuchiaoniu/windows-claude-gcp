# bootstrap-claude-gcp.ps1
# 一次性設定：讓 Claude 可以直接操作 GCP，不需要手動開 SSH 或 Cloud SDK
# 使用方式：以 PowerShell 執行此腳本
# 前提：需要 Google 帳號和 GCP 專案

param(
    [string]$ProjectId = "",
    [string]$GcpRegion = "us-central1"
)

# ============================================================
# Log 函式
# ============================================================
function Log-Step { Write-Host "`n[$([datetime]::Now.ToString('HH:mm:ss'))] [STEP] $args" -ForegroundColor Cyan }
function Log-Ok   { Write-Host "[$([datetime]::Now.ToString('HH:mm:ss'))] [OK]   $args" -ForegroundColor Green }
function Log-Warn { Write-Host "[$([datetime]::Now.ToString('HH:mm:ss'))] [WARN] $args" -ForegroundColor Yellow }
function Log-Err  { Write-Host "[$([datetime]::Now.ToString('HH:mm:ss'))] [ERROR] $args" -ForegroundColor Red; exit 1 }

Write-Host ""
Write-Host "=================================================" -ForegroundColor Cyan
Write-Host "  Claude GCP 環境設定腳本" -ForegroundColor Cyan
Write-Host "  設定完成後，直接與 Claude 對話即可管理 GCP" -ForegroundColor Cyan
Write-Host "=================================================" -ForegroundColor Cyan

# ============================================================
# Step 1: 確認 OpenSSH 可用
# ============================================================
Log-Step "確認 Windows OpenSSH"
$SSH_EXE = "C:\WINDOWS\System32\OpenSSH\ssh.exe"
if (-not (Test-Path $SSH_EXE)) {
    Log-Warn "OpenSSH 未找到，嘗試安裝..."
    Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
}
Log-Ok "OpenSSH 位置: $SSH_EXE"

# ============================================================
# Step 2: 確認 gcloud CLI
# ============================================================
Log-Step "確認 gcloud CLI 安裝"
$GCLOUD = Get-Command gcloud -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
if (-not $GCLOUD) {
    # 嘗試常見安裝位置
    $candidates = @(
        "$env:LOCALAPPDATA\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd",
        "$env:ProgramFiles\Google\Cloud SDK\google-cloud-sdk\bin\gcloud.cmd"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { $GCLOUD = $c; break }
    }
}
if (-not $GCLOUD) {
    Write-Host ""
    Write-Host "gcloud CLI 未安裝。請前往以下網址下載安裝後重新執行此腳本：" -ForegroundColor Yellow
    Write-Host "https://cloud.google.com/sdk/docs/install" -ForegroundColor Yellow
    Log-Err "請先安裝 gcloud CLI"
}
Log-Ok "gcloud 位置: $GCLOUD"

$GSUTIL = $GCLOUD -replace "gcloud.cmd", "gsutil.cmd"

# ============================================================
# Step 3: 確認 gcloud 已登入
# ============================================================
Log-Step "確認 gcloud 登入狀態"
$authOutput = & $GCLOUD auth list --format="value(account)" 2>&1
if (-not $authOutput -or $authOutput -match "No credentialed accounts") {
    Write-Host ""
    Write-Host "尚未登入 GCP，即將開啟瀏覽器進行 Google 帳號驗證..." -ForegroundColor Yellow
    & $GCLOUD auth login
    $authOutput = & $GCLOUD auth list --format="value(account)" 2>&1
    if (-not $authOutput) { Log-Err "登入失敗，請重試" }
}
$GCP_ACCOUNT = $authOutput | Select-Object -First 1
Log-Ok "已登入帳號: $GCP_ACCOUNT"

# ============================================================
# Step 4: 設定 GCP Project
# ============================================================
Log-Step "設定 GCP Project"
if (-not $ProjectId) {
    Write-Host ""
    $projects = & $GCLOUD projects list --format="table(projectId,name)" 2>&1
    Write-Host $projects
    Write-Host ""
    $ProjectId = Read-Host "請輸入要使用的 Project ID"
}
& $GCLOUD config set project $ProjectId --quiet 2>&1 | Out-Null
Log-Ok "Project 設定為: $ProjectId"

# ============================================================
# Step 5: 生成 gcloud SSH Key
# ============================================================
Log-Step "設定 SSH Key"
$SSH_KEY = "$env:USERPROFILE\.ssh\google_compute_engine"
if (-not (Test-Path $SSH_KEY)) {
    Log-Warn "SSH key 不存在，透過 gcloud 生成..."
    & $GCLOUD compute config-ssh --quiet 2>&1 | Out-Null
}
if (-not (Test-Path $SSH_KEY)) {
    Log-Err "SSH key 生成失敗，請手動執行: gcloud compute config-ssh"
}
Log-Ok "SSH key 位置: $SSH_KEY"

# ============================================================
# Step 6: 修正 SSH Key 權限（OpenSSH 要求）
# ============================================================
Log-Step "修正 SSH key 權限"
icacls $SSH_KEY /inheritance:r /grant:r "${env:USERNAME}:R" 2>&1 | Out-Null
Log-Ok "SSH key 權限修正完成"

# ============================================================
# Step 7: 偵測 GCE SSH Username
# ============================================================
Log-Step "偵測 GCE SSH Username"
$PUB_KEY = Get-Content "$SSH_KEY.pub" -ErrorAction SilentlyContinue
$GCE_USER = ""
if ($PUB_KEY) {
    $keyComment = ($PUB_KEY -split " ")[-1]
    # gcloud 用 Windows 本機 username 作為 GCE username
    if ($keyComment -match "\\(\w+)@") {
        $GCE_USER = $Matches[1]
    } elseif ($keyComment -match "^(\w+)@") {
        $GCE_USER = $Matches[1]
    }
}
if (-not $GCE_USER) {
    $GCE_USER = Read-Host "無法自動偵測 GCE username，請手動輸入（通常是你的 Windows 使用者名稱）"
}
Log-Ok "GCE SSH Username: $GCE_USER"

# ============================================================
# Step 8: 儲存設定檔（供 Claude 使用）
# ============================================================
Log-Step "儲存設定檔"
$config = @{
    projectId   = $ProjectId
    gcpAccount  = $GCP_ACCOUNT
    gcpRegion   = $GcpRegion
    gcloudPath  = $GCLOUD
    gsutilPath  = $GSUTIL
    sshExe      = $SSH_EXE
    sshKeyPath  = $SSH_KEY
    sshUser     = $GCE_USER
    setupAt     = (Get-Date -Format "yyyy-MM-dd HH:mm:ss")
}
$configPath = "$PSScriptRoot\claude-gcp-config.json"
$config | ConvertTo-Json | Set-Content $configPath -Encoding UTF8
Log-Ok "設定檔已儲存: $configPath"

# ============================================================
# 完成
# ============================================================
Write-Host ""
Write-Host "=================================================" -ForegroundColor Green
Write-Host "  設定完成！" -ForegroundColor Green
Write-Host "=================================================" -ForegroundColor Green
Write-Host ""
Write-Host "Project ID  : $ProjectId" -ForegroundColor White
Write-Host "GCP 帳號    : $GCP_ACCOUNT" -ForegroundColor White
Write-Host "SSH User    : $GCE_USER" -ForegroundColor White
Write-Host "設定檔      : $configPath" -ForegroundColor White
Write-Host ""
Write-Host "下一步：" -ForegroundColor Cyan
Write-Host "  1. 將此設定告訴 Claude（或讓 Claude 讀取 claude-gcp-config.json）"
Write-Host "  2. 說「幫我建立 Besu 私鏈」或「幫我管理 GCP」即可開始"
Write-Host ""
