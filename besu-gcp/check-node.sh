#!/bin/bash
RPC="http://127.0.0.1:8545"
PEERS=$(curl -sf -X POST -H "Content-Type: application/json" \
  --data '{"jsonrpc":"2.0","method":"net_peerCount","params":[],"id":1}' \
  "$RPC" | python3 -c "import sys,json; print(int(json.load(sys.stdin)['result'],16))")
BLOCK=$(curl -sf -X POST -H "Content-Type: application/json" \
  --data '{"jsonrpc":"2.0","method":"eth_blockNumber","params":[],"id":1}' \
  "$RPC" | python3 -c "import sys,json; print(int(json.load(sys.stdin)['result'],16))")
BALANCE=$(curl -sf -X POST -H "Content-Type: application/json" \
  --data '{"jsonrpc":"2.0","method":"eth_getBalance","params":["0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266","latest"],"id":1}' \
  "$RPC" | python3 -c "import sys,json; wei=int(json.load(sys.stdin)['result'],16); print(f'{wei/10**18:.0f} ETH')")
echo "peers=$PEERS  block=$BLOCK  funded_balance=$BALANCE"
