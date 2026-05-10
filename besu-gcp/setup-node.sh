#!/usr/bin/env bash
# setup-node.sh — 在 GCP VM 上安裝並啟動 Hyperledger Besu 節點
# 執行方式：sudo bash ~/setup-node.sh
set -euo pipefail

# ============================================================
# 設定變數
# ============================================================
PROJECT_ID="${PROJECT_ID:-level-up-374308}"
BUCKET_NAME="${BUCKET_NAME:-level-up-374308-besu-chain}"
BESU_DIR="/opt/besu"
BESU_DATA="${BESU_DIR}/data"

VM_BOOTNODE="besu-bootnode"
VM_MEMBER1="besu-member-1"
VM_MEMBER2="besu-member-2"

# 預先資助的測試帳號（Hardhat 測試帳號 #0）
# 私鑰: 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
FUNDED_ADDRESS="f39Fd6e51aad88F6F4ce6aB8827279cffFb92266"
FUNDED_BALANCE="0xD3C21BCECCEDA1000000"  # 1,000,000 ETH

# ============================================================
# Log 函式
# ============================================================
log_step() { echo ""; echo "[$(date +%H:%M:%S)] [STEP] $*"; }
log_ok()   { echo "[$(date +%H:%M:%S)] [OK]   $*"; }
log_warn() { echo "[$(date +%H:%M:%S)] [WARN] $*"; }
log_err()  { echo "[$(date +%H:%M:%S)] [ERROR] $*" >&2; exit 1; }

# ============================================================
# 環境偵測
# ============================================================
log_step "偵測 Internal IP"
INTERNAL_IP=$(curl -sf \
  -H "Metadata-Flavor: Google" \
  "http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/ip") \
  || log_err "無法取得 Internal IP"
log_ok "Internal IP: ${INTERNAL_IP}"

log_step "偵測節點角色"
VM_NAME=$(curl -sf \
  -H "Metadata-Flavor: Google" \
  "http://metadata.google.internal/computeMetadata/v1/instance/name") \
  || log_err "無法取得 VM 名稱"
ZONE_FULL=$(curl -sf \
  -H "Metadata-Flavor: Google" \
  "http://metadata.google.internal/computeMetadata/v1/instance/zone")
ZONE="${ZONE_FULL##*/}"

NODE_ROLE=$(gcloud compute instances describe "${VM_NAME}" \
  --zone="${ZONE}" --format="value(labels.node-role)" 2>/dev/null || echo "")
[[ -z "${NODE_ROLE}" ]] && log_err "VM label 'node-role' 未設定"
log_ok "VM: ${VM_NAME}  角色: ${NODE_ROLE}"

# ============================================================
# 安裝 Java 21
# ============================================================
log_step "安裝 Java 21"
if java -version 2>&1 | grep -q "21\|temurin"; then
  log_warn "Java 21 已安裝，略過"
else
  apt-get update -qq
  apt-get install -y -qq curl wget gnupg
  mkdir -p /usr/share/keyrings
  wget -qO /tmp/adoptium.gpg https://packages.adoptium.net/artifactory/api/gpg/key/public
  gpg --dearmor -o /usr/share/keyrings/adoptium.gpg /tmp/adoptium.gpg
  echo "deb [signed-by=/usr/share/keyrings/adoptium.gpg] https://packages.adoptium.net/artifactory/deb bookworm main" \
    > /etc/apt/sources.list.d/adoptium.list
  apt-get update -qq
  apt-get install -y temurin-21-jdk
  log_ok "Java 21 安裝完成"
fi

# ============================================================
# 安裝 Besu
# ============================================================
log_step "安裝 Hyperledger Besu"
if [[ -x "${BESU_DIR}/bin/besu" ]]; then
  log_warn "Besu 已安裝，略過"
else
  BESU_VERSION=$(curl -sf \
    "https://api.github.com/repos/hyperledger/besu/releases/latest" \
    | grep -oP '"tag_name":"\K[^"]+') \
    || { log_warn "無法取得版本，使用 24.12.0"; BESU_VERSION="24.12.0"; }
  log_ok "Besu 版本: ${BESU_VERSION}"
  wget -q --show-progress \
    "https://github.com/hyperledger/besu/releases/download/${BESU_VERSION}/besu-${BESU_VERSION}.tar.gz" \
    -O /tmp/besu.tar.gz || log_err "下載 Besu 失敗"
  mkdir -p /tmp/besu-extract
  tar -xzf /tmp/besu.tar.gz -C /tmp/besu-extract --strip-components=1
  mv /tmp/besu-extract "${BESU_DIR}"
  rm -f /tmp/besu.tar.gz
  log_ok "Besu 安裝完成"
fi
mkdir -p "${BESU_DATA}"

# ============================================================
# Helper：等待 Besu RPC 就緒
# ============================================================
wait_for_rpc() {
  local MAX=30 I=0
  log_step "等待 Besu RPC 就緒（最多 60 秒）"
  while (( I < MAX )); do
    if curl -sf -X POST -H "Content-Type: application/json" \
        --data '{"jsonrpc":"2.0","method":"net_version","params":[],"id":1}' \
        http://127.0.0.1:8545 &>/dev/null; then
      log_ok "Besu RPC 已就緒"
      return 0
    fi
    sleep 2; (( I++ ))
  done
  log_err "Besu RPC 60 秒後未就緒，請查看 journalctl -u besu -n 50"
}

# ============================================================
# Helper：寫入 Besu config.toml
# ============================================================
write_config() {
  local BOOTNODES_LINE="$1"
  cat > "${BESU_DIR}/config.toml" << TOML
data-path="${BESU_DATA}"
genesis-file="${BESU_DIR}/genesis.json"
p2p-host="${INTERNAL_IP}"
p2p-port=30303
rpc-http-enabled=true
rpc-http-host="0.0.0.0"
rpc-http-port=8545
rpc-http-api=["ETH","NET","QBFT","ADMIN"]
rpc-http-cors-origins=["*"]
host-allowlist=["*"]
rpc-ws-enabled=true
rpc-ws-host="0.0.0.0"
rpc-ws-port=8546
logging="INFO"
${BOOTNODES_LINE}
TOML
  log_ok "Besu config.toml 寫入完成"
}

# ============================================================
# Helper：設定 systemd 服務
# ============================================================
setup_systemd() {
  cat > /etc/systemd/system/besu.service << 'SERVICE'
[Unit]
Description=Hyperledger Besu Node
After=network.target
Wants=network-online.target

[Service]
Type=simple
User=root
ExecStart=/opt/besu/bin/besu --config-file=/opt/besu/config.toml
Restart=on-failure
RestartSec=15
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
SERVICE
  systemctl daemon-reload
  systemctl enable besu
  log_ok "systemd 服務設定完成（開機自啟動已啟用）"
}

# ============================================================
# BOOTNODE 模式
# ============================================================
run_bootnode() {
  log_step "=== BOOTNODE 模式 ==="

  if [[ -f "${BESU_DIR}/generated-config/genesis.json" ]]; then
    log_warn "genesis.json 已存在，略過生成"
  else
    log_step "生成 QBFT genesis.json（含 funded 帳號）和節點金鑰"
    cat > /tmp/qbft-config.json << QBFT_CONFIG
{
  "genesis": {
    "config": {
      "chainId": 1337,
      "berlinBlock": 0,
      "qbft": {
        "blockperiodseconds": 15,
        "epochlength": 30000,
        "requesttimeoutseconds": 10
      }
    },
    "nonce": "0x0",
    "gasLimit": "0x1fffffffffffff",
    "difficulty": "0x1",
    "mixHash": "0x63746963616c2062797a616e74696e65206661756c7420746f6c6572616e6365",
    "coinbase": "0x0000000000000000000000000000000000000000",
    "alloc": {
      "${FUNDED_ADDRESS}": {
        "balance": "${FUNDED_BALANCE}"
      }
    }
  },
  "blockchain": {
    "nodes": {
      "generate": true,
      "count": 3
    }
  }
}
QBFT_CONFIG

    mkdir -p "${BESU_DIR}/generated-config"
    "${BESU_DIR}/bin/besu" operator generate-blockchain-config \
      --config-file=/tmp/qbft-config.json \
      --to="${BESU_DIR}/generated-config" \
      --private-key-file-name=key \
      || log_err "generate-blockchain-config 失敗"
    log_ok "genesis.json 和 3 組金鑰生成完成"
  fi

  log_step "上傳節點金鑰至 GCS"
  KEYS_DIR="${BESU_DIR}/generated-config/keys"
  mapfile -t KEY_DIRS < <(ls -d "${KEYS_DIR}"/0x* | sort)
  (( ${#KEY_DIRS[@]} < 3 )) && log_err "金鑰不足 3 組"

  declare -A KEY_ASSIGNMENT
  KEY_ASSIGNMENT["${VM_BOOTNODE}"]="${KEY_DIRS[0]}"
  KEY_ASSIGNMENT["${VM_MEMBER1}"]="${KEY_DIRS[1]}"
  KEY_ASSIGNMENT["${VM_MEMBER2}"]="${KEY_DIRS[2]}"

  for VM in "${VM_BOOTNODE}" "${VM_MEMBER1}" "${VM_MEMBER2}"; do
    gsutil cp "${KEY_ASSIGNMENT[$VM]}/key" "gs://${BUCKET_NAME}/keys/${VM}/key" \
      && log_ok "金鑰上傳: gs://${BUCKET_NAME}/keys/${VM}/key" \
      || log_err "上傳 ${VM} 金鑰失敗"
  done

  cp "${KEY_ASSIGNMENT[${VM_BOOTNODE}]}/key" "${BESU_DATA}/key"
  chmod 600 "${BESU_DATA}/key"
  log_ok "Bootnode 節點金鑰設定完成"

  cp "${BESU_DIR}/generated-config/genesis.json" "${BESU_DIR}/genesis.json"
  gsutil cp "${BESU_DIR}/genesis.json" "gs://${BUCKET_NAME}/genesis.json" \
    && log_ok "genesis.json 上傳完成" || log_err "上傳 genesis.json 失敗"

  write_config ""
  setup_systemd

  log_step "啟動 Besu bootnode"
  systemctl start besu
  log_ok "Besu 服務已啟動"

  wait_for_rpc

  log_step "取得並上傳 enode URL"
  ENODE=$(curl -sf -X POST -H "Content-Type: application/json" \
    --data '{"jsonrpc":"2.0","method":"net_enode","params":[],"id":1}' \
    http://127.0.0.1:8545 | grep -oP '"result":"\K[^"]+') \
    || log_err "無法取得 enode URL"
  ENODE="${ENODE/127.0.0.1/${INTERNAL_IP}}"
  echo "${ENODE}" | gsutil cp - "gs://${BUCKET_NAME}/bootnode.enode" \
    && log_ok "enode 上傳完成" || log_err "上傳 enode 失敗"

  echo ""
  echo "========================================================"
  log_ok "Bootnode 啟動完成"
  echo ""
  echo "  Chain ID:    1337"
  echo "  RPC HTTP:    http://${INTERNAL_IP}:8545"
  echo "  RPC WS:      ws://${INTERNAL_IP}:8546"
  echo "  Enode:       ${ENODE}"
  echo ""
  echo "  Funded 帳號:"
  echo "    地址:      0x${FUNDED_ADDRESS}"
  echo "    私鑰:      0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"
  echo "    餘額:      1,000,000 ETH"
  echo ""
  echo "  Besu 以 systemd 服務運行，重開機後自動啟動"
  echo "  查看日誌: journalctl -u besu -f"
  echo "========================================================"
}

# ============================================================
# MEMBER 模式
# ============================================================
run_member() {
  log_step "=== MEMBER 模式（${VM_NAME}）==="

  log_step "等待 genesis.json 就緒（最多 5 分鐘）"
  local MAX=20 COUNT=0
  until gsutil -q stat "gs://${BUCKET_NAME}/genesis.json" 2>/dev/null; do
    (( COUNT >= MAX )) && log_err "等待逾時，請先確認 bootnode 已成功啟動"
    log_warn "尚未就緒，15 秒後重試... (${COUNT}/${MAX})"
    sleep 15; (( COUNT++ ))
  done

  gsutil cp "gs://${BUCKET_NAME}/genesis.json" "${BESU_DIR}/genesis.json" \
    && log_ok "genesis.json 下載完成" || log_err "下載失敗"

  gsutil cp "gs://${BUCKET_NAME}/keys/${VM_NAME}/key" "${BESU_DATA}/key" \
    && log_ok "節點金鑰下載完成" || log_err "下載金鑰失敗"
  chmod 600 "${BESU_DATA}/key"

  log_step "等待 bootnode.enode 就緒"
  until gsutil -q stat "gs://${BUCKET_NAME}/bootnode.enode" 2>/dev/null; do
    log_warn "bootnode.enode 尚未就緒，15 秒後重試..."
    sleep 15
  done
  BOOTNODE_ENODE=$(gsutil cat "gs://${BUCKET_NAME}/bootnode.enode") \
    || log_err "讀取 bootnode.enode 失敗"
  log_ok "Bootnode enode: ${BOOTNODE_ENODE}"

  write_config "bootnodes=[\"${BOOTNODE_ENODE}\"]"
  setup_systemd

  log_step "啟動 Besu member 節點"
  systemctl start besu
  log_ok "Besu 服務已啟動"

  wait_for_rpc

  echo ""
  echo "========================================================"
  log_ok "Member 節點啟動完成（${VM_NAME}）"
  echo ""
  echo "  RPC HTTP:  http://${INTERNAL_IP}:8545"
  echo "  RPC WS:    ws://${INTERNAL_IP}:8546"
  echo "  Besu 以 systemd 服務運行，重開機後自動啟動"
  echo "  查看日誌: journalctl -u besu -f"
  echo "  驗證 peer: curl -s -X POST -H 'Content-Type: application/json' --data '{\"jsonrpc\":\"2.0\",\"method\":\"net_peerCount\",\"params\":[],\"id\":1}' http://127.0.0.1:8545"
  echo "========================================================"
}

# ============================================================
# 主程式
# ============================================================
case "${NODE_ROLE}" in
  bootnode) run_bootnode ;;
  member)   run_member   ;;
  *) log_err "未知角色: '${NODE_ROLE}'。VM label node-role 必須是 bootnode 或 member" ;;
esac
