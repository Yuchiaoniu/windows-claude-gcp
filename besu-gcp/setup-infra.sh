#!/usr/bin/env bash
# setup-infra.sh — 建立 GCP Besu 私鏈的 Infra 資源
# 執行前提：
#   1. 已手動建立 VPC 和三個 subnet（GCP Console）
#   2. 本機已安裝並登入 gcloud CLI
#   3. 修改下方「設定變數」區塊
set -euo pipefail

# ============================================================
# 設定變數 — 執行前請修改這裡
# ============================================================
PROJECT_ID="${PROJECT_ID:-your-gcp-project-id}"   # ← 必填
VPC_NAME="${VPC_NAME:-besu-vpc}"                  # 已手動建立的 VPC 名稱
SUBNET_BOOTNODE="${SUBNET_BOOTNODE:-besu-subnet-east}"     # us-east1 的 subnet 名稱
SUBNET_MEMBER1="${SUBNET_MEMBER1:-besu-subnet-central}"    # us-central1 的 subnet 名稱
SUBNET_MEMBER2="${SUBNET_MEMBER2:-besu-subnet-west}"       # us-west1 的 subnet 名稱
MACHINE_TYPE="${MACHINE_TYPE:-e2-small}"           # e2-micro 記憶體不夠，建議 e2-small+

# 自動衍生（通常不需要改）
BUCKET_NAME="${BUCKET_NAME:-${PROJECT_ID}-besu-chain}"
SA_NAME="besu-node-sa"
SA_EMAIL="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"
FIREWALL_P2P="allow-besu-p2p-internal"
VM_BOOTNODE="besu-bootnode"
VM_MEMBER1="besu-member-1"
VM_MEMBER2="besu-member-2"
IMAGE_FAMILY="debian-12"
IMAGE_PROJECT="debian-cloud"

# ============================================================
# Log 函式
# ============================================================
log_step() { echo ""; echo "[$(date +%H:%M:%S)] [STEP] $*"; }
log_ok()   { echo "[$(date +%H:%M:%S)] [OK]   $*"; }
log_warn() { echo "[$(date +%H:%M:%S)] [WARN] $*"; }
log_err()  { echo "[$(date +%H:%M:%S)] [ERROR] $*" >&2; exit 1; }

# ============================================================
# 0. 前置確認
# ============================================================
if [[ "${PROJECT_ID}" == "your-gcp-project-id" ]]; then
  log_err "請先在腳本頂部設定 PROJECT_ID"
fi

log_step "設定 gcloud project 並啟用必要 API"
gcloud config set project "${PROJECT_ID}"
gcloud services enable \
  compute.googleapis.com \
  storage.googleapis.com \
  iam.googleapis.com \
  --quiet
log_ok "API 已啟用"

# ============================================================
# 1. GCS Bucket（冪等）
# ============================================================
log_step "建立 GCS bucket: gs://${BUCKET_NAME}"
if gsutil ls "gs://${BUCKET_NAME}" &>/dev/null; then
  log_warn "bucket 已存在，略過"
else
  gsutil mb -p "${PROJECT_ID}" -l "us-central1" "gs://${BUCKET_NAME}"
  log_ok "GCS bucket 建立完成"
fi

# ============================================================
# 2. Service Account + IAM roles（冪等）
# ============================================================
log_step "建立 Service Account: ${SA_NAME}"
if gcloud iam service-accounts describe "${SA_EMAIL}" --project="${PROJECT_ID}" &>/dev/null; then
  log_warn "Service Account 已存在，略過建立"
else
  gcloud iam service-accounts create "${SA_NAME}" \
    --project="${PROJECT_ID}" \
    --display-name="Besu Node Service Account"
  log_ok "Service Account 建立完成"
fi

log_step "綁定 IAM roles"
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/storage.objectAdmin" \
  --condition=None --quiet
gcloud projects add-iam-policy-binding "${PROJECT_ID}" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/compute.viewer" \
  --condition=None --quiet
log_ok "IAM roles 綁定完成 (storage.objectAdmin, compute.viewer)"

# ============================================================
# 3. Firewall rule — VPC 內部 Besu P2P（冪等）
# ============================================================
log_step "建立 Firewall rule: ${FIREWALL_P2P}"
if gcloud compute firewall-rules describe "${FIREWALL_P2P}" --project="${PROJECT_ID}" &>/dev/null; then
  log_warn "${FIREWALL_P2P} 已存在，略過"
else
  gcloud compute firewall-rules create "${FIREWALL_P2P}" \
    --project="${PROJECT_ID}" \
    --network="${VPC_NAME}" \
    --allow="tcp:30303,udp:30303" \
    --source-ranges="10.0.0.0/8" \
    --target-tags="besu-node" \
    --description="Allow Besu P2P between nodes within VPC"
  log_ok "Firewall rule 建立完成 (TCP/UDP 30303 from 10.0.0.0/8)"
fi

# ============================================================
# Helper: 建立 VM（冪等）
# ============================================================
create_vm() {
  local NAME="$1" ZONE="$2" SUBNET="$3" ROLE="$4"
  log_step "建立 VM: ${NAME}  zone=${ZONE}  role=${ROLE}"
  if gcloud compute instances describe "${NAME}" \
      --zone="${ZONE}" --project="${PROJECT_ID}" &>/dev/null; then
    log_warn "${NAME} 已存在，略過"
    return
  fi
  gcloud compute instances create "${NAME}" \
    --project="${PROJECT_ID}" \
    --zone="${ZONE}" \
    --machine-type="${MACHINE_TYPE}" \
    --image-family="${IMAGE_FAMILY}" \
    --image-project="${IMAGE_PROJECT}" \
    --subnet="${SUBNET}" \
    --service-account="${SA_EMAIL}" \
    --scopes="cloud-platform" \
    --labels="node-role=${ROLE},chain=besu-private" \
    --tags="besu-node"
  log_ok "${NAME} 建立完成"
}

# ============================================================
# 4. VM: bootnode（us-east1-b）
# ============================================================
create_vm "${VM_BOOTNODE}" "us-east1-b" "${SUBNET_BOOTNODE}" "bootnode"

# ============================================================
# 5. VM: member-1（us-central1-a）
# ============================================================
create_vm "${VM_MEMBER1}" "us-central1-a" "${SUBNET_MEMBER1}" "member"

# ============================================================
# 6. VM: member-2（us-west1-b）
# ============================================================
create_vm "${VM_MEMBER2}" "us-west1-b" "${SUBNET_MEMBER2}" "member"

# ============================================================
# 7. 輸出摘要
# ============================================================
echo ""
echo "========================================================"
echo "  GCP Besu Infra 建立完成"
echo "========================================================"
echo ""
echo "GCS bucket:    gs://${BUCKET_NAME}"
echo "Service Acct:  ${SA_EMAIL}"
echo ""
printf "%-22s %-16s %-16s %-10s\n" "VM 名稱" "Zone" "Internal IP" "Role"
printf "%-22s %-16s %-16s %-10s\n" "----------------------" "----------------" "----------------" "----------"

declare -A VM_ZONES
VM_ZONES["${VM_BOOTNODE}"]="us-east1-b"
VM_ZONES["${VM_MEMBER1}"]="us-central1-a"
VM_ZONES["${VM_MEMBER2}"]="us-west1-b"

for VM in "${VM_BOOTNODE}" "${VM_MEMBER1}" "${VM_MEMBER2}"; do
  ZONE="${VM_ZONES[$VM]}"
  IP=$(gcloud compute instances describe "${VM}" \
    --zone="${ZONE}" --project="${PROJECT_ID}" \
    --format="value(networkInterfaces[0].networkIP)" 2>/dev/null || echo "N/A")
  ROLE=$(gcloud compute instances describe "${VM}" \
    --zone="${ZONE}" --project="${PROJECT_ID}" \
    --format="value(labels.node-role)" 2>/dev/null || echo "N/A")
  printf "%-22s %-16s %-16s %-10s\n" "${VM}" "${ZONE}" "${IP}" "${ROLE}"
done

echo ""
echo "下一步（依序執行）："
echo "  1. SSH 進入 ${VM_BOOTNODE}，執行 setup-node.sh"
echo "  2. 等待 bootnode 出現 [OK] Bootnode 啟動完成 訊息"
echo "  3. SSH 進入 ${VM_MEMBER1}，執行 setup-node.sh"
echo "  4. SSH 進入 ${VM_MEMBER2}，執行 setup-node.sh"
echo ""
echo "SSH 指令（在 Cloud Shell 或本機執行）："
echo "  gcloud compute ssh ${VM_BOOTNODE} --zone=us-east1-b    --project=${PROJECT_ID}"
echo "  gcloud compute ssh ${VM_MEMBER1}  --zone=us-central1-a --project=${PROJECT_ID}"
echo "  gcloud compute ssh ${VM_MEMBER2}  --zone=us-west1-b    --project=${PROJECT_ID}"
echo ""
echo "上傳 setup-node.sh 到 VM 的方式："
echo "  gcloud compute scp setup-node.sh ${VM_BOOTNODE}:~ --zone=us-east1-b --project=${PROJECT_ID}"
