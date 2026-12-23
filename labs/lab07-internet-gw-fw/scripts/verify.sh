#!/usr/bin/env bash
# End-to-end verification suite for Lab 7:
#   Managed Internet Gateway & Stateful Firewall (VPRN-999)
#   15 nodes: 2x 7750 SR-1 + 1x SR Linux + 4x 7250 IXR-e2n + 6x FRR Customer + fw1 + isp1
#
# Usage:
#   ./labs/lab07-internet-gw-fw/scripts/verify.sh             Full completion grade (Cust-A + Cust-B Internet, SNAT, isolation)
#   ./labs/lab07-internet-gw-fw/scripts/verify.sh --baseline  Baseline check (Cust-A Internet live, Cust-B FW/default not yet configured)
#   ./labs/lab07-internet-gw-fw/scripts/verify.sh --failover  Full verification + live sr1a FW cpe-check failover & recovery
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab07-internet-gw-fw.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab07-internet-gw-fw")"
LAB_NAME="${LAB_NAME:-lab07-internet-gw-fw}"

MODE="full"
RUN_FAILOVER=0
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    --failover)
      MODE="failover"
      RUN_FAILOVER=1
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline | --failover]"
      echo "  (default)    Full completion check: Cust-A + Cust-B Internet, stateful SNAT & isolation"
      echo "  --baseline   Baseline check: Cust-A Internet live, Cust-B VPRN-200 not yet attached to fw1"
      echo "  --failover   Full check plus live sr1a FW link shutdown (cpe-check failover & recovery)"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--baseline | --failover]" >&2
      exit 2
      ;;
  esac
done

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

HEADEND_NODES=(sr1a sr1b)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
SP_NODES=(sr1a sr1b ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CUST_A_NODES=(custA-colo ce-a1 ce-a2)
CUST_B_NODES=(custB-colo ce-b1 ce-b2)
CUST_NODES=(custA-colo ce-a1 ce-a2 custB-colo ce-b1 ce-b2)
ALL_NODES=(isp1 fw1 sr1a sr1b agg1 ixr-a1 ixr-a2 ixr-b1 ixr-b2 custA-colo custB-colo ce-a1 ce-a2 ce-b1 ce-b2)

ESI_A="01:00:00:00:00:01:00:00:01:00"
ESI_B="01:00:00:00:00:02:00:00:02:00"

declare -A CUST_LO=(
  [custA-colo]="10.10.10.1"
  [ce-a1]="10.10.11.1"
  [ce-a2]="10.10.12.1"
  [custB-colo]="10.20.10.1"
  [ce-b1]="10.20.11.1"
  [ce-b2]="10.20.12.1"
)

# Cleanup state tracked for EXIT trap
FAILOVER_PORTS_SHUT=0
TEMP_FILES=()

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

cleanup() {
  if [[ "${FAILOVER_PORTS_SHUT}" -eq 1 ]]; then
    echo -e "\n  [${YELLOW}CLEANUP${NC}] Restoring sr1a FW ports 1/1/c5/1 & 1/1/c6/1 via EXIT trap..."
    sros_cfg sr1a "port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable" >/dev/null 2>&1 || true
    FAILOVER_PORTS_SHUT=0
  fi
  if [[ "${#TEMP_FILES[@]}" -gt 0 ]]; then
    rm -f "${TEMP_FILES[@]}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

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

info "Running Lab 7 verification in mode: ${MODE}"

for dep in docker sshpass ssh; do
  if ! command -v "${dep}" >/dev/null 2>&1; then
    echo -e "  [${RED}FAIL${NC}] Missing required host tool: ${dep} (see getting-started.html)" >&2
    exit 1
  fi
done

# ============================================================================
# 1. Container & Hardware Readiness
# ============================================================================
log_section "1. Container & Hardware Readiness (15 Nodes)"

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
# 2. Underlay: agg1, IS-IS Level-2 & SR-ISIS (All 6 SP Routers)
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

  sid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
  missing_sids=()
  for idx in 11 12 31 32 41 42; do
    if ! echo "${sid_out}" | grep -E -q "10\.255\.0\.${idx}/32[[:space:]]+${idx}[[:space:]]"; then
      missing_sids+=("160${idx}")
    fi
  done
  if [[ "${#missing_sids[@]}" -eq 0 ]]; then
    pass "${n}: SR-ISIS Prefix-SIDs 16011/12/31/32/41/42 present"
  else
    fail "${n}: SR-ISIS missing Prefix-SIDs: ${missing_sids[*]}"
  fi
done

# ============================================================================
# 3. iBGP EVPN & VPN-IPv4 Route Reflection + All-Active ESIs + Services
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
     echo "${svc_out}" | grep -E -q "^100[[:space:]]+VPRN.*Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^200[[:space:]]+VPRN.*Up[[:space:]]+Up" && \
     echo "${svc_out}" | grep -E -q "^999[[:space:]]+VPRN.*Up[[:space:]]+Up"; then
    pass "${n}: VPLS-100/200, VPRN-100/200 & Internet VPRN-999 all Up/Up"
  else
    fail "${n}: One or more VPLS/VPRN services NOT Up/Up"
  fi
done

# ============================================================================
# 4. Customer L3 VPRN Loopback Routing, Anycast IRB & Tenant Isolation
# ============================================================================
log_section "4. Anycast IRB, EvL[I] ARP Sync, Internal VPRN Routing & Isolation"

for cust in "${CUST_A_NODES[@]}"; do
  if frr_ping_ok "${cust}" "10.10.0.1"; then
    pass "${cust}: reaches Anycast IRB gateway 10.10.0.1 (0% loss)"
  else
    fail "${cust}: cannot reach Anycast IRB gateway 10.10.0.1"
  fi
done
for cust in "${CUST_B_NODES[@]}"; do
  if frr_ping_ok "${cust}" "10.20.0.1"; then
    pass "${cust}: reaches Anycast IRB gateway 10.20.0.1 (0% loss)"
  else
    fail "${cust}: cannot reach Anycast IRB gateway 10.20.0.1"
  fi
done

for pair in \
  "ce-a1:10.10.12.1:10.10.11.1" \
  "ce-a1:10.10.10.1:10.10.11.1" \
  "custA-colo:10.10.11.1:10.10.10.1" \
  "ce-b1:10.20.12.1:10.20.11.1" \
  "ce-b1:10.20.10.1:10.20.11.1" \
  "custB-colo:10.20.11.1:10.20.10.1"; do
  IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
  if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
    pass "Internal VPRN routing: ${src_node} (${src_ip}) -> ${dst_ip} = 0% loss"
  else
    fail "Internal VPRN routing: ${src_node} (${src_ip}) -> ${dst_ip} FAILED"
  fi
done

for spec in "100|10.10.0.10|${ESI_A}|Cust-A" "200|10.20.0.10|${ESI_B}|Cust-B"; do
  IFS='|' read -r vprn_id colo_ip esi_val label <<< "${spec}"
  arp_a="$(sros_cmd sr1a "show router ${vprn_id} arp" || true)"
  arp_b="$(sros_cmd sr1b "show router ${vprn_id} arp" || true)"
  if echo "${arp_a}" | grep -E -q "${colo_ip}.*EvL\[I\]" || echo "${arp_b}" | grep -E -q "${colo_ip}.*EvL\[I\]"; then
    pass "${label}: EvL[I] EVPN local-ES ARP sync active for ${colo_ip} across sr1a/sr1b"
  elif echo "${arp_a}" | grep -q "${colo_ip}" && echo "${arp_b}" | grep -q "${colo_ip}"; then
    mac_sync_a="$(sros_cmd sr1a "show router bgp routes evpn mac" || true)"
    mac_sync_b="$(sros_cmd sr1b "show router bgp routes evpn mac" || true)"
    if echo "${mac_sync_a}" | grep -q "${colo_ip}" || echo "${mac_sync_b}" | grep -q "${colo_ip}"; then
      pass "${label}: Dual-PE active ARP + EVPN Type-2 IP-MAC sync verified for ${colo_ip} (${esi_val})"
    else
      fail "${label}: EVPN ARP sync missing for ${colo_ip}"
    fi
  else
    fail "${label}: ${colo_ip} ARP not present on both sr1a and sr1b"
  fi
done

if frr_ping_fails ce-a1 "10.20.11.1" "10.10.11.1" && \
   frr_ping_fails custA-colo "10.20.10.1" "10.10.10.1" && \
   frr_ping_fails ce-b1 "10.10.11.1" "10.20.11.1" && \
   frr_ping_fails custB-colo "10.10.10.1" "10.20.10.1"; then
  pass "Tenant isolation: Customer A <-> Customer B strictly blocked across VPRNs & fw1"
else
  fail "Tenant isolation BREACH between Customer A and Customer B!"
fi

# ============================================================================
# 5. Managed Internet Gateway VPRN-999, Base=0 Isolation & VPRN-200 Attachment
# ============================================================================
log_section "5. Managed Internet Gateway VPRN-999, Isolation & Cust-B FW Attachment"

for n in "${HEADEND_NODES[@]}"; do
  ebgp_ok=0
  for _ in $(seq 1 20); do
    ebgp_out="$(sros_cmd "${n}" "show router 999 bgp summary family ipv4" || true)"
    if echo "${ebgp_out}" | grep -E -q "65501[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9dhms]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+"; then
      ebgp_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${ebgp_ok}" -eq 1 ]]; then
    pass "${n}: VPRN-999 eBGP to isp1 (AS 65501) Established"
  else
    fail "${n}: VPRN-999 eBGP to isp1 (AS 65501) NOT Established"
  fi

  v999_rt="$(sros_cmd "${n}" "show router 999 route-table" || true)"
  if echo "${v999_rt}" | grep -q "0.0.0.0/0" && \
     echo "${v999_rt}" | grep -q "1.1.1.1/32" && \
     echo "${v999_rt}" | grep -q "8.8.8.8/32" && \
     echo "${v999_rt}" | grep -q "198.18.10.0/24" && \
     echo "${v999_rt}" | grep -q "198.51.100.0/24"; then
    pass "${n}: VPRN-999 has 0.0.0.0/0, 1.1.1.1/32, 8.8.8.8/32, 198.18.10.0/24 & 198.51.100.0/24"
  else
    fail "${n}: VPRN-999 missing expected Internet or NAT pool routes"
  fi

  v999_priv_a="$(sros_cmd "${n}" "show router 999 route-table 10.10.0.0/16 longer" || true)"
  v999_priv_b="$(sros_cmd "${n}" "show router 999 route-table 10.20.0.0/16 longer" || true)"
  if echo "${v999_priv_a}" | grep -q "No. of Routes: 0" && \
     echo "${v999_priv_b}" | grep -q "No. of Routes: 0"; then
    pass "${n}: VPRN-999 strictly isolated from private RFC1918 customer routes (10.10/16 & 10.20/16)"
  else
    fail "${n}: VPRN-999 leaked private RFC1918 customer routes!"
  fi
done

isp_nat="$(linux_cmd isp1 "vtysh -c 'show ip bgp 198.51.100.0/24'" || true)"
if echo "${isp_nat}" | grep -q "from 192.0.2.1" && echo "${isp_nat}" | grep -q "from 192.0.2.5"; then
  pass "isp1: NAT pool 198.51.100.0/24 received from BOTH sr1a (192.0.2.1) & sr1b (192.0.2.5)"
else
  fail "isp1: NAT pool 198.51.100.0/24 NOT received from both Headend SR-1s"
fi

for n in "${SP_NODES[@]}"; do
  base_1="$(sros_cmd "${n}" "show router route-table 1.1.1.1/32" || true)"
  base_8="$(sros_cmd "${n}" "show router route-table 8.8.8.8/32" || true)"
  if echo "${base_1}" | grep -q "No. of Routes: 0" && echo "${base_8}" | grep -q "No. of Routes: 0"; then
    pass "${n}: Base router has ZERO Internet routes (1.1.1.1/32 & 8.8.8.8/32)"
  else
    fail "${n}: Base router unexpectedly contains Internet routes!"
  fi
done

# Reference Customer A remote PEs must always have 0.0.0.0/0 over SR-ISIS
for pe in ixr-a1 ixr-a2; do
  def_rt="$(sros_cmd "${pe}" "show router 100 route-table 0.0.0.0/0" || true)"
  if echo "${def_rt}" | grep -q "0.0.0.0/0" && echo "${def_rt}" | grep -E -q "10\.255\.0\.(11|12)"; then
    pass "${pe}: VPRN-100 (Reference) learned 0.0.0.0/0 over SR-ISIS from Headend PE"
  else
    fail "${pe}: VPRN-100 missing 0.0.0.0/0 VPN-IPv4 backhaul route"
  fi
done

# Customer B VPRN-200 firewall attachment checks (mode-dependent)
if [[ "${MODE}" == "baseline" ]]; then
  for n in "${HEADEND_NODES[@]}"; do
    sap_200="$(sros_cmd "${n}" "show service id 200 sap" || true)"
    def_200="$(sros_cmd "${n}" "show router 200 route-table 0.0.0.0/0" || true)"
    if ! echo "${sap_200}" | grep -q "1/1/c5/1:2000" && echo "${def_200}" | grep -q "No. of Routes: 0"; then
      pass "${n}: Baseline VPRN-200 clean (no to-fw-custB SAP 1/1/c5/1:2000 or 0.0.0.0/0 yet)"
    else
      fail "${n}: Baseline VPRN-200 unexpectedly has firewall SAP or 0.0.0.0/0 configured"
    fi
  done
  for pe in ixr-b1 ixr-b2; do
    def_rt="$(sros_cmd "${pe}" "show router 200 route-table 0.0.0.0/0" || true)"
    if echo "${def_rt}" | grep -q "No. of Routes: 0"; then
      pass "${pe}: Baseline VPRN-200 has no 0.0.0.0/0 default route yet"
    else
      fail "${pe}: Baseline VPRN-200 unexpectedly learned 0.0.0.0/0"
    fi
  done
else
  for spec in "sr1a:10.20.250.2" "sr1b:10.20.250.6"; do
    IFS=':' read -r n fw_nh <<< "${spec}"
    sap_200="$(sros_cmd "${n}" "show service id 200 sap" || true)"
    def_200="$(sros_cmd "${n}" "show router 200 route-table 0.0.0.0/0" || true)"
    sr_200="$(sros_cmd "${n}" "show router 200 static-route 0.0.0.0/0 detail" || true)"
    if echo "${sap_200}" | grep -E -q "1/1/c5/1:2000.*Up[[:space:]]+Up" && \
       echo "${def_200}" | grep -q "0.0.0.0/0" && \
       echo "${def_200}" | grep -q "${fw_nh}"; then
      pass "${n}: VPRN-200 to-fw-custB (1/1/c5/1:2000) Up/Up & 0.0.0.0/0 active via ${fw_nh}"
    else
      fail "${n}: VPRN-200 missing to-fw-custB (1/1/c5/1:2000) or active 0.0.0.0/0 via ${fw_nh}"
    fi
    if echo "${sr_200}" | grep -E -q "CPE-check[[:space:]]*:[[:space:]]*enabled.*State[[:space:]]*:[[:space:]]*Up" && \
       echo "${sr_200}" | grep -E -q "Target[[:space:]]*:[[:space:]]*${fw_nh}"; then
      pass "${n}: VPRN-200 0.0.0.0/0 cpe-check monitoring ${fw_nh} enabled & Up"
    else
      fail "${n}: VPRN-200 0.0.0.0/0 missing active cpe-check targeting ${fw_nh}"
    fi
  done
  for pe in ixr-b1 ixr-b2; do
    def_rt="$(sros_cmd "${pe}" "show router 200 route-table 0.0.0.0/0" || true)"
    if echo "${def_rt}" | grep -q "0.0.0.0/0" && echo "${def_rt}" | grep -E -q "10\.255\.0\.(11|12)"; then
      pass "${pe}: VPRN-200 learned 0.0.0.0/0 over SR-ISIS from Headend PE"
    else
      fail "${pe}: VPRN-200 missing 0.0.0.0/0 VPN-IPv4 backhaul route"
    fi
  done
fi

# ============================================================================
# 6. End-to-End Internet Reachability & Stateful SNAT Proof
# ============================================================================
log_section "6. End-to-End Internet Reachability & Stateful SNAT Proof"

for cust in "${CUST_A_NODES[@]}"; do
  src_lo="${CUST_LO[${cust}]}"
  if frr_ping_ok "${cust}" "1.1.1.1" "${src_lo}" && \
     frr_ping_ok "${cust}" "8.8.8.8" "${src_lo}" && \
     frr_ping_ok "${cust}" "198.18.10.1" "${src_lo}"; then
    pass "Reference Internet OK: ${cust} (${src_lo}) -> 1.1.1.1, 8.8.8.8 & 198.18.10.1 (0% loss)"
  else
    fail "Reference Internet FAILED: ${cust} (${src_lo}) could not reach all Internet targets"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  for cust in "${CUST_B_NODES[@]}"; do
    src_lo="${CUST_LO[${cust}]}"
    if frr_ping_fails "${cust}" "8.8.8.8" "${src_lo}" && \
       frr_ping_fails "${cust}" "1.1.1.1" "${src_lo}"; then
      pass "Baseline expected: ${cust} (${src_lo}) has no Internet reachability yet (100% loss)"
    else
      fail "Baseline unexpected: ${cust} (${src_lo}) already reaches Internet!"
    fi
  done

  # Refresh Customer A ICMP conntrack entry right before inspecting fw1
  docker exec "$(cname ce-a1)" ping -c 1 -W 2 -I 10.10.11.1 8.8.8.8 >/dev/null 2>&1 || true

  ct_out="$(linux_cmd fw1 "conntrack -L 2>/dev/null" || true)"
  if echo "${ct_out}" | grep -q "198.51.100.10"; then
    pass "fw1 conntrack: Reference Cust-A stateful SNAT active (198.51.100.10)"
  else
    fail "fw1 conntrack: missing Reference Cust-A SNAT entry (198.51.100.10)"
  fi
else
  for cust in "${CUST_B_NODES[@]}"; do
    src_lo="${CUST_LO[${cust}]}"
    if frr_ping_ok "${cust}" "1.1.1.1" "${src_lo}" && \
       frr_ping_ok "${cust}" "8.8.8.8" "${src_lo}" && \
       frr_ping_ok "${cust}" "198.18.10.1" "${src_lo}"; then
      pass "Cust-B Internet OK: ${cust} (${src_lo}) -> 1.1.1.1, 8.8.8.8 & 198.18.10.1 (0% loss)"
    else
      fail "Cust-B Internet FAILED: ${cust} (${src_lo}) could not reach all Internet targets"
    fi
  done

  # Refresh ICMP conntrack entries right before inspecting fw1 (default Linux ICMP timeout is 30s)
  docker exec "$(cname ce-a1)" ping -c 1 -W 2 -I 10.10.11.1 8.8.8.8 >/dev/null 2>&1 || true
  docker exec "$(cname ce-b1)" ping -c 1 -W 2 -I 10.20.11.1 8.8.8.8 >/dev/null 2>&1 || true

  ct_out="$(linux_cmd fw1 "conntrack -L 2>/dev/null" || true)"
  if echo "${ct_out}" | grep -q "198.51.100.10" && echo "${ct_out}" | grep -q "198.51.100.20"; then
    pass "fw1 conntrack: stateful SNAT active for Cust-A (198.51.100.10) & Cust-B (198.51.100.20)"
  else
    fail "fw1 conntrack: missing expected SNAT entries (198.51.100.10 / 198.51.100.20)"
  fi

  snat_cap_b="$(mktemp /tmp/lab07-snat-b.XXXXXX)"
  TEMP_FILES+=("${snat_cap_b}")
  docker exec "$(cname fw1)" sh -c "timeout 8 tcpdump -nn -i any 'icmp and host 8.8.8.8' -c 10 2>&1" > "${snat_cap_b}" &
  snat_pid_b=$!
  sleep 1
  frr_ping_ok ce-b1 "8.8.8.8" "10.20.11.1" || true
  wait "${snat_pid_b}" 2>/dev/null || true

  if grep -q "10.20.11.1 > 8.8.8.8" "${snat_cap_b}" && grep -q "198.51.100.20 > 8.8.8.8" "${snat_cap_b}"; then
    pass "fw1 tcpdump SNAT proof: ce-b1 (10.20.11.1) -> SNAT 198.51.100.20 -> 8.8.8.8"
  else
    fail "fw1 tcpdump SNAT proof did not observe both pre-NAT and post-NAT ICMP frames for Cust-B"
  fi
fi

# ============================================================================
# 7. Optional Failover Test (--failover): sr1a FW Ports 1/1/c5/1 & 1/1/c6/1 Shut
# ============================================================================
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  log_section "7. Headend Firewall Failover (sr1a 1/1/c5/1 & 1/1/c6/1 Shut -> sr1b)"

  info "Shutting sr1a FW inside trunk 1/1/c5/1 & FW outside port 1/1/c6/1..."
  FAILOVER_PORTS_SHUT=1
  sros_cfg sr1a "port 1/1/c5/1 admin-state disable
port 1/1/c6/1 admin-state disable" >/dev/null

  info "Waiting for SR OS cpe-check (1s/drop 2) + fw1 path monitor + eBGP withdrawal..."
  wd_ok=0
  for _ in $(seq 1 25); do
    isp_fo="$(linux_cmd isp1 "vtysh -c 'show ip bgp 198.51.100.0/24'" || true)"
    fw_def="$(linux_cmd fw1 "ip route show default" || true)"
    sr1a_b_def="$(sros_cmd sr1a "show router 200 route-table 0.0.0.0/0" || true)"
    if ! echo "${isp_fo}" | grep -q "from 192.0.2.1" && \
       echo "${isp_fo}" | grep -q "from 192.0.2.5" && \
       ! echo "${fw_def}" | grep -q "198.51.100.1" && \
       ! echo "${sr1a_b_def}" | grep -q "10.20.250.2"; then
      wd_ok=1
      break
    fi
    sleep 1
  done

  if [[ "${wd_ok}" -eq 1 ]]; then
    pass "cpe-check & fw1 failover: sr1a withdrew VPRN-200 0.0.0.0/0 & 198.51.100.0/24; fw1 flipped to sr1b"
  else
    fail "cpe-check or fw1 did not withdraw sr1a primary path cleanly"
  fi

  for cust in "${CUST_A_NODES[@]}"; do
    src_lo="${CUST_LO[${cust}]}"
    if frr_ping_ok "${cust}" "8.8.8.8" "${src_lo}" && frr_ping_ok "${cust}" "1.1.1.1" "${src_lo}"; then
      pass "Failover OK via sr1b: ${cust} (${src_lo}) -> 8.8.8.8 & 1.1.1.1 (0% loss)"
    else
      fail "Failover FAILED: ${cust} (${src_lo}) lost Internet during sr1a FW outage"
    fi
  done

  fo_cap="$(mktemp /tmp/lab07-failover.XXXXXX)"
  TEMP_FILES+=("${fo_cap}")
  docker exec "$(cname fw1)" sh -c "timeout 15 tcpdump -nn -i eth4 'icmp and host 8.8.8.8 and host 198.51.100.20' -c 4 2>&1" > "${fo_cap}" &
  fo_pid=$!
  sleep 1

  for cust in "${CUST_B_NODES[@]}"; do
    src_lo="${CUST_LO[${cust}]}"
    if frr_ping_ok "${cust}" "8.8.8.8" "${src_lo}" && frr_ping_ok "${cust}" "1.1.1.1" "${src_lo}"; then
      pass "Failover OK via sr1b: ${cust} (${src_lo}) -> 8.8.8.8 & 1.1.1.1 (0% loss)"
    else
      fail "Failover FAILED: ${cust} (${src_lo}) lost Internet during sr1a FW outage"
    fi
  done

  wait "${fo_pid}" 2>/dev/null || true
  if grep -q "198.51.100.20 > 8.8.8.8" "${fo_cap}" && grep -q "8.8.8.8 > 198.51.100.20" "${fo_cap}"; then
    pass "fw1:eth4 tcpdump proves Cust-B SNATed traffic transited surviving Headend PE sr1b"
  else
    fail "fw1:eth4 tcpdump did not observe Cust-B SNATed failover traffic via sr1b"
  fi

  info "Restoring sr1a FW ports 1/1/c5/1 & 1/1/c6/1..."
  sros_cfg sr1a "port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable" >/dev/null
  FAILOVER_PORTS_SHUT=0

  info "Waiting for cpe-check recovery & isp1 dual-path restoration..."
  rec_ok=0
  for _ in $(seq 1 40); do
    isp_rec="$(linux_cmd isp1 "vtysh -c 'show ip bgp 198.51.100.0/24'" || true)"
    fw_def_rec="$(linux_cmd fw1 "ip route show default" || true)"
    sr1a_b_rec="$(sros_cmd sr1a "show router 200 route-table 0.0.0.0/0" || true)"
    if echo "${isp_rec}" | grep -q "from 192.0.2.1" && \
       echo "${isp_rec}" | grep -q "from 192.0.2.5" && \
       echo "${fw_def_rec}" | grep -q "198.51.100.1" && \
       echo "${sr1a_b_rec}" | grep -q "10.20.250.2"; then
      rec_ok=1
      break
    fi
    sleep 1
  done

  if [[ "${rec_ok}" -eq 1 ]]; then
    pass "Recovery OK: sr1a restored VPRN-200 0.0.0.0/0, 198.51.100.0/24 & fw1 primary path"
  else
    fail "Recovery FAILED: sr1a primary path did not restore cleanly"
  fi

  for cust in "${CUST_NODES[@]}"; do
    src_lo="${CUST_LO[${cust}]}"
    if frr_ping_ok "${cust}" "8.8.8.8" "${src_lo}"; then
      pass "Post-recovery OK: ${cust} (${src_lo}) -> 8.8.8.8 (0% loss)"
    else
      fail "Post-recovery FAILED: ${cust} (${src_lo}) -> 8.8.8.8"
    fi
  done
fi

# ============================================================================
# Summary
# ============================================================================
log_section "Verification Summary (${LAB_NAME} — ${MODE})"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 7 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 7 (${MODE}) verification checks PASSED!${NC}"
exit 0
