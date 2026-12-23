#!/usr/bin/env bash
# End-to-end verification suite for Lab 2:
#   Full QinQ L2 VPWS (Epipe) Preserving Customer Inner VLANs (10/20) to Colo Router Trunks
#
# Usage:
#   ./labs/lab02-vpws-qinq/scripts/verify.sh             Full completion grade (Customer A + Customer B)
#   ./labs/lab02-vpws-qinq/scripts/verify.sh --baseline  Baseline check (Customer A working, Customer B unconfigured)
set -euo pipefail

MODE="full"
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline]"
      echo "  (default)    Full completion check: Customer A + Customer B QinQ end-to-end"
      echo "  --baseline   Baseline check: Customer A QinQ working, Customer B PE routers unconfigured"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--baseline]" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab02-vpws-qinq.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab02-vpws-qinq")"
LAB_NAME="${LAB_NAME:-lab02-vpws-qinq}"

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
ALL_NODES=(sr1a agg1 "${IXR_NODES[@]}" "${COLO_NODES[@]}" "${CE_NODES[@]}")

for cmd in docker ssh sshpass; do
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo -e "${RED}ERROR:${NC} Required host tool '${cmd}' is not installed or not in PATH." >&2
    if [[ "${cmd}" == "sshpass" ]]; then
      echo "  Install sshpass (e.g., 'sudo apt install -y sshpass' or 'sudo dnf install -y sshpass') and re-run." >&2
    fi
    exit 1
  fi
done

log_section() {
  echo -e "\n${BLUE}========================================================================${NC}"
  echo -e "${BLUE}  $1${NC}"
  echo -e "${BLUE}========================================================================${NC}"
}

pass() {
  echo -e "  [${GREEN}PASS${NC}] $1"
  PASS=$((PASS + 1))
}

fail() {
  echo -e "  [${RED}FAIL${NC}] $1"
  FAIL=$((FAIL + 1))
}

info() {
  echo -e "  [${YELLOW}INFO${NC}] $1"
}

cname() {
  echo "clab-${LAB_NAME}-$1"
}

node_ip() {
  docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}} {{end}}' "$(cname "$1")" 2>/dev/null | awk '{print $1}'
}

node_pid() {
  docker inspect -f '{{.State.Pid}}' "$(cname "$1")" 2>/dev/null
}

# SR OS 26.10.R1 rejects non-pty exec channels; feed commands over a pty session.
sros_cmd() {
  local node="$1"
  local cmd="$2"
  local ip
  ip="$(node_ip "${node}")"
  if [[ -z "${ip}" ]]; then
    echo "ERROR: could not resolve IP for $(cname "${node}")" >&2
    return 1
  fi
  printf "environment more false\n%s\nlogout\n" "${cmd}" | \
    sshpass -p admin ssh -tt \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o LogLevel=ERROR \
      -o ConnectTimeout=10 \
      "admin@${ip}" 2>/dev/null | tr -d '\r'
}

sros_cfg() {
  local node="$1"
  local cfg="$2"
  local ip
  ip="$(node_ip "${node}")"
  if [[ -z "${ip}" ]]; then
    echo "ERROR: could not resolve IP for $(cname "${node}")" >&2
    return 1
  fi
  printf "environment more false\nconfigure exclusive\n%s\ncommit\nlogout\n" "${cfg}" | \
    sshpass -p admin ssh -tt \
      -o StrictHostKeyChecking=no \
      -o UserKnownHostsFile=/dev/null \
      -o LogLevel=ERROR \
      -o ConnectTimeout=10 \
      "admin@${ip}" 2>/dev/null | tr -d '\r'
}

srl_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sr_cli -d "${cmd}" 2>/dev/null
}

frr_ping() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local count="${4:-3}"
  local out
  if [[ -n "${src}" ]]; then
    docker exec "$(cname "${node}")" ping -c 1 -W 2 -I "${src}" "${dst}" >/dev/null 2>&1 || true
    out="$(docker exec "$(cname "${node}")" ping -c "${count}" -W 2 -I "${src}" "${dst}" 2>&1 || true)"
  else
    docker exec "$(cname "${node}")" ping -c 1 -W 2 "${dst}" >/dev/null 2>&1 || true
    out="$(docker exec "$(cname "${node}")" ping -c "${count}" -W 2 "${dst}" 2>&1 || true)"
  fi
  echo "${out}" | grep -qE "${count} packets transmitted, ${count} packets received, 0(\.0+)?% packet loss"
}

frr_ping_expect_fail() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    out="$(docker exec "$(cname "${node}")" ping -c 2 -W 1 -I "${src}" "${dst}" 2>&1 || true)"
  else
    out="$(docker exec "$(cname "${node}")" ping -c 2 -W 1 "${dst}" 2>&1 || true)"
  fi
  if echo "${out}" | grep -qE "[1-9][0-9]* packets? received"; then
    return 1
  fi
  return 0
}

VLAN20_DISABLED=0
CAP_AGG=""
CAP_CA=""
CAP_CB=""
cleanup() {
  if [[ "${VLAN20_DISABLED}" -eq 1 ]]; then
    sros_cfg sr1a $'service epipe "CUST-A-R1-V20" admin-state enable\nservice epipe "CUST-B-R1-V20" admin-state enable' >/dev/null 2>&1 || true
  fi
  rm -f "${CAP_AGG}" "${CAP_CA}" "${CAP_CB}" 2>/dev/null || true
}
trap cleanup EXIT

info "Running Lab 2 verification in mode: ${MODE}"

# ==============================================================================
# 1. Container Health (All 12 Nodes)
# ==============================================================================
log_section "1. Container & Management Readiness (All 12 Nodes)"

for n in "${ALL_NODES[@]}"; do
  c="$(cname "${n}")"
  if docker inspect -f '{{.State.Running}}' "${c}" 2>/dev/null | grep -q "true"; then
    ip="$(node_ip "${n}")"
    pass "Container ${c} is running (mgmt IP: ${ip:-n/a})"
  else
    fail "Container ${c} is NOT running"
  fi
done

# ==============================================================================
# 2. SR OS PE (sr1a) QinQ Ports, Epipes & S.C SAPs
# ==============================================================================
log_section "2. SR OS PE (sr1a): 3 QinQ Ports, Epipes & S.C SAPs"

for p_entry in "1/1/c1/1:agg1" "1/1/c2/1:custA-colo" "1/1/c3/1:custB-colo"; do
  port="${p_entry%%:*}"
  peer="${p_entry##*:}"
  sr1a_port="$(sros_cmd sr1a "show port ${port}" || true)"
  if echo "${sr1a_port}" | grep -qiE "Oper State\s*:\s*up" && \
     echo "${sr1a_port}" | grep -qiE "Configured Mode\s*:\s*access" && \
     echo "${sr1a_port}" | grep -qiE "Encap Type\s*:\s*qinq" && \
     echo "${sr1a_port}" | grep -qiE "QinQ Ethertype\s*:\s*0x8100"; then
    pass "sr1a port ${port} (${peer}) is Oper Up, access, qinq, qinq-etype 0x8100"
  else
    fail "sr1a port ${port} (${peer}) QinQ port check failed"
  fi
done

sr1a_svcs="$(sros_cmd sr1a "show service service-using" || true)"
for entry in \
  "1010:CUST-A-R1-V10" "1020:CUST-A-R1-V20" \
  "1030:CUST-A-R2-V10" "1040:CUST-A-R2-V20"; do
  sid="${entry%%:*}"
  sname="${entry##*:}"
  if echo "${sr1a_svcs}" | grep -qE "^${sid}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up[[:space:]]+1[[:space:]]+${sname}"; then
    pass "sr1a Epipe ${sid} (${sname}) is Adm Up / Opr Up"
  else
    fail "sr1a Epipe ${sid} (${sname}) is NOT Up/Up"
  fi
done

sr1a_saps="$(sros_cmd sr1a "show service sap-using" || true)"
CUSTA_SAPS=(
  "1/1/c1/1:101.10:1010" "1/1/c2/1:101.10:1010"
  "1/1/c1/1:101.20:1020" "1/1/c2/1:101.20:1020"
  "1/1/c1/1:102.10:1030" "1/1/c2/1:102.10:1030"
  "1/1/c1/1:102.20:1040" "1/1/c2/1:102.20:1040"
)
for item in "${CUSTA_SAPS[@]}"; do
  sap="${item%:*}"
  sid="${item##*:}"
  if echo "${sr1a_saps}" | grep -qE "^${sap}[[:space:]]+${sid}[[:space:]].*[[:space:]]Up[[:space:]]+Up"; then
    pass "sr1a QinQ SAP ${sap} (Epipe ${sid}) is Adm Up / Opr Up"
  else
    fail "sr1a QinQ SAP ${sap} (Epipe ${sid}) is NOT Up/Up"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  for entry in \
    "2010:CUST-B-R1-V10" "2020:CUST-B-R1-V20" \
    "2030:CUST-B-R2-V10" "2040:CUST-B-R2-V20"; do
    sid="${entry%%:*}"
    sname="${entry##*:}"
    if ! echo "${sr1a_svcs}" | grep -qE "^${sid}[[:space:]]+Epipe" && \
       ! echo "${sr1a_svcs}" | grep -q "${sname}"; then
      pass "sr1a Epipe ${sid} (${sname}) is intentionally unconfigured"
    else
      fail "sr1a Epipe ${sid} (${sname}) should NOT exist in baseline"
    fi
  done
else
  for entry in \
    "2010:CUST-B-R1-V10" "2020:CUST-B-R1-V20" \
    "2030:CUST-B-R2-V10" "2040:CUST-B-R2-V20"; do
    sid="${entry%%:*}"
    sname="${entry##*:}"
    if echo "${sr1a_svcs}" | grep -qE "^${sid}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up[[:space:]]+1[[:space:]]+${sname}"; then
      pass "sr1a Epipe ${sid} (${sname}) is Adm Up / Opr Up"
    else
      fail "sr1a Epipe ${sid} (${sname}) is NOT Up/Up"
    fi
  done

  CUSTB_SAPS=(
    "1/1/c1/1:201.10:2010" "1/1/c3/1:201.10:2010"
    "1/1/c1/1:201.20:2020" "1/1/c3/1:201.20:2020"
    "1/1/c1/1:202.10:2030" "1/1/c3/1:202.10:2030"
    "1/1/c1/1:202.20:2040" "1/1/c3/1:202.20:2040"
  )
  for item in "${CUSTB_SAPS[@]}"; do
    sap="${item%:*}"
    sid="${item##*:}"
    if echo "${sr1a_saps}" | grep -qE "^${sap}[[:space:]]+${sid}[[:space:]].*[[:space:]]Up[[:space:]]+Up"; then
      pass "sr1a QinQ SAP ${sap} (Epipe ${sid}) is Adm Up / Opr Up"
    else
      fail "sr1a QinQ SAP ${sap} (Epipe ${sid}) is NOT Up/Up"
    fi
  done
fi

# ==============================================================================
# 3. 4x 7250 IXR-e2n SP Access PEs & SR Linux agg1 QinQ Stacking
# ==============================================================================
log_section "3. 7250 IXR-e2n Access PEs (Transparent L2) & agg1 QinQ Stacking"

for entry in "ixr-a1:100" "ixr-a2:100"; do
  ixr="${entry%%:*}"
  sid="${entry##*:}"
  p1="$(sros_cmd "${ixr}" "show port 1/1/c1/1" || true)"
  p2="$(sros_cmd "${ixr}" "show port 1/1/c2/1" || true)"
  saps="$(sros_cmd "${ixr}" "show service sap-using" || true)"
  if echo "${p1}" | grep -qiE "Oper State\s*:\s*up" && \
     echo "${p1}" | grep -qiE "MTU\s*:\s*9212" && \
     echo "${p2}" | grep -qiE "Oper State\s*:\s*up" && \
     echo "${p2}" | grep -qiE "MTU\s*:\s*9212" && \
     echo "${saps}" | grep -qE "^1/1/c1/1[[:space:]]+${sid}.*Up[[:space:]]+Up" && \
     echo "${saps}" | grep -qE "^1/1/c2/1[[:space:]]+${sid}.*Up[[:space:]]+Up"; then
    pass "${ixr}: ports c1/1 & c2/1 UP (null, MTU 9212) + transparent epipe ${sid} Up/Up"
  else
    fail "${ixr}: transparent L2 access PE check failed"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  for ixr in ixr-b1 ixr-b2; do
    card_out="$(sros_cmd "${ixr}" "show card" || true)"
    svcs="$(sros_cmd "${ixr}" "show service service-using" || true)"
    saps="$(sros_cmd "${ixr}" "show service sap-using" || true)"
    if echo "${card_out}" | grep -q "cpm-ixr-e2n" && \
       ! echo "${svcs}" | grep -qE "^200[[:space:]]+Epipe" && \
       ! echo "${saps}" | grep -qE "^1/1/c[12]/1[[:space:]]"; then
      pass "${ixr}: 7250 IXR-e2n ready and unconfigured (no epipe 200 or access SAPs yet)"
    else
      fail "${ixr}: expected unconfigured baseline (no epipe 200 or access SAPs)"
    fi
  done
else
  for entry in "ixr-b1:200" "ixr-b2:200"; do
    ixr="${entry%%:*}"
    sid="${entry##*:}"
    p1="$(sros_cmd "${ixr}" "show port 1/1/c1/1" || true)"
    p2="$(sros_cmd "${ixr}" "show port 1/1/c2/1" || true)"
    saps="$(sros_cmd "${ixr}" "show service sap-using" || true)"
    if echo "${p1}" | grep -qiE "Oper State\s*:\s*up" && \
       echo "${p1}" | grep -qiE "MTU\s*:\s*9212" && \
       echo "${p2}" | grep -qiE "Oper State\s*:\s*up" && \
       echo "${p2}" | grep -qiE "MTU\s*:\s*9212" && \
       echo "${saps}" | grep -qE "^1/1/c1/1[[:space:]]+${sid}.*Up[[:space:]]+Up" && \
       echo "${saps}" | grep -qE "^1/1/c2/1[[:space:]]+${sid}.*Up[[:space:]]+Up"; then
      pass "${ixr}: ports c1/1 & c2/1 UP (null, MTU 9212) + transparent epipe ${sid} Up/Up"
    else
      fail "${ixr}: transparent L2 access PE check failed"
    fi
  done
fi

agg_if="$(srl_cmd agg1 "show interface brief" || true)"
for p in ethernet-1/1 ethernet-1/2 ethernet-1/3; do
  if echo "${agg_if}" | grep -qE "\|[[:space:]]+${p}[[:space:]]+\|[[:space:]]+enable[[:space:]]+\|[[:space:]]+up[[:space:]]+\|"; then
    pass "agg1 ${p} is admin enable / oper up"
  else
    fail "agg1 ${p} is NOT operationally up"
  fi
done

for p in ethernet-1/4 ethernet-1/5; do
  if [[ "${MODE}" == "baseline" ]]; then
    if echo "${agg_if}" | grep -qE "\|[[:space:]]+${p}[[:space:]]+\|[[:space:]]+enable[[:space:]]+\|"; then
      pass "agg1 ${p} (Customer B) is pre-configured and admin enable"
    else
      fail "agg1 ${p} (Customer B) is NOT admin enable"
    fi
  else
    if echo "${agg_if}" | grep -qE "\|[[:space:]]+${p}[[:space:]]+\|[[:space:]]+enable[[:space:]]+\|[[:space:]]+up[[:space:]]+\|"; then
      pass "agg1 ${p} is admin enable / oper up"
    else
      fail "agg1 ${p} is NOT operationally up"
    fi
  fi
done

agg_tpid="$(srl_cmd agg1 "info from state / interface ethernet-1/1 tpid" || true)"
if echo "${agg_tpid}" | grep -q "TPID_0X8100"; then
  pass "agg1 ethernet-1/1 TPID is TPID_0X8100 (matches sr1a qinq-etype 0x8100)"
else
  fail "agg1 ethernet-1/1 TPID is NOT TPID_0X8100"
fi

agg_ni="$(srl_cmd agg1 "show network-instance summary" || true)"
for vrf in mac-vrf-custA-site1 mac-vrf-custA-site2; do
  if echo "${agg_ni}" | grep -qE "${vrf}.*mac-vrf.*enable.*up"; then
    pass "agg1 ${vrf} is Oper Up"
  else
    fail "agg1 ${vrf} is NOT Oper Up"
  fi
done

for vrf in mac-vrf-custB-site1 mac-vrf-custB-site2; do
  if [[ "${MODE}" == "baseline" ]]; then
    if echo "${agg_ni}" | grep -qE "${vrf}.*mac-vrf.*enable"; then
      pass "agg1 ${vrf} is pre-configured and admin enable"
    else
      fail "agg1 ${vrf} is NOT configured/enabled"
    fi
  else
    if echo "${agg_ni}" | grep -qE "${vrf}.*mac-vrf.*enable.*up"; then
      pass "agg1 ${vrf} is Oper Up"
    else
      fail "agg1 ${vrf} is NOT Oper Up"
    fi
  fi
done

# ==============================================================================
# 4. Bidirectional Customer Data Plane (VLAN 10 & VLAN 20, Remote CE <-> Colo)
# ==============================================================================
log_section "4. Bidirectional Connectivity: Remote CEs <-> Colo Trunks (VLAN 10 & 20)"

if [[ "${MODE}" == "baseline" ]]; then
  for check in \
    "ce-b1:10.20.101.2/30" "ce-b1:10.20.201.2/30" \
    "ce-b2:10.20.102.2/30" "ce-b2:10.20.202.2/30" \
    "custB-colo:10.20.101.1/30" "custB-colo:10.20.201.1/30" \
    "custB-colo:10.20.102.1/30" "custB-colo:10.20.202.1/30"; do
    node="${check%%:*}"
    addr="${check##*:}"
    if docker exec "$(cname "${node}")" ip -br addr show 2>/dev/null | grep -q "${addr}"; then
      pass "FRR ${node} has pre-configured QinQ/VLAN address ${addr}"
    else
      fail "FRR ${node} missing expected address ${addr}"
    fi
  done
fi

declare -a CUSTA_PINGS=(
  "ce-a1:10.10.101.1:10.10.101.2:Cust-A Site 1 VLAN 10 (ce-a1 -> custA-colo 101.10, Epipe 1010)"
  "custA-colo:10.10.101.2:10.10.101.1:Cust-A Site 1 VLAN 10 reverse (custA-colo -> ce-a1, Epipe 1010)"
  "ce-a1:10.10.201.1:10.10.201.2:Cust-A Site 1 VLAN 20 (ce-a1 -> custA-colo 101.20, Epipe 1020)"
  "custA-colo:10.10.201.2:10.10.201.1:Cust-A Site 1 VLAN 20 reverse (custA-colo -> ce-a1, Epipe 1020)"
  "ce-a2:10.10.102.1:10.10.102.2:Cust-A Site 2 VLAN 10 (ce-a2 -> custA-colo 102.10, Epipe 1030)"
  "custA-colo:10.10.102.2:10.10.102.1:Cust-A Site 2 VLAN 10 reverse (custA-colo -> ce-a2, Epipe 1030)"
  "ce-a2:10.10.202.1:10.10.202.2:Cust-A Site 2 VLAN 20 (ce-a2 -> custA-colo 102.20, Epipe 1040)"
  "custA-colo:10.10.202.2:10.10.202.1:Cust-A Site 2 VLAN 20 reverse (custA-colo -> ce-a2, Epipe 1040)"
)

for t in "${CUSTA_PINGS[@]}"; do
  IFS=':' read -r node dst src desc <<< "${t}"
  if frr_ping "${node}" "${dst}" "${src}" 3; then
    pass "${desc}: 3/3 (0% loss)"
  else
    fail "${desc}: FAILED"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  declare -a CUSTB_BASELINE_FAIL=(
    "ce-b1:10.20.101.1:10.20.101.2:Baseline: Cust-B Site 1 VLAN 10 fails before PE provisioning"
    "ce-b1:10.20.201.1:10.20.201.2:Baseline: Cust-B Site 1 VLAN 20 fails before PE provisioning"
    "ce-b2:10.20.102.1:10.20.102.2:Baseline: Cust-B Site 2 VLAN 10 fails before PE provisioning"
    "ce-b2:10.20.202.1:10.20.202.2:Baseline: Cust-B Site 2 VLAN 20 fails before PE provisioning"
  )
  for t in "${CUSTB_BASELINE_FAIL[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping_expect_fail "${node}" "${dst}" "${src}"; then
      pass "${desc}"
    else
      fail "${desc} - UNEXPECTED REACHABILITY IN BASELINE!"
    fi
  done
else
  declare -a CUSTB_PINGS=(
    "ce-b1:10.20.101.1:10.20.101.2:Cust-B Site 1 VLAN 10 (ce-b1 -> custB-colo 201.10, Epipe 2010)"
    "custB-colo:10.20.101.2:10.20.101.1:Cust-B Site 1 VLAN 10 reverse (custB-colo -> ce-b1, Epipe 2010)"
    "ce-b1:10.20.201.1:10.20.201.2:Cust-B Site 1 VLAN 20 (ce-b1 -> custB-colo 201.20, Epipe 2020)"
    "custB-colo:10.20.201.2:10.20.201.1:Cust-B Site 1 VLAN 20 reverse (custB-colo -> ce-b1, Epipe 2020)"
    "ce-b2:10.20.102.1:10.20.102.2:Cust-B Site 2 VLAN 10 (ce-b2 -> custB-colo 202.10, Epipe 2030)"
    "custB-colo:10.20.102.2:10.20.102.1:Cust-B Site 2 VLAN 10 reverse (custB-colo -> ce-b2, Epipe 2030)"
    "ce-b2:10.20.202.1:10.20.202.2:Cust-B Site 2 VLAN 20 (ce-b2 -> custB-colo 202.20, Epipe 2040)"
    "custB-colo:10.20.202.2:10.20.202.1:Cust-B Site 2 VLAN 20 reverse (custB-colo -> ce-b2, Epipe 2040)"
  )
  for t in "${CUSTB_PINGS[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping "${node}" "${dst}" "${src}" 3; then
      pass "${desc}: 3/3 (0% loss)"
    else
      fail "${desc}: FAILED"
    fi
  done

  # ==============================================================================
  # 5. Genuine L2 Inter-VLAN Epipe Separation & Inter-Customer Isolation
  # ==============================================================================
  log_section "5. L2 Inter-VLAN Epipe Toggle Test & Inter-Customer Isolation"

  declare -a ISO_TESTS=(
    "ce-a1:10.20.101.1:10.10.101.2:Inter-Customer isolation (ce-a1 V10 -> custB-colo V10 blocked)"
    "ce-a1:10.20.201.1:10.10.201.2:Inter-Customer isolation (ce-a1 V20 -> custB-colo V20 blocked)"
    "ce-b1:10.10.101.1:10.20.101.2:Inter-Customer isolation (ce-b1 V10 -> custA-colo V10 blocked)"
    "ce-b1:10.10.201.1:10.20.201.2:Inter-Customer isolation (ce-b1 V20 -> custA-colo V20 blocked)"
    "custA-colo:10.20.101.1:10.10.101.1:Inter-Customer isolation (custA-colo -> custB-colo blocked)"
    "custB-colo:10.10.101.1:10.20.101.1:Inter-Customer isolation (custB-colo -> custA-colo blocked)"
  )

  for t in "${ISO_TESTS[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping_expect_fail "${node}" "${dst}" "${src}"; then
      pass "${desc}"
    else
      fail "${desc} - UNEXPECTED REACHABILITY!"
    fi
  done

  info "Disabling Epipe 1020 (CUST-A-R1-V20) & Epipe 2020 (CUST-B-R1-V20) on sr1a to prove L2 inter-VLAN separation..."
  VLAN20_DISABLED=1
  sros_cfg sr1a $'service epipe "CUST-A-R1-V20" admin-state disable\nservice epipe "CUST-B-R1-V20" admin-state disable' >/dev/null
  sleep 1

  if frr_ping_expect_fail ce-a1 10.10.201.1 10.10.201.2; then
    pass "Inter-VLAN L2 separation (Cust-A): Epipe 1020 disabled -> VLAN 20 fails (100% loss)"
  else
    fail "Inter-VLAN L2 separation (Cust-A): VLAN 20 unexpectedly reachable with Epipe 1020 disabled!"
  fi

  if frr_ping ce-a1 10.10.101.1 10.10.101.2 2; then
    pass "Inter-VLAN L2 separation (Cust-A): VLAN 10 (Epipe 1010) unaffected (0% loss)"
  else
    fail "Inter-VLAN L2 separation (Cust-A): VLAN 10 broken when Epipe 1020 disabled!"
  fi

  if frr_ping_expect_fail ce-b1 10.20.201.1 10.20.201.2; then
    pass "Inter-VLAN L2 separation (Cust-B): Epipe 2020 disabled -> VLAN 20 fails (100% loss)"
  else
    fail "Inter-VLAN L2 separation (Cust-B): VLAN 20 unexpectedly reachable with Epipe 2020 disabled!"
  fi

  if frr_ping ce-b1 10.20.101.1 10.20.101.2 2; then
    pass "Inter-VLAN L2 separation (Cust-B): VLAN 10 (Epipe 2010) unaffected (0% loss)"
  else
    fail "Inter-VLAN L2 separation (Cust-B): VLAN 10 broken when Epipe 2020 disabled!"
  fi

  info "Re-enabling Epipe 1020 & Epipe 2020 on sr1a..."
  sros_cfg sr1a $'service epipe "CUST-A-R1-V20" admin-state enable\nservice epipe "CUST-B-R1-V20" admin-state enable' >/dev/null
  VLAN20_DISABLED=0
  sleep 1

  if frr_ping ce-a1 10.10.201.1 10.10.201.2 2 && frr_ping ce-b1 10.20.201.1 10.20.201.2 2; then
    pass "Recovery verified: Cust-A & Cust-B VLAN 20 Epipes restored to 0% packet loss"
  else
    fail "Recovery FAILED after re-enabling Epipe 1020 & 2020"
  fi
fi

# ==============================================================================
# 6. Live Wire Proof: Double-Tagged QinQ on agg1:e1-1 & Colo Trunks
# ==============================================================================
log_section "6. Live Wire Proof: Double-Tagged QinQ on agg1:e1-1 & Colo Trunks"

CAP_AGG="$(mktemp /tmp/lab02-agg-e1-1.XXXXXX)"
CAP_CA="$(mktemp /tmp/lab02-custA-colo.XXXXXX)"
CAP_CB="$(mktemp /tmp/lab02-custB-colo.XXXXXX)"

PID_CA="$(node_pid custA-colo)"
PID_CB="$(node_pid custB-colo)"

NSENTER_CMD=(nsenter)
if ! command -v nsenter >/dev/null 2>&1 || ! command -v tcpdump >/dev/null 2>&1; then
  echo -e "  [${YELLOW}WARN${NC}] Host 'nsenter' and 'tcpdump' are required for colo-side QinQ tag captures (e.g., 'sudo apt install -y tcpdump util-linux')." >&2
elif [[ "${EUID}" -ne 0 ]]; then
  if sudo -n true 2>/dev/null; then
    NSENTER_CMD=(sudo nsenter)
  elif [[ -t 0 ]] && sudo -v; then
    NSENTER_CMD=(sudo nsenter)
  else
    echo -e "  [${YELLOW}WARN${NC}] Colo-side tcpdump requires sudo for nsenter; re-run with 'sudo $0' or configure passwordless sudo." >&2
    NSENTER_CMD=(sudo -n nsenter)
  fi
fi

stop_cap() {
  local pid="$1"
  local use_sudo="${2:-0}"
  if [[ -n "${pid}" ]]; then
    if [[ "${use_sudo}" -eq 1 && "${EUID}" -ne 0 ]]; then
      sudo kill -INT "${pid}" 2>/dev/null || true
    else
      kill -INT "${pid}" 2>/dev/null || true
    fi
  fi
}

USE_SUDO_NSENTER=0
if [[ "${NSENTER_CMD[0]}" == "sudo" ]]; then
  USE_SUDO_NSENTER=1
fi

if [[ "${MODE}" == "baseline" ]]; then
  info "Starting simultaneous tcpdump -nn -e captures on agg1:e1-1 and custA-colo:eth1..."
  timeout -s INT 18 docker exec "$(cname agg1)" tcpdump -nn -e -U -l -i e1-1 >"${CAP_AGG}" 2>/dev/null &
  TCP_AGG=$!
  "${NSENTER_CMD[@]}" -t "${PID_CA}" -n timeout -s INT 18 tcpdump -nn -e -U -l -i eth1 >"${CAP_CA}" 2>/dev/null &
  TCP_CA=$!

  sleep 2

  docker exec "$(cname ce-a1)" ping -c 2 -W 2 -I 10.10.101.2 10.10.101.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a1)" ping -c 2 -W 2 -I 10.10.201.2 10.10.201.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a2)" ping -c 2 -W 2 -I 10.10.102.2 10.10.102.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a2)" ping -c 2 -W 2 -I 10.10.202.2 10.10.202.1 >/dev/null 2>&1 || true

  sleep 1
  stop_cap "${TCP_AGG}" 0
  stop_cap "${TCP_CA}" "${USE_SUDO_NSENTER}"
  wait "${TCP_AGG}" "${TCP_CA}" 2>/dev/null || true

  for pair in "101:10" "101:20" "102:10" "102:20"; do
    stag="${pair%%:*}"
    ctag="${pair##*:}"
    if grep -qE "vlan ${stag},.*vlan ${ctag}," "${CAP_AGG}"; then
      pass "Wire proof agg1:e1-1: Customer A double-tagged QinQ vlan ${stag} + vlan ${ctag} observed"
    else
      fail "Wire proof agg1:e1-1: MISSING Customer A double-tagged QinQ vlan ${stag} + vlan ${ctag}"
    fi
    if grep -qE "vlan ${stag},.*vlan ${ctag}," "${CAP_CA}"; then
      pass "Wire proof custA-colo:eth1: preserved QinQ vlan ${stag} + vlan ${ctag} observed end-to-end"
    else
      fail "Wire proof custA-colo:eth1: MISSING preserved QinQ vlan ${stag} + vlan ${ctag}"
    fi
  done
else
  info "Starting simultaneous tcpdump -nn -e captures on agg1:e1-1, custA-colo:eth1, and custB-colo:eth1..."
  timeout -s INT 25 docker exec "$(cname agg1)" tcpdump -nn -e -U -l -i e1-1 >"${CAP_AGG}" 2>/dev/null &
  TCP_AGG=$!
  "${NSENTER_CMD[@]}" -t "${PID_CA}" -n timeout -s INT 25 tcpdump -nn -e -U -l -i eth1 >"${CAP_CA}" 2>/dev/null &
  TCP_CA=$!
  "${NSENTER_CMD[@]}" -t "${PID_CB}" -n timeout -s INT 25 tcpdump -nn -e -U -l -i eth1 >"${CAP_CB}" 2>/dev/null &
  TCP_CB=$!

  sleep 2

  # Trigger traffic across all 8 QinQ Epipes
  docker exec "$(cname ce-a1)" ping -c 2 -W 2 -I 10.10.101.2 10.10.101.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a1)" ping -c 2 -W 2 -I 10.10.201.2 10.10.201.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a2)" ping -c 2 -W 2 -I 10.10.102.2 10.10.102.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-a2)" ping -c 2 -W 2 -I 10.10.202.2 10.10.202.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b1)" ping -c 2 -W 2 -I 10.20.101.2 10.20.101.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b1)" ping -c 2 -W 2 -I 10.20.201.2 10.20.201.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b2)" ping -c 2 -W 2 -I 10.20.102.2 10.20.102.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b2)" ping -c 2 -W 2 -I 10.20.202.2 10.20.202.1 >/dev/null 2>&1 || true

  sleep 1
  stop_cap "${TCP_AGG}" 0
  stop_cap "${TCP_CA}" "${USE_SUDO_NSENTER}"
  stop_cap "${TCP_CB}" "${USE_SUDO_NSENTER}"
  wait "${TCP_AGG}" "${TCP_CA}" "${TCP_CB}" 2>/dev/null || true

  for pair in "101:10" "101:20" "102:10" "102:20" "201:10" "201:20" "202:10" "202:20"; do
    stag="${pair%%:*}"
    ctag="${pair##*:}"
    if grep -qE "vlan ${stag},.*vlan ${ctag}," "${CAP_AGG}"; then
      pass "Wire proof agg1:e1-1: double-tagged QinQ vlan ${stag} + vlan ${ctag} observed"
    else
      fail "Wire proof agg1:e1-1: MISSING double-tagged QinQ vlan ${stag} + vlan ${ctag}"
    fi
  done

  for pair in "101:10" "101:20" "102:10" "102:20"; do
    stag="${pair%%:*}"
    ctag="${pair##*:}"
    if grep -qE "vlan ${stag},.*vlan ${ctag}," "${CAP_CA}"; then
      pass "Wire proof custA-colo:eth1: preserved QinQ vlan ${stag} + vlan ${ctag} observed end-to-end"
    else
      fail "Wire proof custA-colo:eth1: MISSING preserved QinQ vlan ${stag} + vlan ${ctag}"
    fi
  done

  for pair in "201:10" "201:20" "202:10" "202:20"; do
    stag="${pair%%:*}"
    ctag="${pair##*:}"
    if grep -qE "vlan ${stag},.*vlan ${ctag}," "${CAP_CB}"; then
      pass "Wire proof custB-colo:eth1: preserved QinQ vlan ${stag} + vlan ${ctag} observed end-to-end"
    else
      fail "Wire proof custB-colo:eth1: MISSING preserved QinQ vlan ${stag} + vlan ${ctag}"
    fi
  done

  info "Sample preserved double-tagged QinQ frames on custB-colo:eth1:"
  grep -E "vlan (201|202),.*vlan (10|20)," "${CAP_CB}" | head -n 4 | sed 's/^/    /' || true
fi

# ==============================================================================
# 7. SR OS QinQ SAP Packet Counter Verification
# ==============================================================================
log_section "7. SR OS QinQ SAP Packet Counter Verification"

SAP_COUNTER_LIST=(
  "1010:1/1/c1/1:101.10" "1020:1/1/c1/1:101.20"
  "1030:1/1/c1/1:102.10" "1040:1/1/c1/1:102.20"
)
if [[ "${MODE}" != "baseline" ]]; then
  SAP_COUNTER_LIST+=(
    "2010:1/1/c1/1:201.10" "2020:1/1/c1/1:201.20"
    "2030:1/1/c1/1:202.10" "2040:1/1/c1/1:202.20"
  )
fi

for pair in "${SAP_COUNTER_LIST[@]}"; do
  sid="${pair%%:*}"
  sap="${pair#*:}"
  stats="$(sros_cmd sr1a "show service id ${sid} sap ${sap} stats" || true)"
  if echo "${stats}" | grep -qE "For\.\s+(InProf|OutProf|In/InplusProf|Out/ExcProf)[[:space:]]*:[[:space:]]*[1-9][0-9]*"; then
    pass "sr1a Epipe ${sid} SAP ${sap} shows non-zero forwarded packet counters"
  else
    fail "sr1a Epipe ${sid} SAP ${sap} shows zero packet counters"
  fi
done

# ==============================================================================
# Summary
# ==============================================================================
log_section "Verification Summary (${LAB_NAME} — ${MODE})"
echo -e "  Total Passed: ${GREEN}${PASS}${NC}"
echo -e "  Total Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 2 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi
echo -e "\n${GREEN}All Lab 2 (${MODE}) verification checks PASSED!${NC}"
exit 0
