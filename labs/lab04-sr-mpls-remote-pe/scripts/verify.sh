#!/usr/bin/env bash
# End-to-end verification suite for Lab 4:
#   Extending IS-IS + SR-ISIS + RFC 8214 EVPN-VPWS to Remote 7250 IXR-e2n Access PEs
#   2x 7750 SR-1 Headend ESI Pair & RRs + 4x 7250 IXR-e2n Remote PEs + Dual-Homed Colo LACP
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab04-sr-mpls-remote-pe.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab04-sr-mpls-remote-pe")"
LAB_NAME="${LAB_NAME:-lab04-sr-mpls-remote-pe}"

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

HEADEND_NODES=(sr1a sr1b)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
SP_ROUTERS=(sr1a sr1b ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
ALL_NODES=(sr1a sr1b agg1 ixr-a1 ixr-a2 ixr-b1 ixr-b2 custA-colo custB-colo ce-a1 ce-a2 ce-b1 ce-b2)

ESI_CUSTA="01:00:00:00:00:01:00:00:01:00"
ESI_CUSTB="01:00:00:00:00:02:00:00:02:00"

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

frr_ping_zero_loss() {
  local node="$1"
  local src="$2"
  local dst="$3"
  local out
  out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 -I "${src}" "${dst}" 2>&1 || true)"
  echo "${out}" | grep -q "3 packets transmitted, 3 packets received, 0% packet loss"
}

frr_ping_fails() {
  local node="$1"
  local src="$2"
  local dst="$3"
  local out
  out="$(docker exec "$(cname "${node}")" ping -c 2 -W 1 -I "${src}" "${dst}" 2>&1 || true)"
  echo "${out}" | grep -q "0 packets received, 100% packet loss"
}

# ----------------------------------------------------------------------------
# 1. Container Health & SR OS Hardware / MDA / IMM Checks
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
  out="$(sros_cmd "${n}" "show mda" || true)"
  if echo "${out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: 7750 SR-1 MDA 1/1 me12-100gb-qsfp28 is provisioned and up"
  else
    fail "${n}: 7750 SR-1 MDA 1/1 me12-100gb-qsfp28 not up"
  fi
done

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

# ----------------------------------------------------------------------------
# 2. SP Aggregation Switch (agg1): MTU 9212 & 4x Per-Site Underlay MAC-VRFs
# ----------------------------------------------------------------------------
log_section "2. SP Aggregation Switch (agg1): MTU 9212 & Per-Site Underlay MAC-VRFs"

mtu_fail=()
for p in ethernet-1/1 ethernet-1/2 ethernet-1/3 ethernet-1/4 ethernet-1/5 ethernet-1/6; do
  p_state="$(srl_cmd agg1 "info from state interface ${p} oper-state" || true)"
  p_mtu="$(srl_cmd agg1 "info from state interface ${p} mtu" || true)"
  if ! echo "${p_state}" | grep -q "oper-state up" || ! echo "${p_mtu}" | grep -q "mtu 9212"; then
    mtu_fail+=("${p}")
  fi
done
if [[ "${#mtu_fail[@]}" -eq 0 ]]; then
  pass "agg1: all 6 underlay transport ports (e1-1..e1-6) are oper-state up with mtu 9212"
else
  fail "agg1: port state or mtu 9212 check failed on: ${mtu_fail[*]}"
fi

for mvrf in mac-vrf-underlay-ixr-a1 mac-vrf-underlay-ixr-a2 mac-vrf-underlay-ixr-b1 mac-vrf-underlay-ixr-b2; do
  mv_out="$(srl_cmd agg1 "info from state network-instance ${mvrf} oper-state" || true)"
  if echo "${mv_out}" | grep -q "oper-state up"; then
    pass "agg1: ${mvrf} is oper-state up"
  else
    fail "agg1: ${mvrf} is NOT oper-state up"
  fi
done

# ----------------------------------------------------------------------------
# 3. End-to-End Underlay: IS-IS L2 + SR-ISIS SIDs (16011/12/31/32/41/42) on ALL 6 SP Routers
# ----------------------------------------------------------------------------
log_section "3. End-to-End Underlay: IS-IS L2 & SR-ISIS SIDs on ALL 6 SP Routers"

ALL_SIDS=(
  "10.255.0.11:11:sr1a"
  "10.255.0.12:12:sr1b"
  "10.255.0.31:31:ixr-a1"
  "10.255.0.32:32:ixr-a2"
  "10.255.0.41:41:ixr-b1"
  "10.255.0.42:42:ixr-b2"
)

for n in "${SP_ROUTERS[@]}"; do
  expected_adj=1
  if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
    expected_adj=3
  fi

  isis_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
  up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
  if [[ "${up_cnt}" -ge "${expected_adj}" ]]; then
    pass "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj})"
  else
    fail "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj})"
  fi

  psid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
  tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol isis" || true)"
  missing=()
  for pair in "${ALL_SIDS[@]}"; do
    IFS=':' read -r ip_addr sid_idx owner <<< "${pair}"
    if ! echo "${psid_out}" | grep -E -q "^${ip_addr}/32[[:space:]]+${sid_idx}[[:space:]]"; then
      missing+=("sid:${ip_addr}(${sid_idx})")
    fi
    if [[ "${n}" != "${owner}" ]]; then
      if ! echo "${tt_out}" | grep -E -q "^${ip_addr}/32.*isis \(0\)"; then
        missing+=("tunnel:${ip_addr}")
      fi
    fi
  done
  if [[ "${#missing[@]}" -eq 0 ]]; then
    pass "${n}: all 6 SR-ISIS Prefix-SIDs (16011/12/31/32/41/42) & 5 remote SR-ISIS tunnels present"
  else
    fail "${n}: Missing SR-ISIS state: ${missing[*]}"
  fi
done

# ----------------------------------------------------------------------------
# 4. Overlay Control Plane: iBGP EVPN Route Reflection (AS 65000)
# ----------------------------------------------------------------------------
log_section "4. Overlay Control Plane: iBGP EVPN Route Reflection (AS 65000)"

for n in "${SP_ROUTERS[@]}"; do
  expected_bgp=2
  if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
    expected_bgp=5
  fi
  bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
  est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
  if [[ "${est_cnt}" -ge "${expected_bgp}" ]]; then
    pass "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp})"
  else
    fail "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp})"
  fi
done

# ----------------------------------------------------------------------------
# 5. Headend Colocated LACP All-Active ESIs, CORE-EVPN & Colo bond0 LACP
# ----------------------------------------------------------------------------
log_section "5. Headend ESIs (ESI-CUSTA-COLO & ESI-CUSTB-COLO), CORE-EVPN & Colo bond0"

for n in "${HEADEND_NODES[@]}"; do
  lag1_out="$(sros_cmd "${n}" "show lag 1" || true)"
  lag2_out="$(sros_cmd "${n}" "show lag 2" || true)"
  if echo "${lag1_out}" | grep -E -q "^1[[:space:]]+up[[:space:]]+up" && \
     echo "${lag2_out}" | grep -E -q "^2[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: lag-1 (Cust-A) & lag-2 (Cust-B) are Admin Up / Oper Up"
  else
    fail "${n}: lag-1 or lag-2 not Up/Up"
  fi

  es_a="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-COLO\"" || true)"
  es_b="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  if echo "${es_a}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_a}" | grep -q "${ESI_CUSTA}" && \
     echo "${es_a}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: ESI-CUSTA-COLO (${ESI_CUSTA}) is Oper Up & allActive"
  else
    fail "${n}: ESI-CUSTA-COLO check failed (expected Up & allActive)"
  fi

  if echo "${es_b}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${es_b}" | grep -q "${ESI_CUSTB}" && \
     echo "${es_b}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: ESI-CUSTB-COLO (${ESI_CUSTB}) is Oper Up & allActive"
  else
    fail "${n}: ESI-CUSTB-COLO check failed (expected Up & allActive)"
  fi

  og_out="$(sros_cmd "${n}" "show service oper-group \"CORE-EVPN\"" || true)"
  if echo "${og_out}" | grep -qiE "Oper Status[[:space:]]*:[[:space:]]*up"; then
    pass "${n}: oper-group CORE-EVPN is up (monitoring core ports 1/1/c1/1 & 1/1/c2/1)"
  else
    fail "${n}: oper-group CORE-EVPN is not up"
  fi
done

sr1a_es="$(sros_cmd sr1a "show router bgp routes evpn eth-seg" || true)"
sr1b_es="$(sros_cmd sr1b "show router bgp routes evpn eth-seg" || true)"
if echo "${sr1a_es}" | grep -q "${ESI_CUSTA} 10.255.0.12" && \
   echo "${sr1a_es}" | grep -q "${ESI_CUSTB} 10.255.0.12" && \
   echo "${sr1b_es}" | grep -q "${ESI_CUSTA} 10.255.0.11" && \
   echo "${sr1b_es}" | grep -q "${ESI_CUSTB} 10.255.0.11"; then
  pass "Headend ESI pair: EVPN Type-4 ES routes exchanged for BOTH ESI-CUSTA-COLO & ESI-CUSTB-COLO"
else
  fail "Headend ESI pair: Missing EVPN Type-4 ES routes between sr1a & sr1b"
fi

for pair in "custA-colo:00:00:00:00:00:11" "custB-colo:00:00:00:00:00:22"; do
  IFS=':' read -r cnode p1 p2 p3 p4 p5 p6 <<< "${pair}"
  partner_mac="${p1}:${p2}:${p3}:${p4}:${p5}:${p6}"
  bond_out="$(docker exec "$(cname "${cnode}")" cat /proc/net/bonding/bond0 2>/dev/null || true)"
  if echo "${bond_out}" | grep -q "MII Status: up" && \
     echo "${bond_out}" | grep -q "Number of ports: 2" && \
     echo "${bond_out}" | grep -qi "Partner Mac Address: ${partner_mac}"; then
    pass "${cnode}: 802.3ad LACP bond0 UP with 2 active ports (Partner ${partner_mac} = sr1a + sr1b)"
  else
    fail "${cnode}: bond0 LACP check failed (expected 2 active ports, partner ${partner_mac})"
  fi
done

# ----------------------------------------------------------------------------
# 6. RFC 8214 EVPN-VPWS Services & Dual-PE ECMP Aliasing on ALL 4 Remote IXR-e2n PEs
# ----------------------------------------------------------------------------
log_section "6. RFC 8214 EVPN-VPWS Services & Dual-PE ECMP Aliasing on Remote IXR-e2n PEs"

for n in "${HEADEND_NODES[@]}"; do
  svc_out="$(sros_cmd "${n}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^101[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^102[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^201[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^202[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up"; then
    pass "${n}: all 4 EVPN-VPWS Epipes (101, 102, 201, 202) are Up/Up"
  else
    fail "${n}: one or more EVPN-VPWS Epipes (101/102/201/202) not Up/Up"
  fi
done

IXR_SVCS=(
  "ixr-a1:101:${ESI_CUSTA}"
  "ixr-a2:102:${ESI_CUSTA}"
  "ixr-b1:201:${ESI_CUSTB}"
  "ixr-b2:202:${ESI_CUSTB}"
)

for entry in "${IXR_SVCS[@]}"; do
  IFS=':' read -r ixr_node svc_id e1 e2 e3 e4 e5 e6 e7 e8 e9 e10 <<< "${entry}"
  esi_val="${e1}:${e2}:${e3}:${e4}:${e5}:${e6}:${e7}:${e8}:${e9}:${e10}"

  svc_out="$(sros_cmd "${ixr_node}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^${svc_id}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up"; then
    pass "${ixr_node}: Epipe ${svc_id} is Admin Up / Oper Up"
  else
    fail "${ixr_node}: Epipe ${svc_id} is NOT Up/Up"
  fi

  evpn_out="$(sros_cmd "${ixr_node}" "show service id ${svc_id} evpn-mpls esi ${esi_val}" || true)"
  if echo "${evpn_out}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
     echo "${evpn_out}" | grep -E -q "^10\.255\.0\.12[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
    pass "${ixr_node}: Epipe ${svc_id} shows BOTH sr1a (10.255.0.11) & sr1b (10.255.0.12) ECMP aliasing over SR-ISIS (isis:)"
  else
    fail "${ixr_node}: Epipe ${svc_id} missing dual-PE SR-ISIS (isis:) ECMP aliasing for ${esi_val}"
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
  pass "Strict multi-tenant EVPN-VPWS isolation verified: Cust-A cannot reach Cust-B (and vice versa)"
else
  fail "Cross-customer isolation check failed!"
fi

# ----------------------------------------------------------------------------
# 8. Optional Headend Colo ESI Failover Test (--failover)
#    Shut sr1a colo ports 1/1/c3/1 (Cust-A) & 1/1/c4/1 (Cust-B) -> EVPN Type-1
#    withdrawal -> all 4 remote IXR-e2n PEs shift seamlessly to sr1b at 0% loss
#    (ixr-a1 & ixr-b1 transit sr1a as SR-MPLS LSR -> sr1b!), then recover!
# ----------------------------------------------------------------------------
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  log_section "8. Failover Test: Shut sr1a Colo ESI Ports (1/1/c3/1 & 1/1/c4/1)"

  info "Shutting sr1a colo ports 1/1/c3/1 (ESI-CUSTA-COLO) and 1/1/c4/1 (ESI-CUSTB-COLO)..."
  sros_cfg sr1a "port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable" >/dev/null
  sleep 5

  sr1a_esa="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-COLO\"" || true)"
  sr1a_esb="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  if echo "${sr1a_esa}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down" && \
     echo "${sr1a_esb}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Down"; then
    pass "Failover: sr1a ESI-CUSTA-COLO & ESI-CUSTB-COLO transitioned Oper State -> Down"
  else
    fail "Failover: sr1a ESIs did not transition to Down after shutting 1/1/c3/1 & 1/1/c4/1"
  fi

  for cnode in "${COLO_NODES[@]}"; do
    bond_f="$(docker exec "$(cname "${cnode}")" cat /proc/net/bonding/bond0 2>/dev/null || true)"
    if echo "${bond_f}" | grep -q "MII Status: up" && \
       echo "${bond_f}" | grep -q "Number of ports: 1"; then
      pass "Failover: ${cnode} bond0 stayed UP on surviving LACP link eth2 -> sr1b (1 active port)"
    else
      fail "Failover: ${cnode} bond0 did not cleanly converge to 1 active port on sr1b"
    fi
  done

  for entry in "${IXR_SVCS[@]}"; do
    IFS=':' read -r ixr_node svc_id e1 e2 e3 e4 e5 e6 e7 e8 e9 e10 <<< "${entry}"
    esi_val="${e1}:${e2}:${e3}:${e4}:${e5}:${e6}:${e7}:${e8}:${e9}:${e10}"

    ad_f="$(sros_cmd "${ixr_node}" "show router bgp routes evpn auto-disc" || true)"
    evpn_f="$(sros_cmd "${ixr_node}" "show service id ${svc_id} evpn-mpls esi ${esi_val}" || true)"
    if ! echo "${ad_f}" | grep -q "${esi_val} 10.255.0.11" && \
       echo "${ad_f}" | grep -q "${esi_val} 10.255.0.12" && \
       ! echo "${evpn_f}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
       echo "${evpn_f}" | grep -E -q "^10\.255\.0\.12[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
      pass "Failover: ${ixr_node} (Epipe ${svc_id}) withdrew sr1a via EVPN Type-1 and shifted 100% to sr1b (10.255.0.12)"
    else
      fail "Failover: ${ixr_node} (Epipe ${svc_id}) did not cleanly withdraw sr1a while retaining sr1b"
    fi
  done

  if frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.10.1" && \
     frr_ping_zero_loss ce-a2 "10.10.12.1" "10.10.10.1" && \
     frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.12.1" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b2 "10.20.12.1" "10.20.10.1" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.12.1"; then
    pass "Failover Data Plane: ALL Cust-A & Cust-B loopback paths = 0% loss via sr1b (incl. ixr-a1/b1 transiting sr1a -> sr1b via SID 16012)"
  else
    fail "Failover Data Plane: packet loss detected during sr1a colo ESI outage"
  fi

  info "Restoring sr1a colo ports 1/1/c3/1 and 1/1/c4/1..."
  sros_cfg sr1a "port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable" >/dev/null

  for _ in $(seq 1 30); do
    if sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-COLO\"" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
       sros_cmd ixr-a1 "show service id 101 evpn-mpls esi ${ESI_CUSTA}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" && \
       sros_cmd ixr-b2 "show service id 202 evpn-mpls esi ${ESI_CUSTB}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
      break
    fi
    sleep 1
  done
  sleep 2

  rec_ok=1
  for entry in "${IXR_SVCS[@]}"; do
    IFS=':' read -r ixr_node svc_id e1 e2 e3 e4 e5 e6 e7 e8 e9 e10 <<< "${entry}"
    esi_val="${e1}:${e2}:${e3}:${e4}:${e5}:${e6}:${e7}:${e8}:${e9}:${e10}"
    evpn_r="$(sros_cmd "${ixr_node}" "show service id ${svc_id} evpn-mpls esi ${esi_val}" || true)"
    if ! echo "${evpn_r}" | grep -E -q "^10\.255\.0\.11[[:space:]].*isis:[0-9]+[[:space:]]+Up" || \
       ! echo "${evpn_r}" | grep -E -q "^10\.255\.0\.12[[:space:]].*isis:[0-9]+[[:space:]]+Up"; then
      rec_ok=0
    fi
  done

  if [[ "${rec_ok}" -eq 1 ]] && \
     docker exec "$(cname custA-colo)" cat /proc/net/bonding/bond0 | grep -q "Number of ports: 2" && \
     docker exec "$(cname custB-colo)" cat /proc/net/bonding/bond0 | grep -q "Number of ports: 2" && \
     frr_ping_zero_loss ce-a1 "10.10.11.1" "10.10.12.1" && \
     frr_ping_zero_loss ce-b1 "10.20.11.1" "10.20.12.1"; then
    pass "Recovery OK: sr1a ESIs Up, colo bond0 2/2 LACP ports Up, all 4 IXR-e2n PEs restored dual-PE ECMP aliasing, 0% loss"
  else
    fail "Recovery FAILED after restoring sr1a colo ports 1/1/c3/1 & 1/1/c4/1"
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
