#!/usr/bin/env bash
# End-to-end verification suite for Lab 6:
#   EVPN-IRB & Multi-Tenant Customer VPRNs (VPRN-100 & VPRN-200)
#   13 nodes: 2x 7750 SR-1 + 1x SR Linux + 4x 7250 IXR-e2n + 6x FRR Customer
#
# Usage:
#   ./labs/lab06-evpn-irb-vprn/scripts/verify.sh             Full completion verification (Cust-A + Cust-B L3 VPRNs)
#   ./labs/lab06-evpn-irb-vprn/scripts/verify.sh --baseline  Baseline check (Cust-A VPRN-100 working, Cust-B L2-only)
#   ./labs/lab06-evpn-irb-vprn/scripts/verify.sh --failover  Full verification + sr1a Anycast IRB PE failover & recovery
set -euo pipefail

MODE="full"
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    --failover)
      MODE="failover"
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline | --failover]"
      echo "  (default)    Full completion check: Cust-A & Cust-B EVPN-IRB, VPN-IPv4, EvL[I] & isolation"
      echo "  --baseline   Baseline check: Cust-A VPRN-100 working, Cust-B VPLS-200 L2-only (no VPRN-200)"
      echo "  --failover   Full check + live sr1a VPRN-200 Anycast IRB failover & automatic recovery"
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
TOPO_FILE="${LAB_DIR}/lab06-evpn-irb-vprn.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab06-evpn-irb-vprn")"
LAB_NAME="${LAB_NAME:-lab06-evpn-irb-vprn}"

PASS=0
FAIL=0
FAILOVER_SHUT=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

HEADEND_NODES=(sr1a sr1b)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
SP_NODES=(sr1a sr1b ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
ALL_NODES=(sr1a sr1b agg1 ixr-a1 ixr-a2 ixr-b1 ixr-b2 custA-colo custB-colo ce-a1 ce-a2 ce-b1 ce-b2)

ESI_A="01:00:00:00:00:01:00:00:01:00"
ESI_B="01:00:00:00:00:02:00:00:02:00"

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

linux_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sh -c "${cmd}" 2>/dev/null
}

frr_ping_ok() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    linux_cmd "${node}" "ping -c 1 -W 2 -I ${src} ${dst} >/dev/null 2>&1 || true"
    out="$(linux_cmd "${node}" "ping -c 3 -W 2 -I ${src} ${dst}" || true)"
  else
    linux_cmd "${node}" "ping -c 1 -W 2 ${dst} >/dev/null 2>&1 || true"
    out="$(linux_cmd "${node}" "ping -c 3 -W 2 ${dst}" || true)"
  fi
  echo "${out}" | grep -E -q "3 packets transmitted, 3 (packets )?received, 0(\.0+)?% packet loss"
}

frr_ping_fails() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local out
  if [[ -n "${src}" ]]; then
    out="$(linux_cmd "${node}" "ping -c 2 -W 1 -I ${src} ${dst} 2>&1" || true)"
  else
    out="$(linux_cmd "${node}" "ping -c 2 -W 1 ${dst} 2>&1" || true)"
  fi
  ! echo "${out}" | grep -qE "[1-9][0-9]* (packets )?received"
}

bond_active_ports() {
  local node="$1"
  linux_cmd "${node}" "awk '/Number of ports:/ {print \$4; exit}' /proc/net/bonding/bond0" || echo "0"
}

cleanup_failover() {
  if [[ "${FAILOVER_SHUT}" -eq 1 ]]; then
    info "Cleanup trap: restoring sr1a Customer B services (port 1/1/c4/1, VPLS-200, bgp-evpn, VPRN-200)..."
    sros_cfg sr1a 'port 1/1/c4/1 admin-state enable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" admin-state enable
service vprn "VPRN-200" admin-state enable' >/dev/null 2>&1 || true
    FAILOVER_SHUT=0
  fi
}
trap cleanup_failover EXIT

info "Running Lab 6 verification in mode: ${MODE}"

for dep in docker sshpass ssh; do
  if ! command -v "${dep}" >/dev/null 2>&1; then
    echo -e "  [${RED}FAIL${NC}] Missing required host tool: ${dep} (see getting-started.html)" >&2
    exit 1
  fi
done

# ============================================================================
# 1. Container & Hardware Readiness (13 Nodes)
# ============================================================================
log_section "1. Container & Hardware Readiness (13 Nodes)"

for n in "${ALL_NODES[@]}"; do
  if docker inspect -f '{{.State.Running}}' "$(cname "${n}")" 2>/dev/null | grep -q "^true$"; then
    pass "${n}: container running"
  else
    fail "${n}: container NOT running"
  fi
done

for n in "${HEADEND_NODES[@]}"; do
  ready=0
  for _ in $(seq 1 30); do
    out="$(sros_cmd "${n}" "show mda" || true)"
    if echo "${out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
      ready=1
      break
    fi
    sleep 2
  done
  if [[ "${ready}" -eq 1 ]]; then
    pass "${n}: 7750 SR-1 MDA me12-100gb-qsfp28 up/up"
  else
    fail "${n}: 7750 SR-1 MDA NOT up/up"
  fi
done

for n in "${IXR_NODES[@]}"; do
  ready=0
  for _ in $(seq 1 30); do
    out="$(sros_cmd "${n}" "show card" || true)"
    if echo "${out}" | grep -E -q "^1[[:space:]]+imm.*[[:space:]]+up[[:space:]]+up"; then
      ready=1
      break
    fi
    sleep 2
  done
  if [[ "${ready}" -eq 1 ]]; then
    pass "${n}: 7250 IXR-e2n IMM card up/up"
  else
    fail "${n}: 7250 IXR-e2n IMM card NOT up/up"
  fi
done

# ============================================================================
# 2. Underlay: agg1 (MTU 9212), IS-IS Level-2 & SR-ISIS (All 6 SP Routers)
# ============================================================================
log_section "2. Underlay: agg1 (MTU 9212) + IS-IS L2 + SR-ISIS (16011/12/31/32/41/42)"

agg_ni="$(srl_cmd agg1 "show network-instance summary" || true)"
for ni in mac-vrf-ixr-a1 mac-vrf-ixr-a2 mac-vrf-ixr-b1 mac-vrf-ixr-b2; do
  if echo "${agg_ni}" | grep -E -q "${ni}.*mac-vrf.*up"; then
    pass "agg1: ${ni} oper-state up"
  else
    fail "agg1: ${ni} NOT up"
  fi
done

declare -A EXPECTED_ADJ=(
  [sr1a]=3
  [sr1b]=3
  [ixr-a1]=1
  [ixr-a2]=1
  [ixr-b1]=1
  [ixr-b2]=1
)

for n in "${SP_NODES[@]}"; do
  adj_up=0
  for _ in $(seq 1 20); do
    adj_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
    adj_up="$(echo "${adj_out}" | grep -cE "[[:space:]]+L2[[:space:]]+Up[[:space:]]" || true)"
    if [[ "${adj_up}" -ge "${EXPECTED_ADJ[${n}]}" ]]; then
      break
    fi
    sleep 2
  done
  if [[ "${adj_up}" -ge "${EXPECTED_ADJ[${n}]}" ]]; then
    pass "${n}: IS-IS L2 adjacencies Up (${adj_up}/${EXPECTED_ADJ[${n}]})"
  else
    fail "${n}: IS-IS L2 adjacencies Up (${adj_up}/${EXPECTED_ADJ[${n}]})"
  fi

  missing_sids=()
  for _ in $(seq 1 15); do
    sid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
    missing_sids=()
    for idx in 11 12 31 32 41 42; do
      if ! echo "${sid_out}" | grep -E -q "10\.255\.0\.${idx}/32[[:space:]]+${idx}[[:space:]]"; then
        missing_sids+=("160${idx}")
      fi
    done
    if [[ "${#missing_sids[@]}" -eq 0 ]]; then
      break
    fi
    sleep 2
  done
  if [[ "${#missing_sids[@]}" -eq 0 ]]; then
    pass "${n}: SR-ISIS Prefix-SIDs 16011/12/31/32/41/42 present"
  else
    fail "${n}: SR-ISIS missing Prefix-SIDs: ${missing_sids[*]}"
  fi
done

# ============================================================================
# 3. iBGP EVPN & VPN-IPv4 Route Reflection, All-Active ESIs & Services
# ============================================================================
log_section "3. iBGP EVPN & VPN-IPv4, All-Active ESIs & VPLS/VPRN Services"

declare -A EXPECTED_BGP=(
  [sr1a]=5
  [sr1b]=5
  [ixr-a1]=2
  [ixr-a2]=2
  [ixr-b1]=2
  [ixr-b2]=2
)

for n in "${SP_NODES[@]}"; do
  for fam in evpn vpn-ipv4; do
    est=0
    for _ in $(seq 1 25); do
      bgp_out="$(sros_cmd "${n}" "show router bgp summary family ${fam}" || true)"
      est="$(echo "${bgp_out}" | grep -cE "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9dhms]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
      if [[ "${est}" -ge "${EXPECTED_BGP[${n}]}" ]]; then
        break
      fi
      sleep 2
    done
    if [[ "${est}" -ge "${EXPECTED_BGP[${n}]}" ]]; then
      pass "${n}: iBGP ${fam} Established (${est}/${EXPECTED_BGP[${n}]})"
    else
      fail "${n}: iBGP ${fam} Established (${est}/${EXPECTED_BGP[${n}]})"
    fi
  done
done

for colo in "${COLO_NODES[@]}"; do
  ports=0
  for _ in $(seq 1 15); do
    ports="$(bond_active_ports "${colo}")"
    if [[ "${ports}" == "2" ]]; then
      break
    fi
    sleep 1
  done
  if [[ "${ports}" == "2" ]]; then
    pass "${colo}: 802.3ad LACP bond0 UP with 2 active members (sr1a + sr1b)"
  else
    fail "${colo}: 802.3ad LACP bond0 NOT fully active (ports=${ports})"
  fi
done

for spec in "ixr-a1:10100:VPLS-100" "ixr-a2:10100:VPLS-100" "ixr-b1:10200:VPLS-200" "ixr-b2:10200:VPLS-200"; do
  IFS=':' read -r pe sid sname <<< "${spec}"
  svc_out="$(sros_cmd "${pe}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^${sid}[[:space:]]+VPLS.*Up[[:space:]]+Up"; then
    pass "${pe}: L2 EVPN-MPLS ${sname} (${sid}) Up/Up"
  else
    fail "${pe}: L2 EVPN-MPLS ${sname} (${sid}) NOT Up/Up"
  fi
done

for n in "${HEADEND_NODES[@]}"; do
  es_out="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment" || true)"
  es_a_det="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTA-COLO\"" || true)"
  es_b_det="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\"" || true)"
  if echo "${es_out}" | grep -E -q "ESI-CUSTA-COLO.*${ESI_A}.*Enabled[[:space:]]+Up" && \
     echo "${es_out}" | grep -E -q "ESI-CUSTB-COLO.*${ESI_B}.*Enabled[[:space:]]+Up" && \
     echo "${es_a_det}" | grep -q "allActive" && \
     echo "${es_b_det}" | grep -q "allActive"; then
    pass "${n}: ESI-CUSTA-COLO & ESI-CUSTB-COLO Enabled/Up/allActive"
  else
    fail "${n}: ESI-CUSTA-COLO or ESI-CUSTB-COLO NOT Up/allActive"
  fi

  svc_out="$(sros_cmd "${n}" "show service service-using" || true)"
  if echo "${svc_out}" | grep -E -q "^10100[[:space:]]+VPLS.*Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^10200[[:space:]]+VPLS.*Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^100[[:space:]]+VPRN.*Up[[:space:]]+Up"; then
    pass "${n}: VPLS-100, VPLS-200 & Reference VPRN-100 all Up/Up"
  else
    fail "${n}: VPLS-100, VPLS-200 or Reference VPRN-100 NOT Up/Up"
  fi

  if [[ "${MODE}" == "baseline" ]]; then
    if ! echo "${svc_out}" | grep -E -q "^200[[:space:]]+VPRN"; then
      pass "${n}: VPRN-200 intentionally unconfigured in baseline"
    else
      fail "${n}: VPRN-200 should NOT exist in baseline"
    fi
  else
    if echo "${svc_out}" | grep -E -q "^200[[:space:]]+VPRN.*Up[[:space:]]+Up"; then
      pass "${n}: Hands-on VPRN-200 Up/Up"
    else
      fail "${n}: Hands-on VPRN-200 NOT Up/Up"
    fi
  fi
done

# ============================================================================
# 4. Customer A (Reference) EVPN-IRB, EvL[I] Sync & MP-BGP VPN-IPv4 Routing
# ============================================================================
log_section "4. Customer A (Reference): Anycast IRB, EvL[I] ARP Sync & VPRN-100 Routing"

for cust in custA-colo ce-a1 ce-a2; do
  if frr_ping_ok "${cust}" "10.10.0.1"; then
    pass "${cust}: reaches Anycast IRB gateway 10.10.0.1 (0% loss)"
  else
    fail "${cust}: cannot reach Anycast IRB gateway 10.10.0.1"
  fi
done

for pair in \
  "ce-a1:10.10.12.1:10.10.11.1" \
  "ce-a1:10.10.10.1:10.10.11.1" \
  "ce-a2:10.10.10.1:10.10.12.1" \
  "custA-colo:10.10.11.1:10.10.10.1" \
  "custA-colo:10.10.12.1:10.10.10.1" \
  "ce-a1:10.10.254.1:10.10.11.1" \
  "ce-a1:10.10.254.2:10.10.11.1" \
  "ce-a2:10.10.254.1:10.10.12.1" \
  "ce-a2:10.10.254.2:10.10.12.1" \
  "custA-colo:10.10.254.1:10.10.10.1" \
  "custA-colo:10.10.254.2:10.10.10.1"; do
  IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
  if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
    pass "VPRN-100 L3 routing: ${src_node} (${src_ip}) -> ${dst_ip} = 0% loss"
  else
    fail "VPRN-100 L3 routing: ${src_node} (${src_ip}) -> ${dst_ip} FAILED"
  fi
done

rt_100_a="$(sros_cmd sr1a "show router 100 route-table" || true)"
rt_100_b="$(sros_cmd sr1b "show router 100 route-table" || true)"
if echo "${rt_100_a}" | grep -q "10.10.254.2/32" && echo "${rt_100_b}" | grep -q "10.10.254.1/32"; then
  pass "VPRN-100 MP-BGP vpn-ipv4: sr1a learned 10.10.254.2/32 & sr1b learned 10.10.254.1/32"
else
  fail "VPRN-100 MP-BGP vpn-ipv4: missing cross-PE VPRN loopback routes"
fi

arp_100_a="$(sros_cmd sr1a "show router 100 arp" || true)"
arp_100_b="$(sros_cmd sr1b "show router 100 arp" || true)"
if echo "${arp_100_a}" | grep -E -q "10\.10\.0\.10.*EvL\[I\]" || echo "${arp_100_b}" | grep -E -q "10\.10\.0\.10.*EvL\[I\]"; then
  pass "Cust-A: EvL[I] EVPN local-ES ARP sync active for 10.10.0.10 across sr1a/sr1b"
elif echo "${arp_100_a}" | grep -q "10.10.0.10" && echo "${arp_100_b}" | grep -q "10.10.0.10"; then
  mac_a="$(sros_cmd sr1a "show router bgp routes evpn mac" || true)"
  mac_b="$(sros_cmd sr1b "show router bgp routes evpn mac" || true)"
  if echo "${mac_a}" | grep -q "10.10.0.10" || echo "${mac_b}" | grep -q "10.10.0.10"; then
    pass "Cust-A: Dual-PE active ARP + EVPN Type-2 IP-MAC sync verified for 10.10.0.10 (${ESI_A})"
  else
    fail "Cust-A: EVPN ARP sync missing for 10.10.0.10"
  fi
else
  fail "Cust-A: 10.10.0.10 ARP not present on both sr1a and sr1b"
fi

# ============================================================================
# 5. Customer B (Hands-On) Verification: Baseline vs Full Completion
# ============================================================================
if [[ "${MODE}" == "baseline" ]]; then
  log_section "5. Customer B (Baseline): L2 VPLS-200 Up, L3 VPRN-200 Unconfigured"

  if frr_ping_ok ce-b1 "10.20.0.12" && frr_ping_ok ce-b1 "10.20.0.10"; then
    pass "Baseline Cust-B L2: ce-b1 (10.20.0.11) reaches ce-b2 (10.20.0.12) & custB-colo (10.20.0.10) via VPLS-200"
  else
    fail "Baseline Cust-B L2: VPLS-200 flat /24 L2 reachability failed"
  fi

  if frr_ping_fails ce-b1 "10.20.0.1" && \
     frr_ping_fails ce-b1 "10.20.12.1" "10.20.11.1" && \
     frr_ping_fails ce-b1 "10.20.254.1" "10.20.11.1"; then
    pass "Baseline Cust-B L3: Anycast IRB 10.20.0.1 & loopback routing fail as expected before building VPRN-200"
  else
    fail "Baseline Cust-B L3: unexpected L3 reachability before VPRN-200 is built!"
  fi
else
  log_section "5. Customer B (Hands-On): Anycast IRB, EvL[I] ARP Sync, VPRN-200 & Isolation"

  for cust in custB-colo ce-b1 ce-b2; do
    if frr_ping_ok "${cust}" "10.20.0.1"; then
      pass "${cust}: reaches Anycast IRB gateway 10.20.0.1 (0% loss)"
    else
      fail "${cust}: cannot reach Anycast IRB gateway 10.20.0.1"
    fi
  done

  for pair in \
    "ce-b1:10.20.12.1:10.20.11.1" \
    "ce-b1:10.20.10.1:10.20.11.1" \
    "ce-b2:10.20.10.1:10.20.12.1" \
    "custB-colo:10.20.11.1:10.20.10.1" \
    "custB-colo:10.20.12.1:10.20.10.1" \
    "ce-b1:10.20.254.1:10.20.11.1" \
    "ce-b1:10.20.254.2:10.20.11.1" \
    "ce-b2:10.20.254.1:10.20.12.1" \
    "ce-b2:10.20.254.2:10.20.12.1" \
    "custB-colo:10.20.254.1:10.20.10.1" \
    "custB-colo:10.20.254.2:10.20.10.1"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "VPRN-200 L3 routing: ${src_node} (${src_ip}) -> ${dst_ip} = 0% loss"
    else
      fail "VPRN-200 L3 routing: ${src_node} (${src_ip}) -> ${dst_ip} FAILED"
    fi
  done

  rt_200_a="$(sros_cmd sr1a "show router 200 route-table" || true)"
  rt_200_b="$(sros_cmd sr1b "show router 200 route-table" || true)"
  if echo "${rt_200_a}" | grep -q "10.20.254.2/32" && echo "${rt_200_b}" | grep -q "10.20.254.1/32"; then
    pass "VPRN-200 MP-BGP vpn-ipv4: sr1a learned 10.20.254.2/32 & sr1b learned 10.20.254.1/32"
  else
    fail "VPRN-200 MP-BGP vpn-ipv4: missing cross-PE VPRN loopback routes"
  fi

  arp_200_a="$(sros_cmd sr1a "show router 200 arp" || true)"
  arp_200_b="$(sros_cmd sr1b "show router 200 arp" || true)"
  if echo "${arp_200_a}" | grep -E -q "10\.20\.0\.10.*EvL\[I\]" || echo "${arp_200_b}" | grep -E -q "10\.20\.0\.10.*EvL\[I\]"; then
    pass "Cust-B: EvL[I] EVPN local-ES ARP sync active for 10.20.0.10 across sr1a/sr1b"
  elif echo "${arp_200_a}" | grep -q "10.20.0.10" && echo "${arp_200_b}" | grep -q "10.20.0.10"; then
    mac_a="$(sros_cmd sr1a "show router bgp routes evpn mac" || true)"
    mac_b="$(sros_cmd sr1b "show router bgp routes evpn mac" || true)"
    if echo "${mac_a}" | grep -q "10.20.0.10" || echo "${mac_b}" | grep -q "10.20.0.10"; then
      pass "Cust-B: Dual-PE active ARP + EVPN Type-2 IP-MAC sync verified for 10.20.0.10 (${ESI_B})"
    else
      fail "Cust-B: EVPN ARP sync missing for 10.20.0.10"
    fi
  else
    fail "Cust-B: 10.20.0.10 ARP not present on both sr1a and sr1b"
  fi

  # Strict VRF Multi-Tenant Isolation (VPRN-100 <-> VPRN-200)
  if frr_ping_fails ce-a1 "10.20.11.1" "10.10.11.1" && \
     frr_ping_fails ce-a1 "10.20.254.1" "10.10.11.1" && \
     frr_ping_fails custA-colo "10.20.10.1" "10.10.10.1" && \
     frr_ping_fails ce-b1 "10.10.11.1" "10.20.11.1" && \
     frr_ping_fails ce-b1 "10.10.254.1" "10.20.11.1" && \
     frr_ping_fails custB-colo "10.10.10.1" "10.20.10.1"; then
    pass "Tenant isolation: VPRN-100 <-> VPRN-200 strictly isolated across all sites & loopbacks"
  else
    fail "Tenant isolation BREACH between VPRN-100 and VPRN-200!"
  fi
fi

# ============================================================================
# 6. Optional Failover Test (--failover): sr1a Cust-B Headend Anycast IRB Failover
# ============================================================================
if [[ "${MODE}" == "failover" ]]; then
  log_section "6. Anycast IRB Headend Failover (sr1a Cust-B Shut -> sr1b Takeover)"

  info "Simulating Customer B Headend outage on sr1a (disabling VPRN-200, VPLS-200 bgp-evpn & colo port 1/1/c4/1)..."
  FAILOVER_SHUT=1
  sros_cfg sr1a 'service vprn "VPRN-200" admin-state disable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state disable
service vpls "VPLS-200" admin-state disable
port 1/1/c4/1 admin-state disable' >/dev/null

  info "Waiting for MP-BGP vpn-ipv4 withdrawal, LACP shift & EVPN Anycast IRB MAC reconvergence to sr1b..."
  wd_ok=0
  for _ in $(seq 1 25); do
    rt_b_fo="$(sros_cmd sr1b "show router 200 route-table" || true)"
    fdb_b1="$(sros_cmd ixr-b1 "show service id 10200 fdb detail" || true)"
    pb_fo="$(bond_active_ports custB-colo)"
    if ! echo "${rt_b_fo}" | grep -q "10.20.254.1/32" && \
       echo "${fdb_b1}" | grep -i -A 1 "00:00:5e:00:02:01" | grep -q "10\.255\.0\.12" && \
       [[ "${pb_fo}" == "1" ]]; then
      wd_ok=1
      break
    fi
    sleep 1
  done

  if [[ "${wd_ok}" -eq 1 ]]; then
    pass "Failover control plane: sr1a withdrew 10.20.254.1/32, custB-colo bond0 shifted to sr1b (1/1) & ixr-b1 shifted IRB MAC 00:00:5e:00:02:01 -> sr1b (10.255.0.12)"
  else
    fail "Failover control plane did not converge cleanly to sr1b"
  fi

  for pair in \
    "ce-b1:10.20.0.1:" \
    "ce-b2:10.20.0.1:" \
    "custB-colo:10.20.0.1:" \
    "ce-b1:10.20.254.2:10.20.11.1" \
    "ce-b1:10.20.12.1:10.20.11.1" \
    "ce-b1:10.20.10.1:10.20.11.1" \
    "custB-colo:10.20.11.1:10.20.10.1"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "Failover data plane via sr1b: ${src_node} -> ${dst_ip} = 0% loss"
    else
      fail "Failover data plane FAILED: ${src_node} -> ${dst_ip}"
    fi
  done

  info "Restoring Customer B services on sr1a (port 1/1/c4/1, VPLS-200 bgp-evpn & VPRN-200)..."
  sros_cfg sr1a 'port 1/1/c4/1 admin-state enable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" admin-state enable
service vprn "VPRN-200" admin-state enable' >/dev/null
  FAILOVER_SHUT=0

  info "Waiting for sr1a VPRN-200 MP-BGP vpn-ipv4 & LACP bond0 recovery..."
  rec_ok=0
  for _ in $(seq 1 30); do
    rt_b_rec="$(sros_cmd sr1b "show router 200 route-table" || true)"
    pb_rec="$(bond_active_ports custB-colo)"
    if echo "${rt_b_rec}" | grep -q "10.20.254.1/32" && [[ "${pb_rec}" == "2" ]]; then
      rec_ok=1
      break
    fi
    sleep 1
  done

  if [[ "${rec_ok}" -eq 1 ]]; then
    pass "Recovery control plane: sr1b re-learned 10.20.254.1/32 from sr1a & custB-colo bond0 restored to 2/2 links"
  else
    fail "Recovery control plane: sr1a 10.20.254.1/32 or custB-colo bond0 did not restore"
  fi

  for pair in \
    "ce-b1:10.20.254.1:10.20.11.1" \
    "ce-b2:10.20.254.1:10.20.12.1" \
    "custB-colo:10.20.254.1:10.20.10.1"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "Post-recovery OK: ${src_node} -> ${dst_ip} = 0% loss"
    else
      fail "Post-recovery FAILED: ${src_node} -> ${dst_ip}"
    fi
  done
fi

# ============================================================================
# Summary
# ============================================================================
echo -e "\n${BLUE}========================================================================${NC}"
echo -e "  Lab 6 (${MODE}) Verification Summary: ${GREEN}${PASS} PASSED${NC}, ${RED}${FAIL} FAILED${NC}"
echo -e "${BLUE}========================================================================${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  exit 1
fi
exit 0
