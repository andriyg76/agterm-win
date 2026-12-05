#!/usr/bin/env bash
# Starts or deallocates the Azure Windows box for docs/windows-gate.md.
# Needs AZ_APP_ID, AZ_SECRET, AZ_TENANT (service principal) and AZ_VM_HOST (public IP).
# Always `stop` after testing: a running VM is billed, a deallocated one is not.
set -euo pipefail

RG=${AZ_VM_RG:-rg-winarm}
VM=${AZ_VM_NAME:-winx64}
HERE=$(cd "$(dirname "$0")" && pwd)

# Run Command prints the script's stdout and stderr; the script's own exit code does not reach az.
invoke() {
  local script=$1; shift
  local params=(); (($#)) && params=(--parameters "$@")  # bash 3.2 (macOS) calls an empty array unbound under set -u
  az vm run-command invoke -g "$RG" -n "$VM" --command-id RunPowerShellScript --scripts @"$script" \
    ${params[@]+"${params[@]}"} --query "value[].message" -o tsv
}

login() {
  az login --service-principal -u "$AZ_APP_ID" -p "$AZ_SECRET" --tenant "$AZ_TENANT" -o none
}

state() {
  az vm get-instance-view -g "$RG" -n "$VM" \
    --query "instanceView.statuses[?starts_with(code,'PowerState/')].code | [0]" -o tsv
}

case "${1:-}" in
  start)
    login
    s=$(state); echo "Current: $s"
    [[ "$s" == "PowerState/running" ]] || az vm start -g "$RG" -n "$VM" -o none
    # PowerState/running comes before Windows accepts RDP.
    for _ in {1..30}; do
      if timeout 3 bash -c "</dev/tcp/$AZ_VM_HOST/3389" 2>/dev/null; then echo "RDP ready"; exit 0; fi
      sleep 10
    done
    echo "RDP not ready after 5 min" >&2; exit 1 ;;
  stop)
    login
    az vm deallocate -g "$RG" -n "$VM" -o none
    echo "Current: $(state)" ;;
  status)
    login
    state ;;
  run)
    # Runs a PowerShell file on the box as SYSTEM through Azure Run Command; needs Virtual Machine Contributor.
    [[ -f "${2:-}" ]] || { echo "usage: $0 run <script.ps1>" >&2; exit 2; }
    login
    invoke "$2" ;;
  gate)
    # Starts docs/windows-gate.md's gate.ps1 in $AZ_VM_USER's desktop session and returns; read it with gate-status.
    [[ -n "${2:-}" ]] || { echo "usage: $0 gate <run id|release tag> [case,case...] [gate.ps1 ref]" >&2; exit 2; }
    login
    out=$(invoke "$HERE/azure-vm/gate-start.ps1" "Build=$2" "Case=${3:-}" "User=$AZ_VM_USER" "Ref=${4:-master}")
    echo "$out"
    grep -q '^gate: started' <<<"$out" ;;
  gate-status)
    # Exit 0 passed, 1 failed, 3 running, 4 no gate started.
    login
    out=$(invoke "$HERE/azure-vm/gate-status.ps1" "User=$AZ_VM_USER")
    echo "$out"
    case $(grep -o '^gate: [a-z]*' <<<"$out" | tail -1) in
      "gate: passed") exit 0 ;; "gate: running") exit 3 ;; "gate: none") exit 4 ;; *) exit 1 ;;
    esac ;;
  *)
    echo "usage: $0 start|stop|status|run <script.ps1>|gate <build> [cases] [ref]|gate-status" >&2; exit 2 ;;
esac
