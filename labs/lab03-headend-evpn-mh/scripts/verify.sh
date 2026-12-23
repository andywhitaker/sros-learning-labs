#!/usr/bin/env bash
# End-to-end verification suite for Lab 3:
#   Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)
#   2x 7750 SR-1 Headend Active/Active EVPN-MPLS Pair + SR Linux LACP agg1 + 4x Pure-L2 7250 IXR-e2n
#
# Usage:
#   ./labs/lab03-headend-evpn-mh/scripts/verify.sh             Full completion grade (Customer A + Customer B)
#   ./labs/lab03-headend-evpn-mh/scripts/verify.sh --baseline  Baseline check (Cust-A & ESI-AGG1 live, Cust-B unconfigured)
#   ./labs/lab03-headend-evpn-mh/scripts/verify.sh --failover  Full grade + asymmetric single-link failover & automatic recovery
set -euo pipefail

MODE="full"
RUN_FAILOVER=0
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    --failover)
      MODE="full"
      RUN_FAILOVER=1
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline | --failover]"
      echo "  (default)    Full completion check: Customer A + Customer B Active/Active EVPN-MPLS"
      echo "  --baseline   Baseline check: Customer A & ESI-AGG1 live, Customer B unconfigured"
      echo "  --failover   Full check + asymmetric single-link failover & guaranteed port restore"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--baseline | --failover]" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab03-headend-evpn-mh.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab03-headend-evpn-mh")"
LAB_NAME="${LAB_NAME:-lab03-headend-evpn-mh}"

PASS=0
FAIL=0
PORTS_SHUT=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

HEADEND_NODES=(sr1a sr1b)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
ALL_NODES=(sr1a sr1b agg1 ixr-a1 ixr-a2 ixr-b1 ixr-b2 custA-colo custB-colo ce-a1 ce-a2 ce-b1 ce-b2)

ESI_AGG1="01:00:00:00:00:00:10:00:00:10"
ESI_CUSTA="01:00:00:00:00:00:11:00:00:11"
ESI_CUSTB="01:00:00:00:00:00:22:00:00:22"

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

restore_failover_ports() {
  if [[ "${PORTS_SHUT}" -eq 1 ]]; then
    info "EXIT trap: restoring sr1a Customer B colo port 1/1/c4/1..."
    sros_cfg sr1a "port 1/1/c4/1 admin-state enable" >/dev/null 2>&1 || true
    PORTS_SHUT=0
  fi
}
trap restore_failover_ports EXIT

srl_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sr_cli -d "${cmd}" 2>/dev/null
}

frr_ping_zero_loss() {
  local node="$1"
  local src="$2"
  local dst="$3"
  local out
  for _ in 1 2; do
    docker exec "$(cname "${node}")" ping -c 1 -W 2 -I "${src}" "${dst}" >/dev/null 2>&1 || true
    out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 -I "${src}" "${dst}" 2>&1 || true)"
    if echo "${out}" | grep -qE "3 packets transmitted, 3 (packets )?received, 0(\.0+)?% packet loss"; then
      return 0
    fi
    sleep 2
  done
  return 1
}

frr_ping_fails() {
  local node="$1"
  local src="$2"
  local dst="$3"
  local out
  out="$(docker exec "$(cname "${node}")" ping -c 2 -W 1 -I "${src}" "${dst}" 2>&1 || true)"
  if echo "${out}" | grep -qE "[1-9][0-9]* packets? received"; then
    return 1
  fi
  return 0
}

info "Running Lab 3 verification in mode: ${MODE}$( [[ "${RUN_FAILOVER}" -eq 1 ]] && echo " (+failover)" )"

for dep in docker sshpass ssh; do
  if ! command -v "${dep}" >/dev/null 2>&1; then
    echo -e "  [${RED}FAIL${NC}] Missing required host tool: ${dep} (see getting-started.html)" >&2
    exit 1
  fi
done

# ----------------------------------------------------------------------------
# 1. Container Health & SR OS Hardware Checks (All 13 Nodes)
# ----------------------------------------------------------------------------
log_section "1. Container Status & SR OS Hardware Checks (13 Nodes)"

for n in "${ALL_NODES[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$(cname "${n}")" 2>/dev/null || echo "missing")"
  if [[ "${status}" == "running" ]]; then
    pass "Container $(cname "${n}") is running"
  else
    fail "Container $(cname "${n}") status=${status}"
  fi
done

for n in "${HEADEND_NODES[@]}"; do
  sr_ok=0
  for _ in $(seq 1 30); do
    out="$(sros_cmd "${n}" "show mda" || true)"
    if echo "${out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
      sr_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${sr_ok}" -eq 1 ]]; then
    pass "${n}: 7750 SR-1 MDA 1/1 me12-100gb-qsfp28 is provisioned and up"
  else
    fail "${n}: 7750 SR-1 MDA 1/1 me12-100gb-qsfp28 not up"
  fi
done

for n in "${IXR_NODES[@]}"; do
  ixr_ok=0
  for _ in $(seq 1 35); do
    out="$(sros_cmd "${n}" "show card" || true)"
    if echo "${out}" | grep -q "cpm-ixr-e2n" && echo "${out}" | grep -E -q "imm4-sfp\+4-sfp\+[[:space:]]+up[[:space:]]+up"; then
      ixr_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${ixr_ok}" -eq 1 ]]; then
    pass "${n}: 7250 IXR-e2n CPM & IMM card are up"
  else
    fail "${n}: 7250 IXR-e2n card check failed"
  fi
done

# ----------------------------------------------------------------------------
# 2. Pure Layer 2 Remote Access PEs (ixr-a1, ixr-a2, ixr-b1, ixr-b2)
# ----------------------------------------------------------------------------
log_section "2. Pure Layer 2 Remote Access PEs (Zero MPLS/IS-IS/BGP)"

for entry in \
  "ixr-a1:101:CUST-A-SITE1" \
  "ixr-a2:102:CUST-A-SITE2" \
  "ixr-b1:201:CUST-B-SITE1" \
  "ixr-b2:202:CUST-B-SITE2"; do
  IFS=':' read -r ixr sid sname <<< "${entry}"
  ixr_l2_ok=0
  for _ in $(seq 1 15); do
    p1_out="$(sros_cmd "${ixr}" "show port 1/1/c1/1" || true)"
    p2_out="$(sros_cmd "${ixr}" "show port 1/1/c2/1" || true)"
    svc_out="$(sros_cmd "${ixr}" "show service id ${sid} base" || true)"
    sap_out="$(sros_cmd "${ixr}" "show service sap-using" || true)"
    if echo "${p1_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
       echo "${p1_out}" | grep -E -qi "Encap Type[[:space:]]*:[[:space:]]*(802\.1q|q-tag)" && \
       echo "${p2_out}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
       echo "${p2_out}" | grep -E -qi "Encap Type[[:space:]]*:[[:space:]]*null" && \
       echo "${svc_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${sap_out}" | grep -E -q "^1/1/c1/1:${sid}[[:space:]]+${sid}.*Up[[:space:]]+Up" && \
       echo "${sap_out}" | grep -E -q "^1/1/c2/1[[:space:]]+${sid}.*Up[[:space:]]+Up"; then
      ixr_l2_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${ixr_l2_ok}" -eq 1 ]]; then
    pass "${ixr}: Pure-L2 epipe ${sid} (${sname}) Up/Up (1/1/c2/1 null <-> 1/1/c1/1:${sid} dot1q)"
  else
    fail "${ixr}: Pure-L2 ports or epipe ${sid} check failed"
  fi
done

# ----------------------------------------------------------------------------
# 3. SR Linux Aggregation Switch (agg1): 802.3ad LACP lag1 & 4 P2P MAC-VRFs
# ----------------------------------------------------------------------------
log_section "3. SR Linux Aggregation (agg1): LACP lag1 & 4 P2P MAC-VRFs"

lag1_ok=0
for _ in $(seq 1 20); do
  lag_state="$(srl_cmd agg1 "info from state interface lag1" || true)"
  if echo "${lag_state}" | grep -q "oper-state up" && \
     echo "${lag_state}" | grep -q "ethernet-1/1" && \
     echo "${lag_state}" | grep -q "ethernet-1/2" && \
     [[ "$(echo "${lag_state}" | grep -c "synchronization IN_SYNC" || true)" -ge 2 ]] && \
     echo "${lag_state}" | grep -qi "partner-id 00:00:00:00:00:10"; then
    lag1_ok=1
    break
  fi
  sleep 2
done
if [[ "${lag1_ok}" -eq 1 ]]; then
  pass "agg1: 802.3ad LACP lag1 is UP with 2/2 IN_SYNC members (e1-1 -> sr1a, e1-2 -> sr1b, partner 00:00:00:00:00:10)"
else
  fail "agg1: LACP lag1 check failed (expected oper-state up, 2x IN_SYNC members, partner 00:00:00:00:00:10)"
fi

for pair in "101:ethernet-1/3" "102:ethernet-1/4" "201:ethernet-1/5" "202:ethernet-1/6"; do
  vid="${pair%%:*}"
  port="${pair##*:}"
  lag_sub="$(srl_cmd agg1 "info from state interface lag1 subinterface ${vid} oper-state" || true)"
  acc_sub="$(srl_cmd agg1 "info from state interface ${port} subinterface ${vid} oper-state" || true)"
  mv_out="$(srl_cmd agg1 "info from state network-instance mac-vrf-${vid} oper-state" || true)"
  if echo "${lag_sub}" | grep -q "oper-state up" && \
     echo "${acc_sub}" | grep -q "oper-state up" && \
     echo "${mv_out}" | grep -q "oper-state up"; then
    pass "agg1: mac-vrf-${vid} UP (${port}.${vid} <-> lag1.${vid})"
  else
    fail "agg1: mac-vrf-${vid} or subinterfaces (${port}.${vid} / lag1.${vid}) NOT UP"
  fi
done

# ----------------------------------------------------------------------------
# 4. 2-Node Inter-Headend Fabric (sr1a <-> sr1b ONLY: IS-IS/SR-ISIS/iBGP EVPN)
# ----------------------------------------------------------------------------
log_section "4. 2-Node Inter-Headend Fabric (sr1a <-> sr1b: IS-IS/SR-ISIS/iBGP EVPN)"

for n in "${HEADEND_NODES[@]}"; do
  peer_ip="10.0.0.2"
  peer_sid="102"
  self_ip="10.0.0.1"
  self_sid="101"
  if [[ "${n}" == "sr1b" ]]; then
    peer_ip="10.0.0.1"
    peer_sid="101"
    self_ip="10.0.0.2"
    self_sid="102"
  fi

  isis_ok=0
  for _ in $(seq 1 20); do
    isis_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
    up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
    if [[ "${up_cnt}" -eq 1 ]]; then
      isis_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${isis_ok}" -eq 1 ]]; then
    pass "${n}: IS-IS L2 Up adjacencies = 1 (direct 2-node sr1a <-> sr1b link only)"
  else
    fail "${n}: expected exactly 1 IS-IS L2 Up adjacency between sr1a & sr1b"
  fi

  sr_ok=0
  for _ in $(seq 1 15); do
    psid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
    tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol isis" || true)"
    if echo "${psid_out}" | grep -E -q "^${self_ip}/32[[:space:]]+${self_sid}[[:space:]]" && \
       echo "${psid_out}" | grep -E -q "^${peer_ip}/32[[:space:]]+${peer_sid}[[:space:]]" && \
       echo "${tt_out}" | grep -E -q "^${peer_ip}/32.*isis \(0\)"; then
      sr_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${sr_ok}" -eq 1 ]]; then
    pass "${n}: SR-ISIS Node-SIDs (16101/16102) & SR-ISIS tunnel to ${peer_ip} present"
  else
    fail "${n}: missing SR-ISIS Node-SID or tunnel to ${peer_ip}"
  fi

  bgp_ok=0
  for _ in $(seq 1 25); do
    bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
    est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
    if [[ "${est_cnt}" -eq 1 ]]; then
      bgp_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${bgp_ok}" -eq 1 ]]; then
    pass "${n}: direct iBGP EVPN session Established with peer ${peer_ip}"
  else
    fail "${n}: direct iBGP EVPN session with ${peer_ip} not Established"
  fi

  og_out="$(sros_cmd "${n}" "show service oper-group \"CORE-EVPN\"" || true)"
  if echo "${og_out}" | grep -qiE "Oper Status[[:space:]]*:[[:space:]]*up"; then
    pass "${n}: oper-group CORE-EVPN is up (monitoring inter-headend link 1/1/c1/1)"
  else
    fail "${n}: oper-group CORE-EVPN is not up"
  fi
done

# ----------------------------------------------------------------------------
# 5. Active/Active LAGs, Ethernet Segments (ESIs), EVPN Type-1/4 & Colo bond0
# ----------------------------------------------------------------------------
log_section "5. Active/Active LAGs, ESIs, EVPN Type-1/Type-4 Routes & Colo LACP"

for n in "${HEADEND_NODES[@]}"; do
  lag10_out="$(sros_cmd "${n}" "show lag 10" || true)"
  if echo "${lag10_out}" | grep -E -q "^10[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: lag-10 (to agg1:lag1) is Admin Up / Oper Up"
  else
    fail "${n}: lag-10 (to agg1:lag1) not Up/Up"
  fi

  es_agg="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-AGG1\"" || true)"
  if echo "${es_agg}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_agg}" | grep -q "${ESI_AGG1}" && \
     echo "${es_agg}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: ESI-AGG1 (${ESI_AGG1}) is Oper Up & allActive"
  else
    fail "${n}: ESI-AGG1 check failed (expected Oper Up & allActive)"
  fi

  lag1_out="$(sros_cmd "${n}" "show lag 1" || true)"
  if echo "${lag1_out}" | grep -E -q "^1[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: lag-1 (Cust-A reference) is Admin Up / Oper Up"
  else
    fail "${n}: lag-1 (Cust-A reference) not Up/Up"
  fi

  es_a="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-COLO\"" || true)"
  if echo "${es_a}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_a}" | grep -q "${ESI_CUSTA}" && \
     echo "${es_a}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: ESI-CUSTA-COLO (${ESI_CUSTA}) is Oper Up & allActive"
  else
    fail "${n}: ESI-CUSTA-COLO check failed (expected Oper Up & allActive)"
  fi

  if [[ "${MODE}" == "baseline" ]]; then
    lag2_out="$(sros_cmd "${n}" "show lag 2" || true)"
    es_b="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
    if ! echo "${lag2_out}" | grep -E -q "^2[[:space:]]+up[[:space:]]+up" && \
       ! echo "${es_b}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
      pass "${n}: lag-2 & ESI-CUSTB-COLO are intentionally unconfigured in baseline"
    else
      fail "${n}: lag-2 or ESI-CUSTB-COLO should NOT be active in baseline"
    fi
  else
    lag2_out="$(sros_cmd "${n}" "show lag 2" || true)"
    if echo "${lag2_out}" | grep -E -q "^2[[:space:]]+up[[:space:]]+up"; then
      pass "${n}: lag-2 (Cust-B) is Admin Up / Oper Up"
    else
      fail "${n}: lag-2 (Cust-B) not Up/Up"
    fi

    es_b="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
    if echo "${es_b}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${es_b}" | grep -q "${ESI_CUSTB}" && \
       echo "${es_b}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
      pass "${n}: ESI-CUSTB-COLO (${ESI_CUSTB}) is Oper Up & allActive"
    else
      fail "${n}: ESI-CUSTB-COLO check failed (expected Oper Up & allActive)"
    fi
  fi
done

# EVPN Type-4 (ES) and Type-1 (Auto-Discovery) route exchange between sr1a & sr1b
t4_base_ok=0
t1_base_ok=0
for _ in $(seq 1 15); do
  sr1a_es="$(sros_cmd sr1a "show router bgp routes evpn eth-seg" || true)"
  sr1b_es="$(sros_cmd sr1b "show router bgp routes evpn eth-seg" || true)"
  sr1a_ad="$(sros_cmd sr1a "show router bgp routes evpn auto-disc" || true)"
  sr1b_ad="$(sros_cmd sr1b "show router bgp routes evpn auto-disc" || true)"
  if echo "${sr1a_es}" | grep -q "${ESI_AGG1} 10.0.0.2" && \
     echo "${sr1b_es}" | grep -q "${ESI_AGG1} 10.0.0.1" && \
     echo "${sr1a_es}" | grep -q "${ESI_CUSTA} 10.0.0.2" && \
     echo "${sr1b_es}" | grep -q "${ESI_CUSTA} 10.0.0.1"; then
    t4_base_ok=1
  fi
  if echo "${sr1a_ad}" | grep -q "${ESI_AGG1}" && \
     echo "${sr1b_ad}" | grep -q "${ESI_AGG1}" && \
     echo "${sr1a_ad}" | grep -q "${ESI_CUSTA}" && \
     echo "${sr1b_ad}" | grep -q "${ESI_CUSTA}"; then
    t1_base_ok=1
  fi
  if [[ "${t4_base_ok}" -eq 1 && "${t1_base_ok}" -eq 1 ]]; then
    break
  fi
  sleep 2
done
if [[ "${t4_base_ok}" -eq 1 ]]; then
  pass "Headend pair: EVPN Type-4 ES routes exchanged for ESI-AGG1 & ESI-CUSTA-COLO"
else
  fail "Headend pair: missing EVPN Type-4 ES routes for ESI-AGG1 or ESI-CUSTA-COLO"
fi
if [[ "${t1_base_ok}" -eq 1 ]]; then
  pass "Headend pair: EVPN Type-1 EAD routes present for ESI-AGG1 & ESI-CUSTA-COLO"
else
  fail "Headend pair: missing EVPN Type-1 EAD routes for ESI-AGG1 or ESI-CUSTA-COLO"
fi

if [[ "${MODE}" == "full" ]]; then
  t4_b_ok=0
  t1_b_ok=0
  for _ in $(seq 1 15); do
    if echo "${sr1a_es}" | grep -q "${ESI_CUSTB} 10.0.0.2" && \
       echo "${sr1b_es}" | grep -q "${ESI_CUSTB} 10.0.0.1"; then
      t4_b_ok=1
    fi
    if echo "${sr1a_ad}" | grep -q "${ESI_CUSTB}" && \
       echo "${sr1b_ad}" | grep -q "${ESI_CUSTB}"; then
      t1_b_ok=1
    fi
    if [[ "${t4_b_ok}" -eq 1 && "${t1_b_ok}" -eq 1 ]]; then
      break
    fi
    sleep 2
    sr1a_es="$(sros_cmd sr1a "show router bgp routes evpn eth-seg" || true)"
    sr1b_es="$(sros_cmd sr1b "show router bgp routes evpn eth-seg" || true)"
    sr1a_ad="$(sros_cmd sr1a "show router bgp routes evpn auto-disc" || true)"
    sr1b_ad="$(sros_cmd sr1b "show router bgp routes evpn auto-disc" || true)"
  done
  if [[ "${t4_b_ok}" -eq 1 ]]; then
    pass "Headend pair: EVPN Type-4 ES routes exchanged for ESI-CUSTB-COLO"
  else
    fail "Headend pair: missing EVPN Type-4 ES routes for ESI-CUSTB-COLO"
  fi
  if [[ "${t1_b_ok}" -eq 1 ]]; then
    pass "Headend pair: EVPN Type-1 EAD routes present for ESI-CUSTB-COLO"
  else
    fail "Headend pair: missing EVPN Type-1 EAD routes for ESI-CUSTB-COLO"
  fi
fi

# Colo Linux 802.3ad LACP bond0 checks
bond_a_ok=0
for _ in $(seq 1 15); do
  bond_a="$(docker exec "$(cname custA-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
  if echo "${bond_a}" | grep -q "MII Status: up" && \
     echo "${bond_a}" | grep -q "Number of ports: 2" && \
     echo "${bond_a}" | grep -qi "Partner Mac Address: 00:00:00:00:00:11"; then
    bond_a_ok=1
    break
  fi
  sleep 1
done
if [[ "${bond_a_ok}" -eq 1 ]]; then
  pass "custA-colo: 802.3ad LACP bond0 UP with 2/2 active ports (Partner 00:00:00:00:00:11 = sr1a + sr1b)"
else
  fail "custA-colo: bond0 LACP check failed (expected 2 active ports, partner 00:00:00:00:00:11)"
fi

if [[ "${MODE}" == "baseline" ]]; then
  bond_b="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
  if ! echo "${bond_b}" | grep -qi "Partner Mac Address: 00:00:00:00:00:22"; then
    pass "custB-colo: bond0 has no active LACP partner yet in baseline (waiting for lag-2)"
  else
    fail "custB-colo: unexpected LACP partner 00:00:00:00:00:22 in baseline"
  fi
else
  bond_b_ok=0
  for _ in $(seq 1 15); do
    bond_b="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
    if echo "${bond_b}" | grep -q "MII Status: up" && \
       echo "${bond_b}" | grep -q "Number of ports: 2" && \
       echo "${bond_b}" | grep -qi "Partner Mac Address: 00:00:00:00:00:22"; then
      bond_b_ok=1
      break
    fi
    sleep 1
  done
  if [[ "${bond_b_ok}" -eq 1 ]]; then
    pass "custB-colo: 802.3ad LACP bond0 UP with 2/2 active ports (Partner 00:00:00:00:00:22 = sr1a + sr1b)"
  else
    fail "custB-colo: bond0 LACP check failed (expected 2 active ports, partner 00:00:00:00:00:22)"
  fi
fi

# ----------------------------------------------------------------------------
# 6. Headend 2-SAP Active/Active EVPN-MPLS VPLS Services (101, 102, 201, 202)
# ----------------------------------------------------------------------------
log_section "6. Headend 2-SAP Active/Active EVPN-MPLS VPLS Services"

for n in "${HEADEND_NODES[@]}"; do
  a_ok=0
  b_ok=0
  for _ in $(seq 1 20); do
    svc_out="$(sros_cmd "${n}" "show service service-using" || true)"
    sap_out="$(sros_cmd "${n}" "show service sap-using" || true)"
    if echo "${svc_out}" | grep -E -q "^101[[:space:]]+VPLS[[:space:]]+Up[[:space:]]+Up[[:space:]]+10[[:space:]]+CUST-A-SITE1" && \
       echo "${svc_out}" | grep -E -q "^102[[:space:]]+VPLS[[:space:]]+Up[[:space:]]+Up[[:space:]]+10[[:space:]]+CUST-A-SITE2" && \
       echo "${sap_out}" | grep -E -q "^lag-10:101[[:space:]]+101.*Up[[:space:]]+Up" && \
       echo "${sap_out}" | grep -E -q "^lag-1:11[[:space:]]+101.*Up[[:space:]]+Up" && \
       echo "${sap_out}" | grep -E -q "^lag-10:102[[:space:]]+102.*Up[[:space:]]+Up" && \
       echo "${sap_out}" | grep -E -q "^lag-1:12[[:space:]]+102.*Up[[:space:]]+Up"; then
      a_ok=1
    fi
    if [[ "${MODE}" == "full" ]]; then
      if echo "${svc_out}" | grep -E -q "^201[[:space:]]+VPLS[[:space:]]+Up[[:space:]]+Up[[:space:]]+20[[:space:]]+CUST-B-SITE1" && \
         echo "${svc_out}" | grep -E -q "^202[[:space:]]+VPLS[[:space:]]+Up[[:space:]]+Up[[:space:]]+20[[:space:]]+CUST-B-SITE2" && \
         echo "${sap_out}" | grep -E -q "^lag-10:201[[:space:]]+201.*Up[[:space:]]+Up" && \
         echo "${sap_out}" | grep -E -q "^lag-2:11[[:space:]]+201.*Up[[:space:]]+Up" && \
         echo "${sap_out}" | grep -E -q "^lag-10:202[[:space:]]+202.*Up[[:space:]]+Up" && \
         echo "${sap_out}" | grep -E -q "^lag-2:12[[:space:]]+202.*Up[[:space:]]+Up"; then
        b_ok=1
      fi
      if [[ "${a_ok}" -eq 1 && "${b_ok}" -eq 1 ]]; then
        break
      fi
    elif [[ "${a_ok}" -eq 1 ]]; then
      break
    fi
    sleep 2
  done

  if [[ "${a_ok}" -eq 1 ]]; then
    pass "${n}: Cust-A 2-SAP EVPN-MPLS VPLS 101 & 102 + all 4 SAPs are Up/Up"
  else
    fail "${n}: Cust-A VPLS 101/102 or SAPs not Up/Up"
  fi

  if [[ "${MODE}" == "baseline" ]]; then
    if ! echo "${svc_out}" | grep -E -q "^201[[:space:]]+VPLS" && \
       ! echo "${svc_out}" | grep -E -q "^202[[:space:]]+VPLS"; then
      pass "${n}: Cust-B VPLS 201 & 202 are intentionally unconfigured in baseline"
    else
      fail "${n}: Cust-B VPLS 201/202 should NOT exist in baseline"
    fi
  else
    if [[ "${b_ok}" -eq 1 ]]; then
      pass "${n}: Cust-B 2-SAP EVPN-MPLS VPLS 201 & 202 + all 4 SAPs are Up/Up"
    else
      fail "${n}: Cust-B VPLS 201/202 or SAPs not Up/Up"
    fi
  fi
done

# ----------------------------------------------------------------------------
# 7. End-to-End Customer Loopback Reachability & Strict Multi-Tenant Isolation
# ----------------------------------------------------------------------------
log_section "7. End-to-End Customer Loopback Reachability & Tenant Isolation"

if frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.10.1" && \
   frr_ping_zero_loss ce-a2 "10.10.12.1" "10.10.10.1" && \
   frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.12.1" && \
   frr_ping_zero_loss ce-a2 "10.10.12.1" "10.10.11.1"; then
  pass "Customer A loopbacks: ce-a1 (10.10.11.1) <-> custA-colo (10.10.10.1) <-> ce-a2 (10.10.12.1) = 0% loss"
else
  fail "Customer A loopback reachability failed (ce-a1 <-> custA-colo <-> ce-a2)"
fi

if [[ "${MODE}" == "baseline" ]]; then
  if frr_ping_fails ce-b1 "10.20.11.1" "10.20.10.1" && \
     frr_ping_fails ce-b2 "10.20.12.1" "10.20.10.1"; then
    pass "Baseline: Customer B pings fail (100% loss) before Cust-B LAG, ESI & VPLS provisioning"
  else
    fail "Baseline: unexpected Customer B reachability before configuration!"
  fi
else
  if frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.12.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.11.1"; then
    pass "Customer B loopbacks: ce-b1 (10.20.11.1) <-> custB-colo (10.20.10.1) <-> ce-b2 (10.20.12.1) = 0% loss"
  else
    fail "Customer B loopback reachability failed (ce-b1 <-> custB-colo <-> ce-b2)"
  fi

  if frr_ping_fails ce-a1 "10.10.11.1" "10.20.10.1" && \
     frr_ping_fails ce-a1 "10.10.11.1" "10.20.11.1" && \
     frr_ping_fails ce-b1 "10.20.11.1" "10.10.10.1" && \
     frr_ping_fails ce-b1 "10.20.11.1" "10.10.11.1"; then
    pass "Strict multi-tenant isolation verified: Cust-A cannot reach Cust-B (and vice versa)"
  else
    fail "Cross-customer isolation check failed!"
  fi
fi

# ----------------------------------------------------------------------------
# 8. Optional Asymmetric Single-Link Failover Test (--failover)
#    Shut ONLY sr1a:1/1/c4/1 (custB-colo link) while sr1a:1/1/c2/1 (agg1) and
#    sr1a:1/1/c1/1 (inter-headend EVPN-MPLS link) remain UP!
#    Frames hashed by agg1 onto sr1a hairpin over EVPN-MPLS (SID 16102) -> sr1b
#    -> custB-colo with 0% packet loss. Protected by EXIT trap!
# ----------------------------------------------------------------------------
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  log_section "8. Asymmetric Single-Link Failover Test (Shut sr1a 1/1/c4/1 Only)"

  info "Shutting sr1a port 1/1/c4/1 (Cust-B colo link) while keeping sr1a <-> agg1 (1/1/c2/1) UP..."
  PORTS_SHUT=1
  sros_cfg sr1a "port 1/1/c4/1 admin-state disable" >/dev/null

  # Bounded poll for fast LACP convergence & EVPN Type-1/Type-4 withdrawal
  for _ in $(seq 1 20); do
    bb="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
    es_b_down="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
    if echo "${bb}" | grep -q "Number of ports: 1" && \
       echo "${es_b_down}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down"; then
      break
    fi
    sleep 1
  done
  sleep 2

  sr1a_esb="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  sr1a_esagg="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-AGG1\"" || true)"
  sr1b_esb="$(sros_cmd sr1b "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"

  if echo "${sr1a_esb}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down" && \
     echo "${sr1a_esagg}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${sr1b_esb}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
    pass "Failover state: sr1a ESI-CUSTB-COLO=Down, sr1a ESI-AGG1=Up (asymmetric!), sr1b ESI-CUSTB-COLO=Up"
  else
    fail "Failover state mismatch (expected sr1a ESI-CUSTB-COLO Down, sr1a ESI-AGG1 Up, sr1b ESI-CUSTB-COLO Up)"
  fi

  bond_bf="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
  if echo "${bond_bf}" | grep -q "MII Status: up" && \
     echo "${bond_bf}" | grep -q "Number of ports: 1"; then
    pass "Failover: custB-colo bond0 stayed UP on surviving LACP link eth2 -> sr1b (1 active port)"
  else
    fail "Failover: custB-colo bond0 did not cleanly converge to 1 active port on sr1b"
  fi

  sr1b_es_routes="$(sros_cmd sr1b "show router bgp routes evpn eth-seg" || true)"
  if ! echo "${sr1b_es_routes}" | grep -q "${ESI_CUSTB} 10.0.0.1"; then
    pass "Failover: sr1a withdrew EVPN Type-4 ES route for ESI-CUSTB-COLO from sr1b"
  else
    fail "Failover: sr1b still sees sr1a (10.0.0.1) advertising ESI-CUSTB-COLO Type-4 route"
  fi

  if frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.12.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.11.1" && \
     frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.12.1"; then
    pass "Failover Data Plane: ALL Cust-B & Cust-A paths = 0% loss (sr1a hairpins Cust-B frames via EVPN-MPLS -> sr1b)"
  else
    fail "Failover Data Plane: packet loss detected during asymmetric sr1a 1/1/c4/1 outage"
  fi

  info "Restoring sr1a port 1/1/c4/1..."
  sros_cfg sr1a "port 1/1/c4/1 admin-state enable" >/dev/null
  PORTS_SHUT=0

  for _ in $(seq 1 30); do
    es_b_up="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
    bond_br="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
    if echo "${es_b_up}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${bond_br}" | grep -q "Number of ports: 2"; then
      break
    fi
    sleep 1
  done
  sleep 2

  sr1a_esb_r="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  bond_br="$(docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 2>/dev/null || true)"
  if echo "${sr1a_esb_r}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${sr1a_esb_r}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive" && \
     echo "${bond_br}" | grep -q "Number of ports: 2" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.12.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.11.1"; then
    pass "Recovery OK: sr1a ESI-CUSTB-COLO back Up/allActive, custB-colo bond0 2/2 LACP Up, 0% loss"
  else
    fail "Recovery FAILED after restoring sr1a port 1/1/c4/1"
  fi
fi

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
log_section "Verification Summary (${LAB_NAME} — ${MODE}$( [[ "${RUN_FAILOVER}" -eq 1 ]] && echo " + failover" ))"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 3 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 3 (${MODE}) verification checks PASSED!${NC}"
exit 0
