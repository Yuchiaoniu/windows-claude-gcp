#!/bin/bash
RESULT=$(curl -sf -X POST \
  -H "Content-Type: application/json" \
  --data '{"jsonrpc":"2.0","method":"net_enode","params":[],"id":1}' \
  http://127.0.0.1:8545)
ENODE=$(echo "$RESULT" | python3 -c "import sys,json; print(json.load(sys.stdin)['result'])")
ENODE="${ENODE/127.0.0.1/10.10.1.2}"
echo "$ENODE" | gsutil cp - gs://level-up-374308-besu-chain/bootnode.enode
echo "Enode: $ENODE"
