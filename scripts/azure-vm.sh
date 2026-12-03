#!/usr/bin/env bash
# Starts or deallocates the Azure Windows box for docs/windows-gate.md.
# Needs AZ_APP_ID, AZ_SECRET, AZ_TENANT (service principal) and AZ_VM_HOST (public IP).
# Always `stop` after testing: a running VM is billed, a deallocated one is not.
set -euo pipefail

RG=${AZ_VM_RG:-rg-winarm}
VM=${AZ_VM_NAME:-winx64}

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
    az vm run-command invoke -g "$RG" -n "$VM" --command-id RunPowerShellScript --scripts @"$2" \
      --query "value[].message" -o tsv ;;
  *)
    echo "usage: $0 start|stop|status|run <script.ps1>" >&2; exit 2 ;;
esac
