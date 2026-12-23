#!/usr/bin/env bash
# End-to-end verification suite for Lab 1:
#   Basic L2 VPWS (Epipe) with Outer VLAN Tagging to Colocated Customer Router Trunks
#
# Usage:
#   ./labs/lab01-vpws-basic/scripts/verify.sh             Full completion grade (Customer A + Customer B)
#   ./labs/lab01-vpws-basic/scripts/verify.sh --baseline  Baseline check (Customer A working, Customer B unconfigured)
set -euo pipefail

MODE="full"
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline]"
      echo "  (default)    Full completion check: Customer A + Customer B end-to-end"
      echo "  --baseline   Baseline check: Customer A working, Customer B PE routers unconfigured"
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
TOPO_FILE="${LAB_DIR}/lab01-vpws-basic.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab01-vpws-basic")"
LAB_NAME="${LAB_NAME:-lab01-vpws-basic}"

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

SR1_NODES=(sr1a)
AGG_NODES=(agg1)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
ALL_NODES=("${SR1_NODES[@]}" "${AGG_NODES[@]}" "${IXR_NODES[@]}" "${COLO_NODES[@]}" "${CE_NODES[@]}")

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

srl_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sr_cli -d "${cmd}" 2>/dev/null
}

frr_ping_zero_loss() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    docker exec "$(cname "${node}")" ping -c 1 -W 2 -I "${src}" "${dst}" >/dev/null 2>&1 || true
    out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 -I "${src}" "${dst}" 2>&1 || true)"
  else
    docker exec "$(cname "${node}")" ping -c 1 -W 2 "${dst}" >/dev/null 2>&1 || true
    out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 "${dst}" 2>&1 || true)"
  fi
  echo "${out}" | grep -qE "3 packets transmitted, 3 packets received, 0(\.0+)?% packet loss"
}

frr_ping_must_fail() {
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

info "Running Lab 1 verification in mode: ${MODE}"

# ----------------------------------------------------------------------------
# 1. Container Health for All 12 Nodes
# ----------------------------------------------------------------------------
log_section "1. Container Health (All 12 Nodes)"

for n in "${ALL_NODES[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$(cname "${n}")" 2>/dev/null || echo "missing")"
  if [[ "${status}" == "running" ]]; then
    pass "Container $(cname "${n}") is running"
  else
    fail "Container $(cname "${n}") status=${status}"
  fi
done

# ----------------------------------------------------------------------------
# 2. SR-1 Core PE (sr1a) & 4x 7250 IXR-e2n SP Access PE Checks
# ----------------------------------------------------------------------------
log_section "2. SR-1 PE (sr1a) & 7250 IXR-e2n SP Access PEs (ixr-a1..b2)"

mda_out="$(sros_cmd "sr1a" "show mda" || true)"
if echo "${mda_out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
  pass "sr1a: MDA 1/1 me12-100gb-qsfp28 is provisioned and up"
else
  fail "sr1a: MDA 1/1 me12-100gb-qsfp28 not up"
fi

for p in "1/1/c1/1:agg1 trunk" "1/1/c2/1:custA-colo trunk" "1/1/c3/1:custB-colo trunk"; do
  port="${p%%:*}"
  label="${p##*:}"
  p_out="$(sros_cmd "sr1a" "show port ${port}" || true)"
  if echo "${p_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${p_out}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*access" && \
     echo "${p_out}" | grep -E -qi "Encap Type[[:space:]]*:[[:space:]]*(802\.1q|q-tag)"; then
    pass "sr1a: Port ${port} (${label}) is up (access / 802.1q)"
  else
    fail "sr1a: Port ${port} (${label}) state/mode/encap check failed"
  fi
done

for entry in "ixr-a1:100:CUST-A-ACCESS" "ixr-a2:100:CUST-A-ACCESS"; do
  IFS=':' read -r ixr sid sname <<< "${entry}"
  card_out="$(sros_cmd "${ixr}" "show card" || true)"
  p1_out="$(sros_cmd "${ixr}" "show port 1/1/c1/1" || true)"
  p2_out="$(sros_cmd "${ixr}" "show port 1/1/c2/1" || true)"
  svc_out="$(sros_cmd "${ixr}" "show service id ${sid} base" || true)"
  sap_out="$(sros_cmd "${ixr}" "show service sap-using" || true)"
  if echo "${card_out}" | grep -q "cpm-ixr-e2n" && \
     echo "${p1_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${p2_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${svc_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${sap_out}" | grep -E -q "^1/1/c1/1[[:space:]]+${sid}.*Up[[:space:]]+Up" && \
     echo "${sap_out}" | grep -E -q "^1/1/c2/1[[:space:]]+${sid}.*Up[[:space:]]+Up"; then
    pass "${ixr}: 7250 IXR-e2n ports c1/1 & c2/1 UP + local epipe ${sid} (${sname}) null SAPs Up/Up"
  else
    fail "${ixr}: 7250 IXR-e2n ports or local epipe ${sid} check failed"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  for ixr in ixr-b1 ixr-b2; do
    card_out="$(sros_cmd "${ixr}" "show card" || true)"
    svcs_out="$(sros_cmd "${ixr}" "show service service-using" || true)"
    sap_out="$(sros_cmd "${ixr}" "show service sap-using" || true)"
    if echo "${card_out}" | grep -q "cpm-ixr-e2n" && \
       ! echo "${svcs_out}" | grep -E -q "^200[[:space:]]+Epipe" && \
       ! echo "${sap_out}" | grep -E -q "^1/1/c[12]/1[[:space:]]"; then
      pass "${ixr}: 7250 IXR-e2n ready and unconfigured (no epipe 200 or access SAPs yet)"
    else
      fail "${ixr}: expected unconfigured baseline (no epipe 200 or access SAPs)"
    fi
  done
else
  for entry in "ixr-b1:200:CUST-B-ACCESS" "ixr-b2:200:CUST-B-ACCESS"; do
    IFS=':' read -r ixr sid sname <<< "${entry}"
    card_out="$(sros_cmd "${ixr}" "show card" || true)"
    p1_out="$(sros_cmd "${ixr}" "show port 1/1/c1/1" || true)"
    p2_out="$(sros_cmd "${ixr}" "show port 1/1/c2/1" || true)"
    svc_out="$(sros_cmd "${ixr}" "show service id ${sid} base" || true)"
    sap_out="$(sros_cmd "${ixr}" "show service sap-using" || true)"
    if echo "${card_out}" | grep -q "cpm-ixr-e2n" && \
       echo "${p1_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
       echo "${p2_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
       echo "${svc_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${sap_out}" | grep -E -q "^1/1/c1/1[[:space:]]+${sid}.*Up[[:space:]]+Up" && \
       echo "${sap_out}" | grep -E -q "^1/1/c2/1[[:space:]]+${sid}.*Up[[:space:]]+Up"; then
      pass "${ixr}: 7250 IXR-e2n ports c1/1 & c2/1 UP + local epipe ${sid} (${sname}) null SAPs Up/Up"
    else
      fail "${ixr}: 7250 IXR-e2n ports or local epipe ${sid} check failed"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 3. SR Linux Aggregation Switch (agg1): Trunk, Access Ports & 4 P2P MAC-VRFs
# ----------------------------------------------------------------------------
log_section "3. SR Linux Aggregation (agg1): Outer VLAN Trunk & 4 P2P MAC-VRFs"

e1_out="$(srl_cmd "agg1" "show interface ethernet-1/1 brief" || true)"
if echo "${e1_out}" | grep -E -q "ethernet-1/1[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|[[:space:]]*up"; then
  pass "agg1: Northbound dot1q trunk ethernet-1/1 is UP"
else
  fail "agg1: Northbound dot1q trunk ethernet-1/1 is NOT UP"
fi

for vid in 101 102 201 202; do
  if srl_cmd "agg1" "show interface ethernet-1/1.${vid}" | grep -qi "is up"; then
    pass "agg1: Trunk subinterface ethernet-1/1.${vid} (outer VLAN ${vid}) is UP"
  else
    fail "agg1: Trunk subinterface ethernet-1/1.${vid} (outer VLAN ${vid}) is NOT UP"
  fi
done

for port in ethernet-1/2 ethernet-1/3; do
  if srl_cmd "agg1" "show interface ${port} brief" | grep -E -q "${port}[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|[[:space:]]*up" && \
     srl_cmd "agg1" "show interface ${port}.0" | grep -qi "is up"; then
    pass "agg1: Southbound untagged port ${port}.0 (Customer A) is UP"
  else
    fail "agg1: Southbound untagged port ${port}.0 (Customer A) is NOT UP"
  fi
done

for port in ethernet-1/4 ethernet-1/5; do
  if [[ "${MODE}" == "baseline" ]]; then
    if srl_cmd "agg1" "show interface ${port} brief" | grep -E -q "${port}[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|"; then
      pass "agg1: Southbound port ${port} (Customer B) is pre-configured and admin-enabled"
    else
      fail "agg1: Southbound port ${port} (Customer B) is NOT admin-enabled"
    fi
  else
    if srl_cmd "agg1" "show interface ${port} brief" | grep -E -q "${port}[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|[[:space:]]*up" && \
       srl_cmd "agg1" "show interface ${port}.0" | grep -qi "is up"; then
      pass "agg1: Southbound untagged port ${port}.0 (Customer B) is UP"
    else
      fail "agg1: Southbound untagged port ${port}.0 (Customer B) is NOT UP"
    fi
  fi
done

ni_out="$(srl_cmd "agg1" "show network-instance summary" || true)"
for mvrf in mac-vrf-custA-site1 mac-vrf-custA-site2; do
  if echo "${ni_out}" | grep -E -q "${mvrf}[[:space:]]*\|[[:space:]]*mac-vrf[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|[[:space:]]*up"; then
    pass "agg1: P2P MAC-VRF ${mvrf} is operational UP"
  else
    fail "agg1: P2P MAC-VRF ${mvrf} is NOT UP"
  fi
done

for mvrf in mac-vrf-custB-site1 mac-vrf-custB-site2; do
  if [[ "${MODE}" == "baseline" ]]; then
    if echo "${ni_out}" | grep -E -q "${mvrf}[[:space:]]*\|[[:space:]]*mac-vrf[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|"; then
      pass "agg1: P2P MAC-VRF ${mvrf} is pre-configured and admin-enabled"
    else
      fail "agg1: P2P MAC-VRF ${mvrf} is NOT configured/enabled"
    fi
  else
    if echo "${ni_out}" | grep -E -q "${mvrf}[[:space:]]*\|[[:space:]]*mac-vrf[[:space:]]*\|[[:space:]]*enable[[:space:]]*\|[[:space:]]*up"; then
      pass "agg1: P2P MAC-VRF ${mvrf} is operational UP"
    else
      fail "agg1: P2P MAC-VRF ${mvrf} is NOT UP"
    fi
  fi
done

# ----------------------------------------------------------------------------
# 4. SR-1 PE (sr1a): Local Epipes & Dot1q SAPs (VLAN Swap to Colo 11/12)
# ----------------------------------------------------------------------------
log_section "4. SR-1 PE (sr1a): Local Epipes & VLAN Translation SAPs"

for svc_pair in "101:CUST-A-SITE1" "102:CUST-A-SITE2"; do
  svc_id="${svc_pair%%:*}"
  svc_name="${svc_pair##*:}"
  svc_out="$(sros_cmd "sr1a" "show service id ${svc_id} base" || true)"
  if echo "${svc_out}" | grep -q "Service Id[[:space:]]*:[[:space:]]*${svc_id}" && \
     echo "${svc_out}" | grep -q "Admin State[[:space:]]*:[[:space:]]*Up" && \
     echo "${svc_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
    pass "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) is Admin Up / Oper Up"
  else
    fail "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) is NOT Up"
  fi
done

sap_out="$(sros_cmd "sr1a" "show service sap-using" || true)"
for sap_pair in \
  "1/1/c1/1:101:101" "1/1/c2/1:11:101" \
  "1/1/c1/1:102:102" "1/1/c2/1:12:102"; do
  sap_id="${sap_pair%:*}"
  svc_id="${sap_pair##*:}"
  if echo "${sap_out}" | grep -E -q "^${sap_id}[[:space:]]+${svc_id}.*Up[[:space:]]+Up"; then
    pass "sr1a: SAP ${sap_id} (epipe ${svc_id}) is Admin Up / Oper Up"
  else
    fail "sr1a: SAP ${sap_id} (epipe ${svc_id}) is NOT Up/Up"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  sr1a_svcs="$(sros_cmd "sr1a" "show service service-using" || true)"
  for svc_pair in "201:CUST-B-SITE1" "202:CUST-B-SITE2"; do
    svc_id="${svc_pair%%:*}"
    svc_name="${svc_pair##*:}"
    if ! echo "${sr1a_svcs}" | grep -E -q "^${svc_id}[[:space:]]+Epipe" && \
       ! echo "${sr1a_svcs}" | grep -q "${svc_name}"; then
      pass "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) is intentionally unconfigured"
    else
      fail "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) should NOT exist in baseline"
    fi
  done
else
  for svc_pair in "201:CUST-B-SITE1" "202:CUST-B-SITE2"; do
    svc_id="${svc_pair%%:*}"
    svc_name="${svc_pair##*:}"
    svc_out="$(sros_cmd "sr1a" "show service id ${svc_id} base" || true)"
    if echo "${svc_out}" | grep -q "Service Id[[:space:]]*:[[:space:]]*${svc_id}" && \
       echo "${svc_out}" | grep -q "Admin State[[:space:]]*:[[:space:]]*Up" && \
       echo "${svc_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
      pass "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) is Admin Up / Oper Up"
    else
      fail "sr1a: epipe \"${svc_name}\" (service-id ${svc_id}) is NOT Up"
    fi
  done

  for sap_pair in \
    "1/1/c1/1:201:201" "1/1/c3/1:11:201" \
    "1/1/c1/1:202:202" "1/1/c3/1:12:202"; do
    sap_id="${sap_pair%:*}"
    svc_id="${sap_pair##*:}"
    if echo "${sap_out}" | grep -E -q "^${sap_id}[[:space:]]+${svc_id}.*Up[[:space:]]+Up"; then
      pass "sr1a: SAP ${sap_id} (epipe ${svc_id}) is Admin Up / Oper Up"
    else
      fail "sr1a: SAP ${sap_id} (epipe ${svc_id}) is NOT Up/Up"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 5. Customer Hub-and-Spoke Connectivity & Isolation
# ----------------------------------------------------------------------------
log_section "5. Customer Data-Plane Connectivity & Isolation"

if [[ "${MODE}" == "baseline" ]]; then
  for check in \
    "ce-b1:10.20.1.2/30" "ce-b1:10.20.11.1/32" \
    "ce-b2:10.20.2.2/30" "ce-b2:10.20.12.1/32" \
    "custB-colo:10.20.1.1/30" "custB-colo:10.20.2.1/30" "custB-colo:10.20.10.1/32"; do
    node="${check%%:*}"
    addr="${check##*:}"
    if docker exec "$(cname "${node}")" ip -br addr show 2>/dev/null | grep -q "${addr}"; then
      pass "FRR ${node} has pre-configured address ${addr}"
    else
      fail "FRR ${node} missing expected address ${addr}"
    fi
  done
fi

declare -a CUSTA_PINGS=(
  "ce-a1:10.10.1.1::Cust-A Site 1 transit (ce-a1 -> custA-colo eth1.11)"
  "ce-a2:10.10.2.1::Cust-A Site 2 transit (ce-a2 -> custA-colo eth1.12)"
  "ce-a1:10.10.10.1:10.10.11.1:Cust-A Loopback (ce-a1 10.10.11.1 -> custA-colo 10.10.10.1)"
  "ce-a2:10.10.10.1:10.10.12.1:Cust-A Loopback (ce-a2 10.10.12.1 -> custA-colo 10.10.10.1)"
  "ce-a1:10.10.12.1:10.10.11.1:Cust-A Hub-and-Spoke Loopback (ce-a1 -> custA-colo -> ce-a2)"
  "ce-a2:10.10.11.1:10.10.12.1:Cust-A Hub-and-Spoke Loopback reverse (ce-a2 -> custA-colo -> ce-a1)"
)

for t in "${CUSTA_PINGS[@]}"; do
  IFS=':' read -r node dst src desc <<< "${t}"
  if frr_ping_zero_loss "${node}" "${dst}" "${src}"; then
    pass "${desc} (3/3, 0% loss)"
  else
    fail "${desc} FAILED"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  declare -a CUSTB_BASELINE_FAIL=(
    "ce-b1:10.20.1.1::Baseline: Cust-B Site 1 transit fails before PE provisioning (ce-b1 -> custB-colo)"
    "ce-b2:10.20.2.1::Baseline: Cust-B Site 2 transit fails before PE provisioning (ce-b2 -> custB-colo)"
    "ce-b1:10.20.10.1:10.20.11.1:Baseline: Cust-B Site 1 loopback fails before PE provisioning"
    "ce-b2:10.20.10.1:10.20.12.1:Baseline: Cust-B Site 2 loopback fails before PE provisioning"
  )
  for t in "${CUSTB_BASELINE_FAIL[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping_must_fail "${node}" "${dst}" "${src}"; then
      pass "${desc}"
    else
      fail "${desc} - UNEXPECTED REACHABILITY IN BASELINE!"
    fi
  done
else
  declare -a CUSTB_PINGS=(
    "ce-b1:10.20.1.1::Cust-B Site 1 transit (ce-b1 -> custB-colo eth1.11)"
    "ce-b2:10.20.2.1::Cust-B Site 2 transit (ce-b2 -> custB-colo eth1.12)"
    "ce-b1:10.20.10.1:10.20.11.1:Cust-B Loopback (ce-b1 10.20.11.1 -> custB-colo 10.20.10.1)"
    "ce-b2:10.20.10.1:10.20.12.1:Cust-B Loopback (ce-b2 10.20.12.1 -> custB-colo 10.20.10.1)"
    "ce-b1:10.20.12.1:10.20.11.1:Cust-B Hub-and-Spoke Loopback (ce-b1 -> custB-colo -> ce-b2)"
    "ce-b2:10.20.11.1:10.20.12.1:Cust-B Hub-and-Spoke Loopback reverse (ce-b2 -> custB-colo -> ce-b1)"
  )
  for t in "${CUSTB_PINGS[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping_zero_loss "${node}" "${dst}" "${src}"; then
      pass "${desc} (3/3, 0% loss)"
    else
      fail "${desc} FAILED"
    fi
  done

  declare -a ISO_TESTS=(
    "ce-a1:10.20.11.1:10.10.11.1:Isolation (ce-a1 -> ce-b1 loopback blocked)"
    "ce-a1:10.20.10.1:10.10.11.1:Isolation (ce-a1 -> custB-colo loopback blocked)"
    "ce-b1:10.10.11.1:10.20.11.1:Isolation (ce-b1 -> ce-a1 loopback blocked)"
    "ce-b1:10.10.10.1:10.20.11.1:Isolation (ce-b1 -> custA-colo loopback blocked)"
    "custA-colo:10.20.10.1:10.10.10.1:Isolation (custA-colo -> custB-colo blocked)"
    "custB-colo:10.10.10.1:10.20.10.1:Isolation (custB-colo -> custA-colo blocked)"
  )
  for t in "${ISO_TESTS[@]}"; do
    IFS=':' read -r node dst src desc <<< "${t}"
    if frr_ping_must_fail "${node}" "${dst}" "${src}"; then
      pass "${desc}"
    else
      fail "${desc} - UNEXPECTED REACHABILITY!"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 6. Live Wire Proof: agg1:e1-1 & Colo Swap (11/12)
# ----------------------------------------------------------------------------
log_section "6. Live Wire Proof: SP Outer VLANs & Colo Swap (11/12)"

CAP_AGG="$(mktemp /tmp/lab01-agg-e1-1.XXXXXX)"
CAP_CA="$(mktemp /tmp/lab01-custA-colo.XXXXXX)"
CAP_CB="$(mktemp /tmp/lab01-custB-colo.XXXXXX)"
trap 'rm -f "${CAP_AGG}" "${CAP_CA}" "${CAP_CB}"' EXIT

PID_CA="$(node_pid custA-colo)"
PID_CB="$(node_pid custB-colo)"

NSENTER_CMD=(nsenter)
if ! command -v nsenter >/dev/null 2>&1 || ! command -v tcpdump >/dev/null 2>&1; then
  echo -e "  [${YELLOW}WARN${NC}] Host 'nsenter' and 'tcpdump' are required for colo-side VLAN tag captures (e.g., 'sudo apt install -y tcpdump util-linux')." >&2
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
  info "Starting simultaneous tcpdump captures on agg1:e1-1 and custA-colo:eth1..."
  timeout -s INT 12 docker exec "$(cname "agg1")" tcpdump -i e1-1 -e -nn -U -l >"${CAP_AGG}" 2>/dev/null &
  TCP_AGG=$!
  "${NSENTER_CMD[@]}" -t "${PID_CA}" -n timeout -s INT 12 tcpdump -i eth1 -e -nn -U -l >"${CAP_CA}" 2>/dev/null &
  TCP_CA=$!

  sleep 2
  docker exec "$(cname ce-a1)" ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1 >/dev/null 2>&1 || true

  sleep 1
  stop_cap "${TCP_AGG}" 0
  stop_cap "${TCP_CA}" "${USE_SUDO_NSENTER}"
  wait "${TCP_AGG}" "${TCP_CA}" 2>/dev/null || true

  for vid in 101 102; do
    if grep -E -q "vlan ${vid}," "${CAP_AGG}"; then
      sample="$(grep -E "vlan ${vid}," "${CAP_AGG}" | head -n 1)"
      pass "agg1:e1-1 tcpdump observed Customer A SP outer 802.1Q VLAN ${vid}"
      info "  sample: ${sample}"
    else
      fail "agg1:e1-1 tcpdump did NOT observe Customer A SP outer 802.1Q VLAN ${vid}"
    fi
  done

  for vid in 11 12; do
    if grep -E -q "vlan ${vid}," "${CAP_CA}"; then
      sample="$(grep -E "vlan ${vid}," "${CAP_CA}" | head -n 1)"
      pass "custA-colo:eth1 tcpdump observed swapped Customer A trunk VLAN ${vid}"
      info "  sample: ${sample}"
    else
      fail "custA-colo:eth1 tcpdump did NOT observe swapped Customer A VLAN ${vid}"
    fi
  done
else
  info "Starting simultaneous tcpdump captures on agg1:e1-1, custA-colo:eth1, and custB-colo:eth1..."
  timeout -s INT 15 docker exec "$(cname "agg1")" tcpdump -i e1-1 -e -nn -U -l >"${CAP_AGG}" 2>/dev/null &
  TCP_AGG=$!
  "${NSENTER_CMD[@]}" -t "${PID_CA}" -n timeout -s INT 15 tcpdump -i eth1 -e -nn -U -l >"${CAP_CA}" 2>/dev/null &
  TCP_CA=$!
  "${NSENTER_CMD[@]}" -t "${PID_CB}" -n timeout -s INT 15 tcpdump -i eth1 -e -nn -U -l >"${CAP_CB}" 2>/dev/null &
  TCP_CB=$!

  sleep 2

  # Trigger hub-and-spoke loopback traffic across all 4 SP outer VLANs and both colo trunks
  docker exec "$(cname ce-a1)" ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b1)" ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1 >/dev/null 2>&1 || true

  sleep 1
  stop_cap "${TCP_AGG}" 0
  stop_cap "${TCP_CA}" "${USE_SUDO_NSENTER}"
  stop_cap "${TCP_CB}" "${USE_SUDO_NSENTER}"
  wait "${TCP_AGG}" "${TCP_CA}" "${TCP_CB}" 2>/dev/null || true

  for vid in 101 102 201 202; do
    if grep -E -q "vlan ${vid}," "${CAP_AGG}"; then
      sample="$(grep -E "vlan ${vid}," "${CAP_AGG}" | head -n 1)"
      pass "agg1:e1-1 tcpdump observed SP outer 802.1Q VLAN ${vid}"
      info "  sample: ${sample}"
    else
      fail "agg1:e1-1 tcpdump did NOT observe SP outer 802.1Q VLAN ${vid}"
    fi
  done

  for vid in 11 12; do
    if grep -E -q "vlan ${vid}," "${CAP_CA}"; then
      sample="$(grep -E "vlan ${vid}," "${CAP_CA}" | head -n 1)"
      pass "custA-colo:eth1 tcpdump observed swapped Customer A trunk VLAN ${vid}"
      info "  sample: ${sample}"
    else
      fail "custA-colo:eth1 tcpdump did NOT observe swapped Customer A VLAN ${vid}"
    fi
  done

  for vid in 11 12; do
    if grep -E -q "vlan ${vid}," "${CAP_CB}"; then
      sample="$(grep -E "vlan ${vid}," "${CAP_CB}" | head -n 1)"
      pass "custB-colo:eth1 tcpdump observed independently reused Customer B trunk VLAN ${vid}"
      info "  sample: ${sample}"
    else
      fail "custB-colo:eth1 tcpdump did NOT observe Customer B VLAN ${vid}"
    fi
  done
fi

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
log_section "Verification Summary (${LAB_NAME} — ${MODE})"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 1 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 1 (${MODE}) verification checks PASSED!${NC}"
exit 0
