#!/usr/bin/env bash
# End-to-end verification suite for Lab 3:
#   1-Sided vs. 2-Sided EVPN-VPWS All-Active ESI Multihoming (RFC 8214)
#   IS-IS Level-2 + SR-ISIS + TI-LFA + iBGP EVPN Full Mesh (4x 7750 SR-1)
#   Cust-A: 1-Sided Access Virtual ES (ESI-CUSTA-ACC) <-> Single-Homed Colo (sr2a)
#   Cust-B: 2-Sided End-to-End LACP ESI (ESI-CUSTB-ACC <-> ESI-CUSTB-COLO / bond0)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab03-vpws-esi-mh.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab03-vpws-esi-mh")"
LAB_NAME="${LAB_NAME:-lab03-vpws-esi-mh}"

RUN_FAILOVER=0
if [[ "${1:-}" == "--failover" ]]; then
  RUN_FAILOVER=1
fi

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

PE_NODES=(sr1a sr1b sr2a sr2b)
ACC_PE_NODES=(sr1a sr1b)
COLO_PE_NODES=(sr2a sr2b)
IXR_NODES=(ixr-a1 ixr-b1 ixr-b2)
FRR_NODES=(ce-a1 custA-colo ce-b1 ce-b2 custB-colo)
ALL_NODES=(sr1a sr1b sr2a sr2b agg1 ixr-a1 ixr-b1 ixr-b2 ce-a1 custA-colo ce-b1 ce-b2 custB-colo)

ESI_CUSTA_ACC="01:00:00:00:00:01:00:00:01:00"
ESI_CUSTB_ACC="01:00:00:00:00:01:00:00:02:00"
ESI_CUSTB_COLO="01:00:00:00:00:02:00:00:02:00"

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

srl_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sr_cli -d "${cmd}" 2>/dev/null
}

srl_cfg() {
  local node="$1"
  local cfg="$2"
  printf "enter candidate\n%s\ncommit now\n" "${cfg}" | \
    docker exec -i "$(cname "${node}")" sr_cli >/dev/null 2>&1
}

linux_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sh -c "${cmd}" 2>/dev/null
}

frr_ping_zero_loss() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    linux_cmd "${node}" "ping -c 1 -W 2 -I ${src} ${dst} >/dev/null 2>&1 || true" >/dev/null || true
    out="$(linux_cmd "${node}" "ping -c 3 -W 2 -I ${src} ${dst}" || true)"
  else
    linux_cmd "${node}" "ping -c 1 -W 2 ${dst} >/dev/null 2>&1 || true" >/dev/null || true
    out="$(linux_cmd "${node}" "ping -c 3 -W 2 ${dst}" || true)"
  fi
  echo "${out}" | grep -q "3 packets transmitted, 3 packets received, 0% packet loss"
}

frr_ping_fails() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    out="$(linux_cmd "${node}" "ping -c 2 -W 1 -w 3 -I ${src} ${dst}" || true)"
  else
    out="$(linux_cmd "${node}" "ping -c 2 -W 1 -w 3 ${dst}" || true)"
  fi
  echo "${out}" | grep -q "0 packets received, 100% packet loss"
}

# ----------------------------------------------------------------------------
# 1. Container Health, SR OS Hardware & Remote IXR-e2n Local Epipes
# ----------------------------------------------------------------------------
log_section "1. Container Status, SR OS Hardware & IXR-e2n Local Access Epipes"

for n in "${ALL_NODES[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$(cname "${n}")" 2>/dev/null || echo "missing")"
  if [[ "${status}" == "running" ]]; then
    pass "Container $(cname "${n}") is running"
  else
    fail "Container $(cname "${n}") status=${status}"
  fi
done

for n in "${PE_NODES[@]}"; do
  out="$(sros_cmd "${n}" "show mda" || true)"
  if echo "${out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: MDA 1/1 me12-100gb-qsfp28 is provisioned and up"
  else
    fail "${n}: MDA 1/1 me12-100gb-qsfp28 not up"
  fi
done

# 7250 IXR-e2n IMM card can take ~35-45s after fresh deploy; retry up to 30s
for n in "${IXR_NODES[@]}"; do
  ixr_ok=0
  for _ in $(seq 1 15); do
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

# Verify IXR-e2n local MPLS-free Epipes and ixr-a1 dual-uplink static lag-1
ixra_lag="$(sros_cmd ixr-a1 "show lag 1 detail" || true)"
if echo "${ixra_lag}" | grep -E -q "Adm[[:space:]]*:[[:space:]]*up[[:space:]]+Opr[[:space:]]*:[[:space:]]*up" && \
   echo "${ixra_lag}" | grep -E -q "LACP[[:space:]]*:[[:space:]]*disabled" && \
   echo "${ixra_lag}" | grep -E -q "Ports Up[[:space:]]*:[[:space:]]*2" && \
   echo "${ixra_lag}" | grep -E -q "1/1/c1/1[[:space:]]+up[[:space:]]+active[[:space:]]+up" && \
   echo "${ixra_lag}" | grep -E -q "1/1/c2/1[[:space:]]+up[[:space:]]+active[[:space:]]+up"; then
  pass "ixr-a1: Static dual-uplink lag-1 UP with 2 active ports (1/1/c1/1 & 1/1/c2/1)"
else
  fail "ixr-a1: Static dual-uplink lag-1 check failed"
fi

for pair in "ixr-a1:101" "ixr-b1:201" "ixr-b2:202"; do
  IFS=':' read -r ixr svc_id <<< "${pair}"
  svc_out="$(sros_cmd "${ixr}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^${svc_id}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up"; then
    pass "${ixr}: Local MPLS-free access Epipe ${svc_id} is Up/Up"
  else
    fail "${ixr}: Local MPLS-free access Epipe ${svc_id} is NOT Up/Up"
  fi
done

# ----------------------------------------------------------------------------
# 2. Underlay: IS-IS Level-2 & SR-ISIS Prefix-SIDs (16011/16012/16021/16022)
# ----------------------------------------------------------------------------
log_section "2. Underlay: IS-IS Level-2 & SR-ISIS Prefix-SIDs (16011/16012/16021/16022)"

for n in "${PE_NODES[@]}"; do
  isis_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
  up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
  if [[ "${up_cnt}" -ge 3 ]]; then
    pass "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected 3)"
  else
    fail "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected 3)"
  fi

  psid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
  tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol isis" || true)"
  missing=()
  for pair in "10.255.0.11:11:sr1a" "10.255.0.12:12:sr1b" "10.255.0.21:21:sr2a" "10.255.0.22:22:sr2b"; do
    IFS=':' read -r ip_addr sid_idx owner <<< "${pair}"
    if ! echo "${psid_out}" | grep -E -q "^${ip_addr}/32[[:space:]]+${sid_idx}[[:space:]]"; then
      missing+=("prefix-sid:${ip_addr}(idx=${sid_idx})")
    fi
    if [[ "${n}" != "${owner}" ]]; then
      if ! echo "${tt_out}" | grep -E -q "^${ip_addr}/32.*isis \(0\)"; then
        missing+=("sr-isis-tunnel:${ip_addr}")
      fi
    fi
  done
  if [[ "${#missing[@]}" -eq 0 ]]; then
    pass "${n}: SR-ISIS Prefix-SIDs (16011/16012/16021/16022) & remote SR-ISIS tunnels present"
  else
    fail "${n}: Missing SR-ISIS state: ${missing[*]}"
  fi
done

# ----------------------------------------------------------------------------
# 3. Overlay Control Plane: iBGP EVPN Full Mesh (AS 65000)
# ----------------------------------------------------------------------------
log_section "3. Overlay Control Plane: iBGP EVPN Full Mesh (AS 65000)"

for n in "${PE_NODES[@]}"; do
  bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
  est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
  if [[ "${est_cnt}" -ge 3 ]]; then
    pass "${n}: iBGP EVPN Established peers = ${est_cnt} (expected 3)"
  else
    fail "${n}: iBGP EVPN Established peers = ${est_cnt} (expected 3)"
  fi
done

# ----------------------------------------------------------------------------
# 4. Aggregation Switch (agg1) & Colocated Customer Routers (custA/custB-colo)
# ----------------------------------------------------------------------------
log_section "4. Aggregation Switch (agg1) & Colo Routers (custA-colo / custB-colo bond0)"

agg_e1="$(srl_cmd agg1 "info from state interface ethernet-1/1 oper-state" || true)"
agg_e2="$(srl_cmd agg1 "info from state interface ethernet-1/2 oper-state" || true)"
if echo "${agg_e1}" | grep -q "oper-state up" && echo "${agg_e2}" | grep -q "oper-state up"; then
  pass "agg1: Cust-A standalone trunks ethernet-1/1 (sr1a VLAN 111) & ethernet-1/2 (sr1b VLAN 112) UP"
else
  fail "agg1: Cust-A standalone trunks ethernet-1/1 or ethernet-1/2 NOT up"
fi

agg_lag="$(srl_cmd agg1 "info from state interface lag1 oper-state" || true)"
agg_m7="$(srl_cmd agg1 "info from state interface lag1 lag member ethernet-1/7" || true)"
agg_m8="$(srl_cmd agg1 "info from state interface lag1 lag member ethernet-1/8" || true)"
if echo "${agg_lag}" | grep -q "oper-state up" && \
   echo "${agg_m7}" | grep -q "partner-id 00:00:00:00:00:11" && \
   echo "${agg_m7}" | grep -q "synchronization IN_SYNC" && \
   echo "${agg_m8}" | grep -q "partner-id 00:00:00:00:00:11" && \
   echo "${agg_m8}" | grep -q "synchronization IN_SYNC"; then
  pass "agg1: Cust-B lag1 LACP UP with shared partner-id 00:00:00:00:00:11 IN_SYNC (e1-7 & e1-8)"
else
  fail "agg1: Cust-B lag1 LACP check failed (expected partner-id 00:00:00:00:00:11 IN_SYNC on e1-7 & e1-8)"
fi

for mvrf in mac-vrf-custA-u1 mac-vrf-custA-u2 mac-vrf-custB-s1 mac-vrf-custB-s2; do
  mv_out="$(srl_cmd agg1 "info from state network-instance ${mvrf} oper-state" || true)"
  if echo "${mv_out}" | grep -q "oper-state up"; then
    pass "agg1: ${mvrf} is oper-state up"
  else
    fail "agg1: ${mvrf} is NOT oper-state up"
  fi
done

for og in og-custA-u1 og-custA-u2; do
  og_out="$(srl_cmd agg1 "info from state system event-handler instance ${og} oper-state" || true)"
  if echo "${og_out}" | grep -q "oper-state up"; then
    pass "agg1: Event-handler oper-group ${og} is oper-state up"
  else
    fail "agg1: Event-handler oper-group ${og} is NOT oper-state up"
  fi
done

# custA-colo: single-homed eth1.11 UP, no bond0
ca_out="$(linux_cmd custA-colo "ip -br addr show eth1.11" || true)"
if echo "${ca_out}" | grep -q "10.10.1.1/30" && ! linux_cmd custA-colo "test -e /proc/net/bonding/bond0"; then
  pass "custA-colo: Single-homed dot1q trunk eth1.11 (10.10.1.1/30) UP with NO LAG/bond0"
else
  fail "custA-colo: Expected single-homed eth1.11 (10.10.1.1/30) without bond0"
fi

# custB-colo: 802.3ad LACP bond0 UP with 2 active ports negotiated to 00:00:00:00:00:22
cb_bond="$(linux_cmd custB-colo "cat /proc/net/bonding/bond0" || true)"
sys_mac_cnt="$(echo "${cb_bond}" | grep -ci "system mac address: 00:00:00:00:00:22" || true)"
if echo "${cb_bond}" | grep -q "IEEE 802.3ad" && \
   echo "${cb_bond}" | grep -q "Number of ports: 2" && \
   echo "${cb_bond}" | grep -qi "Partner Mac Address: 00:00:00:00:00:22" && \
   [[ "${sys_mac_cnt}" -ge 2 ]] && \
   linux_cmd custB-colo "ip -br addr show bond0.11" | grep -q "10.20.1.1/30" && \
   linux_cmd custB-colo "ip -br addr show bond0.12" | grep -q "10.20.2.1/30"; then
  pass "custB-colo: 802.3ad LACP bond0 UP (2 active ports, partner 00:00:00:00:00:22, bond0.11 & bond0.12)"
else
  fail "custB-colo: 802.3ad LACP bond0 check failed"
fi

# ----------------------------------------------------------------------------
# 5. 1-Sided vs. 2-Sided EVPN-VPWS ESIs, Type-1/Type-4 Routes & ECMP Aliasing
# ----------------------------------------------------------------------------
log_section "5. EVPN-VPWS ESIs (Virtual + LACP), Epipes & Bidirectional ECMP Aliasing"

for n in "${ACC_PE_NODES[@]}"; do
  es_a="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-ACC\"" || true)"
  if echo "${es_a}" | grep -q "Eth Seg Type[[:space:]]*:[[:space:]]*Virtual" && \
     echo "${es_a}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_a}" | grep -q "${ESI_CUSTA_ACC}" && \
     echo "${es_a}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: ESI-CUSTA-ACC (${ESI_CUSTA_ACC}) is Virtual, Oper Up & allActive"
  else
    fail "${n}: ESI-CUSTA-ACC check failed"
  fi

  lag_out="$(sros_cmd "${n}" "show lag 1" || true)"
  es_b="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-ACC\"" || true)"
  if echo "${lag_out}" | grep -E -q "^1[[:space:]]+up[[:space:]]+up" && \
     echo "${es_b}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_b}" | grep -q "${ESI_CUSTB_ACC}" && \
     echo "${es_b}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: lag-1 & ESI-CUSTB-ACC (${ESI_CUSTB_ACC}) are Oper Up & allActive"
  else
    fail "${n}: lag-1 / ESI-CUSTB-ACC check failed"
  fi

  svc_out="$(sros_cmd "${n}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^101[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^201[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^202[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up"; then
    pass "${n}: EVPN-VPWS Epipes 101, 201, 202 are Up/Up"
  else
    fail "${n}: Epipe 101, 201, or 202 not Up/Up"
  fi
done

for n in "${COLO_PE_NODES[@]}"; do
  lag_out="$(sros_cmd "${n}" "show lag 2" || true)"
  es_c="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  if echo "${lag_out}" | grep -E -q "^2[[:space:]]+up[[:space:]]+up" && \
     echo "${es_c}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_c}" | grep -q "${ESI_CUSTB_COLO}" && \
     echo "${es_c}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: lag-2 & ESI-CUSTB-COLO (${ESI_CUSTB_COLO}) are Oper Up & allActive"
  else
    fail "${n}: lag-2 / ESI-CUSTB-COLO check failed"
  fi
done

sr2a_svc="$(sros_cmd sr2a "show service service-using" || true)"
if echo "${sr2a_svc}" | grep -E -q "^101[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
   echo "${sr2a_svc}" | grep -E -q "^201[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
   echo "${sr2a_svc}" | grep -E -q "^202[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up"; then
  pass "sr2a: EVPN-VPWS Epipes 101 (Cust-A single-homed), 201 & 202 are Up/Up"
else
  fail "sr2a: Epipe 101, 201, or 202 not Up/Up"
fi

sr2b_svc="$(sros_cmd sr2b "show service service-using" || true)"
if echo "${sr2b_svc}" | grep -E -q "^201[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
   echo "${sr2b_svc}" | grep -E -q "^202[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
   ! echo "${sr2b_svc}" | grep -E -q "^101[[:space:]]+Epipe"; then
  pass "sr2b: EVPN-VPWS Epipes 201 & 202 Up/Up (and NO Epipe 101 -> Cust-A is single-homed on sr2a)"
else
  fail "sr2b: Epipe 201/202 or Cust-A single-homed absence check failed"
fi

# Verify EVPN Type-4 ES routes between each ESI PE pair
sr1a_es="$(sros_cmd sr1a "show router bgp routes evpn eth-seg" || true)"
sr2a_es="$(sros_cmd sr2a "show router bgp routes evpn eth-seg" || true)"
if echo "${sr1a_es}" | grep -q "${ESI_CUSTA_ACC} 10.255.0.12" && \
   echo "${sr1a_es}" | grep -q "${ESI_CUSTB_ACC} 10.255.0.12" && \
   echo "${sr2a_es}" | grep -q "${ESI_CUSTB_COLO} 10.255.0.22"; then
  pass "EVPN Type-4 ES routes exchanged on BOTH Access pair (sr1a<->sr1b) & Colo pair (sr2a<->sr2b)"
else
  fail "Missing expected EVPN Type-4 ES routes across Access or Colo PE pairs"
fi

# Verify 1-Sided Aliasing for Cust-A (sr2a -> sr1a & sr1b via ESI-CUSTA-ACC)
sr2a_a="$(sros_cmd sr2a "show service id 101 evpn-mpls esi ${ESI_CUSTA_ACC}" || true)"
if echo "${sr2a_a}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
   echo "${sr2a_a}" | grep -E -q "^10\.255\.0\.12[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
  pass "Cust-A (1-Sided ESI): sr2a Epipe 101 aliases ESI-CUSTA-ACC to BOTH sr1a & sr1b over SR-ISIS"
else
  fail "Cust-A (1-Sided ESI): sr2a Epipe 101 missing dual next-hop aliasing for ESI-CUSTA-ACC"
fi

# Verify 2-Sided End-to-End Aliasing for Cust-B (sr2a/sr2b -> sr1a/sr1b AND sr1a/sr1b -> sr2a/sr2b)
for svc_id in 201 202; do
  sr2_b="$(sros_cmd sr2a "show service id ${svc_id} evpn-mpls esi ${ESI_CUSTB_ACC}" || true)"
  sr1_b="$(sros_cmd sr1a "show service id ${svc_id} evpn-mpls esi ${ESI_CUSTB_COLO}" || true)"
  if echo "${sr2_b}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
     echo "${sr2_b}" | grep -E -q "^10\.255\.0\.12[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
     echo "${sr1_b}" | grep -E -q "^10\.255\.0\.21[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
     echo "${sr1_b}" | grep -E -q "^10\.255\.0\.22[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
    pass "Cust-B Epipe ${svc_id} (2-Sided ESI): bidirectional ECMP aliasing (sr1a/sr1b <-> sr2a/sr2b) over SR-ISIS"
  else
    fail "Cust-B Epipe ${svc_id} (2-Sided ESI): missing bidirectional SR-ISIS ECMP aliasing"
  fi
done

# ----------------------------------------------------------------------------
# 6. End-to-End Customer Loopback Reachability & Tenant Isolation
# ----------------------------------------------------------------------------
log_section "6. Customer Loopback Reachability & Strict Tenant Isolation"

if frr_ping_zero_loss ce-a1 "10.10.10.1" "10.10.11.1" && \
   frr_ping_zero_loss custA-colo "10.10.11.1" "10.10.10.1"; then
  pass "Customer A (Epipe 101): ce-a1 (10.10.11.1) <-> custA-colo (10.10.10.1) = 0% loss"
else
  fail "Customer A (Epipe 101): loopback-to-loopback ping failed"
fi

if frr_ping_zero_loss ce-b1 "10.20.10.1" "10.20.11.1" && \
   frr_ping_zero_loss custB-colo "10.20.11.1" "10.20.10.1"; then
  pass "Customer B Site 1 (Epipe 201): ce-b1 (10.20.11.1) <-> custB-colo (10.20.10.1) = 0% loss"
else
  fail "Customer B Site 1 (Epipe 201): loopback-to-loopback ping failed"
fi

if frr_ping_zero_loss ce-b2 "10.20.10.1" "10.20.12.1" && \
   frr_ping_zero_loss custB-colo "10.20.12.1" "10.20.10.1"; then
  pass "Customer B Site 2 (Epipe 202): ce-b2 (10.20.12.1) <-> custB-colo (10.20.10.1) = 0% loss"
else
  fail "Customer B Site 2 (Epipe 202): loopback-to-loopback ping failed"
fi

if frr_ping_zero_loss ce-b1 "10.20.12.1" "10.20.11.1" && \
   frr_ping_zero_loss ce-b2 "10.20.11.1" "10.20.12.1"; then
  pass "Customer B Hub-and-Spoke: ce-b1 (10.20.11.1) <-> ce-b2 (10.20.12.1) via custB-colo = 0% loss"
else
  fail "Customer B Hub-and-Spoke: ce-b1 <-> ce-b2 ping via custB-colo failed"
fi

if frr_ping_fails ce-a1 "10.20.10.1" "10.10.11.1" && \
   frr_ping_fails ce-a1 "10.20.11.1" "10.10.11.1" && \
   frr_ping_fails ce-b1 "10.10.10.1" "10.20.11.1" && \
   frr_ping_fails ce-b1 "10.10.11.1" "10.20.11.1"; then
  pass "Strict L2 VPWS isolation verified: Customer A cannot reach Customer B (and vice versa)"
else
  fail "Cross-customer isolation check failed!"
fi

# ----------------------------------------------------------------------------
# 7. Optional Modeled Failover Tests (--failover)
# ----------------------------------------------------------------------------
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  # ---- Test 7A: Access Side Failover (sr1a:1/1/c4/1 & 1/1/c5/1 shut) ----
  log_section "7A. Failover Test A: Access Side (sr1a:1/1/c4/1 & 1/1/c5/1 shut)"

  info "Shutting sr1a access ports 1/1/c4/1 (Cust-A vES) and 1/1/c5/1 (Cust-B lag-1)..."
  info "(Also disabling agg1:e1-1 & ixr-a1:1/1/c1/1 to model L1 carrier loss across virtual veths.)"
  sros_cfg sr1a "port 1/1/c4/1 admin-state disable
port 1/1/c5/1 admin-state disable" >/dev/null
  srl_cfg agg1 "set / interface ethernet-1/1 admin-state disable"
  sros_cfg ixr-a1 "port 1/1/c1/1 admin-state disable" >/dev/null
  sleep 5

  sr1a_es_a="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-ACC\"" || true)"
  sr1a_es_b="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-ACC\"" || true)"
  if echo "${sr1a_es_a}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down" && \
     echo "${sr1a_es_b}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down"; then
    pass "Test A: sr1a ESI-CUSTA-ACC & ESI-CUSTB-ACC both transitioned Oper State -> Down"
  else
    fail "Test A: sr1a ESI-CUSTA-ACC or ESI-CUSTB-ACC did not go Down"
  fi

  sr2a_ad_a="$(sros_cmd sr2a "show router bgp routes evpn auto-disc" || true)"
  if ! echo "${sr2a_ad_a}" | grep -q "${ESI_CUSTA_ACC} 10.255.0.11" && \
     echo "${sr2a_ad_a}" | grep -q "${ESI_CUSTA_ACC} 10.255.0.12" && \
     ! echo "${sr2a_ad_a}" | grep -q "${ESI_CUSTB_ACC} 10.255.0.11" && \
     echo "${sr2a_ad_a}" | grep -q "${ESI_CUSTB_ACC} 10.255.0.12"; then
    pass "Test A: sr1a withdrew Type-1 AD routes for BOTH access ESIs; sr2a retains sr1b (10.255.0.12)"
  else
    fail "Test A: sr2a EVPN Type-1 AD table did not cleanly withdraw sr1a while retaining sr1b"
  fi

  agg_e3_a="$(srl_cmd agg1 "info from state interface ethernet-1/3 oper-state" || true)"
  ixra_lag_a="$(sros_cmd ixr-a1 "show lag 1 detail" || true)"
  if echo "${agg_e3_a}" | grep -q "oper-state down" && \
     echo "${ixra_lag_a}" | grep -E -q "Ports Up[[:space:]]*:[[:space:]]*1" && \
     echo "${ixra_lag_a}" | grep -E -q "1/1/c1/1[[:space:]]+down" && \
     echo "${ixra_lag_a}" | grep -E -q "1/1/c2/1[[:space:]]+up[[:space:]]+active[[:space:]]+up"; then
    pass "Test A: agg1 og-custA-u1 set e1-3 down & ixr-a1 static lag-1 shifted cleanly to uplink 2 (1/1/c2/1)"
  else
    fail "Test A: agg1 og-custA-u1 or ixr-a1 static lag-1 failover check failed"
  fi

  # Live tcpdump proof on agg1:e1-2 (VLAN 112 -> sr1b) during Cust-A ping
  cap_a="$(mktemp)"
  docker exec "$(cname agg1-netns)" sh -c "timeout 8 tcpdump -n -e -i e1-2 'vlan 112 and icmp' -c 4 2>&1" > "${cap_a}" &
  td_a_pid=$!
  sleep 1

  if frr_ping_zero_loss ce-a1 "10.10.10.1" "10.10.11.1" && \
     frr_ping_zero_loss custA-colo "10.10.11.1" "10.10.10.1" && \
     frr_ping_zero_loss ce-b1 "10.20.10.1" "10.20.11.1" && \
     frr_ping_zero_loss ce-b2 "10.20.10.1" "10.20.12.1" && \
     frr_ping_zero_loss ce-b1 "10.20.12.1" "10.20.11.1"; then
    pass "Test A: BOTH Customer A (vES VLAN 112) & Customer B (lag1) = 0% loss via surviving Access PE sr1b"
  else
    fail "Test A: Customer A or Customer B experienced packet loss during sr1a access failure"
  fi

  wait "${td_a_pid}" 2>/dev/null || true
  if grep -q "vlan 112" "${cap_a}" && grep -q "10.10.11.1 > 10.10.10.1" "${cap_a}"; then
    pass "Test A: tcpdump on agg1:e1-2 proves Cust-A traffic shifted to sr1b over VLAN 112"
  else
    fail "Test A: tcpdump on agg1:e1-2 did not capture expected VLAN 112 ICMP traffic to sr1b"
  fi
  rm -f "${cap_a}"

  info "Restoring sr1a access ports 1/1/c4/1 & 1/1/c5/1, agg1:e1-1, and ixr-a1:1/1/c1/1..."
  sros_cfg sr1a "port 1/1/c4/1 admin-state enable
port 1/1/c5/1 admin-state enable" >/dev/null
  srl_cfg agg1 "set / interface ethernet-1/1 admin-state enable"
  sros_cfg ixr-a1 "port 1/1/c1/1 admin-state enable" >/dev/null
  for _ in $(seq 1 35); do
    rec_a1="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-ACC\"" || true)"
    rec_a2="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-ACC\"" || true)"
    rec_e3="$(srl_cmd agg1 "info from state interface ethernet-1/3 oper-state" || true)"
    rec_ix="$(sros_cmd ixr-a1 "show lag 1 detail" || true)"
    rec_ad="$(sros_cmd sr2a "show router bgp routes evpn auto-disc" || true)"
    if echo "${rec_a1}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${rec_a2}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${rec_e3}" | grep -q "oper-state up" && \
       echo "${rec_ix}" | grep -E -q "Ports Up[[:space:]]*:[[:space:]]*2" && \
       echo "${rec_ad}" | grep -q "${ESI_CUSTA_ACC} 10.255.0.11" && \
       echo "${rec_ad}" | grep -q "${ESI_CUSTB_ACC} 10.255.0.11"; then
      break
    fi
    sleep 1
  done
  sleep 3

  rec_a1="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-ACC\"" || true)"
  rec_a2="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-ACC\"" || true)"
  rec_e3="$(srl_cmd agg1 "info from state interface ethernet-1/3 oper-state" || true)"
  rec_ix="$(sros_cmd ixr-a1 "show lag 1 detail" || true)"
  if echo "${rec_a1}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${rec_a2}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${rec_e3}" | grep -q "oper-state up" && \
     echo "${rec_ix}" | grep -E -q "Ports Up[[:space:]]*:[[:space:]]*2" && \
     frr_ping_zero_loss ce-a1 "10.10.10.1" "10.10.11.1" && \
     frr_ping_zero_loss ce-b1 "10.20.12.1" "10.20.11.1"; then
    pass "Test A Recovery OK: sr1a ESIs Up, agg1 e1-3 Up, ixr-a1 lag-1 (2/2) & agg1 lag1 restored, 0% loss"
  else
    fail "Test A Recovery FAILED after restoring sr1a access ports"
  fi

  # ---- Test 7B: Headend/Colo Side Failover (sr2a:1/1/c5/1 shut for Cust-B) ----
  log_section "7B. Failover Test B: Headend/Colo Side (sr2a:1/1/c5/1 shut -> Cust-B bond0 -> sr2b)"

  info "Shutting sr2a colo LAG member port 1/1/c5/1 (ESI-CUSTB-COLO)..."
  info "(Note: Customer A on sr2a:1/1/c4/1 is single-homed by design and stays untouched in this test.)"
  sros_cfg sr2a "port 1/1/c5/1 admin-state disable" >/dev/null
  # On virtual veths LACP rate=fast takes ~6-8s (Expired+Defaulted) to drop the stopped peer
  for _ in $(seq 1 15); do
    cb_poll="$(linux_cmd custB-colo "cat /proc/net/bonding/bond0" || true)"
    if echo "${cb_poll}" | grep -q "Number of ports: 1"; then
      break
    fi
    sleep 1
  done
  sleep 2

  sr2a_es_c="$(sros_cmd sr2a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  if echo "${sr2a_es_c}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down"; then
    pass "Test B: sr2a ESI-CUSTB-COLO transitioned Oper State -> Down"
  else
    fail "Test B: sr2a ESI-CUSTB-COLO did not go Down after shutting 1/1/c5/1"
  fi

  sr1a_ad_b="$(sros_cmd sr1a "show router bgp routes evpn auto-disc" || true)"
  if ! echo "${sr1a_ad_b}" | grep -q "${ESI_CUSTB_COLO} 10.255.0.21" && \
     echo "${sr1a_ad_b}" | grep -q "${ESI_CUSTB_COLO} 10.255.0.22"; then
    pass "Test B: sr2a withdrew Type-1 AD routes for ESI-CUSTB-COLO; sr1a/sr1b retain sr2b (10.255.0.22)"
  else
    fail "Test B: sr1a EVPN Type-1 AD table did not cleanly withdraw sr2a while retaining sr2b"
  fi

  cb_bond_b="$(linux_cmd custB-colo "cat /proc/net/bonding/bond0" || true)"
  if echo "${cb_bond_b}" | grep -q "Number of ports: 1" && \
     echo "${cb_bond_b}" | grep -qi "Partner Mac Address: 00:00:00:00:00:22" && \
     echo "${cb_bond_b}" | grep -A 3 "Slave Interface: eth2" | grep -q "MII Status: up"; then
    pass "Test B: custB-colo 802.3ad bond0 failed over cleanly (Number of ports: 1, eth2 active -> sr2b)"
  else
    fail "Test B: custB-colo bond0 did not cleanly shift to eth2 (sr2b)"
  fi

  if frr_ping_zero_loss ce-b1 "10.20.10.1" "10.20.11.1" && \
     frr_ping_zero_loss ce-b2 "10.20.10.1" "10.20.12.1" && \
     frr_ping_zero_loss ce-b1 "10.20.12.1" "10.20.11.1" && \
     frr_ping_zero_loss custB-colo "10.20.11.1" "10.20.10.1" && \
     frr_ping_zero_loss custB-colo "10.20.12.1" "10.20.10.1"; then
    pass "Test B: Customer B (2-Sided ESI) = 0% loss for BOTH ce-b1 & ce-b2 via surviving Colo PE sr2b"
  else
    fail "Test B: Customer B experienced packet loss during sr2a colo port failure"
  fi

  if frr_ping_zero_loss ce-a1 "10.10.10.1" "10.10.11.1"; then
    pass "Test B: Customer A (single-homed on sr2a:1/1/c4/1) unaffected during Cust-B colo port shut"
  else
    fail "Test B: Customer A unexpectedly impacted during Cust-B colo port shut"
  fi

  info "Restoring sr2a colo LAG member port 1/1/c5/1..."
  sros_cfg sr2a "port 1/1/c5/1 admin-state enable" >/dev/null
  for _ in $(seq 1 40); do
    rec_es="$(sros_cmd sr2a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
    rec_ad="$(sros_cmd sr1a "show router bgp routes evpn auto-disc" || true)"
    rec_bd="$(linux_cmd custB-colo "cat /proc/net/bonding/bond0" || true)"
    if echo "${rec_es}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       echo "${rec_ad}" | grep -q "${ESI_CUSTB_COLO} 10.255.0.21" && \
       echo "${rec_bd}" | grep -q "Number of ports: 2"; then
      break
    fi
    sleep 1
  done
  sleep 3

  rec_es="$(sros_cmd sr2a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  rec_ad="$(sros_cmd sr1a "show router bgp routes evpn auto-disc" || true)"
  rec_bd="$(linux_cmd custB-colo "cat /proc/net/bonding/bond0" || true)"
  if echo "${rec_es}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${rec_ad}" | grep -q "${ESI_CUSTB_COLO} 10.255.0.21" && \
     echo "${rec_bd}" | grep -q "Number of ports: 2" && \
     frr_ping_zero_loss ce-b1 "10.20.12.1" "10.20.11.1"; then
    pass "Test B Recovery OK: sr2a ESI-CUSTB-COLO Up, custB-colo bond0 (2/2) & dual-PE aliasing restored, 0% loss"
  else
    fail "Test B Recovery FAILED after restoring sr2a:1/1/c5/1"
  fi
fi

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
echo -e "\n${BLUE}========================================================================${NC}"
echo -e "  Verification Summary: ${GREEN}${PASS} PASSED${NC}, ${RED}${FAIL} FAILED${NC}"
echo -e "${BLUE}========================================================================${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  exit 1
fi
exit 0
