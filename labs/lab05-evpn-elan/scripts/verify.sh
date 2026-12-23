#!/usr/bin/env bash
# End-to-end verification suite for Lab 5:
#   Pure L2 EVPN-MPLS E-LAN (Cust-A VPLS-100 Reference / Cust-B VPLS-200 Hands-On)
#   End-to-End IS-IS L2 + SR-ISIS across 2x 7750 SR-1 + 4x 7250 IXR-e2n Access PEs
#   Dual-homed colocated FRR routers (802.3ad LACP bond0 -> ESI-CUSTA/B-COLO)
#
# Usage:
#   ./labs/lab05-evpn-elan/scripts/verify.sh             Full completion grade (Cust-A VPLS-100 + Cust-B VPLS-200)
#   ./labs/lab05-evpn-elan/scripts/verify.sh --baseline  Baseline check (Cust-A VPLS-100 live, Cust-B VPLS-200 unconfigured)
#   ./labs/lab05-evpn-elan/scripts/verify.sh --failover  Full grade + live sr1a colo ESI failover & automatic recovery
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
      echo "  (default)    Full completion check: Cust-A VPLS-100 + Cust-B VPLS-200 end-to-end"
      echo "  --baseline   Baseline check: Cust-A VPLS-100 working, Cust-B VPLS-200 unconfigured"
      echo "  --failover   Full check + live sr1a colo port failover (1/1/c3/1 & 1/1/c4/1) & recovery"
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
TOPO_FILE="${LAB_DIR}/lab05-evpn-elan.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab05-evpn-elan")"
LAB_NAME="${LAB_NAME:-lab05-evpn-elan}"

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
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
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

# Safety trap: ALWAYS restore any shut sr1a colo ports on script exit or interrupt.
cleanup_failover() {
  if [[ "${FAILOVER_SHUT}" -eq 1 ]]; then
    echo -e "\n  [${YELLOW}INFO${NC}] EXIT trap: ensuring sr1a colo ports 1/1/c3/1 & 1/1/c4/1 are re-enabled..."
    sros_cfg sr1a "port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable" >/dev/null 2>&1 || true
    FAILOVER_SHUT=0
  fi
}
trap cleanup_failover EXIT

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

info "Running Lab 5 verification in mode: ${MODE}$([[ "${RUN_FAILOVER}" -eq 1 ]] && echo " + failover" || true)"

for dep in docker sshpass ssh; do
  if ! command -v "${dep}" >/dev/null 2>&1; then
    echo -e "  [${RED}FAIL${NC}] Missing required host tool: ${dep} (see getting-started.html)" >&2
    exit 1
  fi
done

# ============================================================================
# 1. Container & Hardware Readiness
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
# 2. SR Linux Underlay Aggregation Switch (agg1)
# ============================================================================
log_section "2. SR Linux Underlay Switch (agg1: MTU 9212 & 4x P2P MAC-VRFs)"

agg_ni="$(srl_cmd agg1 "show network-instance summary" || true)"
for ni in mac-vrf-ixr-a1 mac-vrf-ixr-a2 mac-vrf-ixr-b1 mac-vrf-ixr-b2; do
  if echo "${agg_ni}" | grep -E -q "${ni}.*mac-vrf.*up"; then
    pass "agg1: ${ni} oper-state up"
  else
    fail "agg1: ${ni} NOT up"
  fi
done

agg_mtu="$(srl_cmd agg1 "info from state interface ethernet-1/1 mtu" || true)"
if echo "${agg_mtu}" | grep -q "9212"; then
  pass "agg1: underlay trunk ethernet-1/1 MTU 9212 verified"
else
  fail "agg1: underlay trunk ethernet-1/1 MTU 9212 NOT set"
fi

# ============================================================================
# 3. IS-IS Level-2 & SR-ISIS Underlay (All 6 SP Routers)
# ============================================================================
log_section "3. IS-IS Level-2 + SR-ISIS Underlay (SIDs 16011/12/31/32/41/42)"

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

  tt_cnt=0
  for _ in $(seq 1 15); do
    tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol isis" || true)"
    tt_cnt="$(echo "${tt_out}" | grep -cE "10\.255\.0\.(11|12|31|32|41|42)/32" || true)"
    if [[ "${tt_cnt}" -ge 5 ]]; then
      break
    fi
    sleep 2
  done
  if [[ "${tt_cnt}" -ge 5 ]]; then
    pass "${n}: SR-ISIS tunnel-table populated (${tt_cnt} remote PE tunnels)"
  else
    fail "${n}: SR-ISIS tunnel-table incomplete (${tt_cnt}/5 remote PE tunnels)"
  fi
done

# ============================================================================
# 4. iBGP EVPN Route Reflection (sr1a & sr1b RRs <-> 4x IXR-e2n PEs)
# ============================================================================
log_section "4. iBGP EVPN Route Reflection (AS 65000)"

declare -A EXPECTED_BGP=(
  [sr1a]=5
  [sr1b]=5
  [ixr-a1]=2
  [ixr-a2]=2
  [ixr-b1]=2
  [ixr-b2]=2
)

for n in "${SP_NODES[@]}"; do
  est=0
  for _ in $(seq 1 25); do
    bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
    est="$(echo "${bgp_out}" | grep -cE "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9dhms]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
    if [[ "${est}" -ge "${EXPECTED_BGP[${n}]}" ]]; then
      break
    fi
    sleep 2
  done
  if [[ "${est}" -ge "${EXPECTED_BGP[${n}]}" ]]; then
    pass "${n}: iBGP EVPN sessions Established (${est}/${EXPECTED_BGP[${n}]})"
  else
    fail "${n}: iBGP EVPN sessions Established (${est}/${EXPECTED_BGP[${n}]})"
  fi
done

# ============================================================================
# 5. Headend All-Active ESIs, LACP bond0 & Pure L2 EVPN E-LAN Services
# ============================================================================
log_section "5. Colocated LACP bond0, ESI-CUSTA/B-COLO & Pure L2 VPLS Services"

for colo in "${COLO_NODES[@]}"; do
  ports=0
  for _ in $(seq 1 15); do
    ports="$(bond_active_ports "${colo}")"
    if [[ "${ports}" == "2" ]]; then
      break
    fi
    sleep 1
  done
  b_out="$(linux_cmd "${colo}" "cat /proc/net/bonding/bond0" || true)"
  if [[ "${ports}" == "2" ]] && echo "${b_out}" | grep -q "802.3ad" && echo "${b_out}" | grep -q "MII Status: up"; then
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

  og_out="$(sros_cmd "${n}" "show service oper-group \"CORE-EVPN\"" || true)"
  if echo "${og_out}" | grep -E -q "Oper Status[[:space:]]*:[[:space:]]*up"; then
    pass "${n}: oper-group CORE-EVPN Oper Status up"
  else
    fail "${n}: oper-group CORE-EVPN NOT up"
  fi

  vpls_out="$(sros_cmd "${n}" "show service service-using vpls" || true)"
  if echo "${vpls_out}" | grep -E -q "^10100[[:space:]]+VPLS.*Up[[:space:]]+Up"; then
    pass "${n}: Reference VPLS-100 (10100) Up/Up"
  else
    fail "${n}: Reference VPLS-100 (10100) NOT Up/Up"
  fi

  if [[ "${MODE}" == "baseline" ]]; then
    if ! echo "${vpls_out}" | grep -E -q "^10200[[:space:]]+VPLS"; then
      pass "${n}: VPLS-200 (10200) intentionally unconfigured in baseline"
    else
      fail "${n}: VPLS-200 (10200) should NOT exist in baseline"
    fi
  else
    if echo "${vpls_out}" | grep -E -q "^10200[[:space:]]+VPLS.*Up[[:space:]]+Up"; then
      pass "${n}: VPLS-200 (10200) Up/Up"
    else
      fail "${n}: VPLS-200 (10200) NOT Up/Up"
    fi
  fi

  vprn_out="$(sros_cmd "${n}" "show service service-using vprn" || true)"
  if echo "${vprn_out}" | grep -E -q "No Matching Entries|Matching Services : 0"; then
    pass "${n}: Pure L2 E-LAN confirmed (0 VPRN services configured)"
  else
    fail "${n}: Unexpected VPRN service present in pure L2 Lab 5"
  fi
done

for n in ixr-a1 ixr-a2; do
  vpls_out="$(sros_cmd "${n}" "show service service-using vpls" || true)"
  if echo "${vpls_out}" | grep -E -q "^10100[[:space:]]+VPLS.*Up[[:space:]]+Up"; then
    pass "${n}: Reference VPLS-100 (10100) Up/Up"
  else
    fail "${n}: Reference VPLS-100 (10100) NOT Up/Up"
  fi
done

for n in ixr-b1 ixr-b2; do
  vpls_out="$(sros_cmd "${n}" "show service service-using vpls" || true)"
  if [[ "${MODE}" == "baseline" ]]; then
    if ! echo "${vpls_out}" | grep -E -q "^10200[[:space:]]+VPLS"; then
      pass "${n}: VPLS-200 (10200) intentionally unconfigured in baseline"
    else
      fail "${n}: VPLS-200 (10200) should NOT exist in baseline"
    fi
  else
    if echo "${vpls_out}" | grep -E -q "^10200[[:space:]]+VPLS.*Up[[:space:]]+Up"; then
      pass "${n}: VPLS-200 (10200) Up/Up"
    else
      fail "${n}: VPLS-200 (10200) NOT Up/Up"
    fi
  fi
done

# Type-3 IMET checks (retry briefly for BGP EVPN route reflection convergence)
sr1a_imet_v100=0
for _ in $(seq 1 15); do
  sr1a_imet="$(sros_cmd sr1a "show router bgp routes evpn incl-mcast" || true)"
  if echo "${sr1a_imet}" | grep -q "10.255.0.12" && echo "${sr1a_imet}" | grep -q "10.255.0.31" && echo "${sr1a_imet}" | grep -q "10.255.0.32"; then
    sr1a_imet_v100=1
    break
  fi
  sleep 2
done
if [[ "${sr1a_imet_v100}" -eq 1 ]]; then
  pass "sr1a: EVPN Type-3 IMET routes populated for VPLS-100 (sr1b + ixr-a1/a2)"
else
  fail "sr1a: EVPN Type-3 IMET routes missing for VPLS-100"
fi

ixra1_imet_v100=0
for _ in $(seq 1 15); do
  ixra1_imet="$(sros_cmd ixr-a1 "show router bgp routes evpn incl-mcast" || true)"
  if echo "${ixra1_imet}" | grep -q "10.255.0.11" && echo "${ixra1_imet}" | grep -q "10.255.0.12" && echo "${ixra1_imet}" | grep -q "10.255.0.32"; then
    ixra1_imet_v100=1
    break
  fi
  sleep 2
done
if [[ "${ixra1_imet_v100}" -eq 1 ]]; then
  pass "ixr-a1: EVPN Type-3 IMET routes populated for VPLS-100 (sr1a + sr1b + ixr-a2)"
else
  fail "ixr-a1: EVPN Type-3 IMET routes missing for VPLS-100"
fi

if [[ "${MODE}" == "full" ]]; then
  sr1a_imet_v200=0
  for _ in $(seq 1 15); do
    if echo "${sr1a_imet}" | grep -q "10.255.0.41" && echo "${sr1a_imet}" | grep -q "10.255.0.42"; then
      sr1a_imet_v200=1
      break
    fi
    sleep 2
    sr1a_imet="$(sros_cmd sr1a "show router bgp routes evpn incl-mcast" || true)"
  done
  if [[ "${sr1a_imet_v200}" -eq 1 ]]; then
    pass "sr1a: EVPN Type-3 IMET routes populated for VPLS-200 (ixr-b1/b2)"
  else
    fail "sr1a: EVPN Type-3 IMET routes missing for VPLS-200"
  fi

  ixrb1_imet_v200=0
  for _ in $(seq 1 15); do
    ixrb1_imet="$(sros_cmd ixr-b1 "show router bgp routes evpn incl-mcast" || true)"
    if echo "${ixrb1_imet}" | grep -q "10.255.0.11" && echo "${ixrb1_imet}" | grep -q "10.255.0.12" && echo "${ixrb1_imet}" | grep -q "10.255.0.42"; then
      ixrb1_imet_v200=1
      break
    fi
    sleep 2
  done
  if [[ "${ixrb1_imet_v200}" -eq 1 ]]; then
    pass "ixr-b1: EVPN Type-3 IMET routes populated for VPLS-200 (sr1a + sr1b + ixr-b2)"
  else
    fail "ixr-b1: EVPN Type-3 IMET routes missing for VPLS-200"
  fi

  # Designated Forwarder (DF) election on ESI-CUSTB-COLO for EVI 200
  sr1a_is_df=0
  sr1b_is_df=0
  for _ in $(seq 1 10); do
    df_sr1a="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\" evi 200" || true)"
    df_sr1b="$(sros_cmd sr1b "show service system bgp-evpn ethernet-segment name \"ESI-CUSTB-COLO\" evi 200" || true)"
    sr1a_is_df=0
    sr1b_is_df=0
    if echo "${df_sr1a}" | grep -E -qi "(^|[[:space:]])200[[:space:]].*(yes|[^-]DF)([[:space:]]|$)"; then
      sr1a_is_df=1
    fi
    if echo "${df_sr1b}" | grep -E -qi "(^|[[:space:]])200[[:space:]].*(yes|[^-]DF)([[:space:]]|$)"; then
      sr1b_is_df=1
    fi
    if [[ $((sr1a_is_df + sr1b_is_df)) -eq 1 ]]; then
      break
    fi
    sleep 2
  done
  if [[ $((sr1a_is_df + sr1b_is_df)) -eq 1 ]]; then
    df_winner=$([[ "${sr1a_is_df}" -eq 1 ]] && echo "sr1a" || echo "sr1b")
    pass "ESI-CUSTB-COLO EVI 200 DF election active (single DF elected: ${df_winner})"
  else
    fail "ESI-CUSTB-COLO EVI 200 DF election invalid (sr1a_df=${sr1a_is_df}, sr1b_df=${sr1b_is_df})"
  fi
fi

# ============================================================================
# 6. Pure L2 Broadcast Domain, Loopback Routing, EVPN Type-2 MAC & Isolation
# ============================================================================
log_section "6. Customer Full-Mesh L2 Broadcast Domain, Loopbacks & Tenant Isolation"

# Customer A (Reference — always verified in both baseline and full modes)
for pair in \
  "ce-a1:10.10.0.12:" \
  "ce-a1:10.10.0.10:" \
  "ce-a2:10.10.0.10:" \
  "custA-colo:10.10.0.11:" \
  "custA-colo:10.10.0.12:" \
  "ce-a1:10.10.12.1:10.10.11.1" \
  "ce-a1:10.10.10.1:10.10.11.1" \
  "ce-a2:10.10.10.1:10.10.12.1" \
  "custA-colo:10.10.11.1:10.10.10.1" \
  "custA-colo:10.10.12.1:10.10.10.1"; do
  IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
  label="${src_node} -> ${dst_ip}${src_ip:+ (src ${src_ip})}"
  if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
    pass "Cust-A L2 E-LAN (ref): ${label} = 0% loss"
  else
    fail "Cust-A L2 E-LAN (ref): ${label} FAILED"
  fi
done

for n in sr1a sr1b ixr-a1; do
  mac_out="$(sros_cmd "${n}" "show router bgp routes evpn mac" || true)"
  if echo "${mac_out}" | grep -E -q "65000:(1011|1012|1031|1032)"; then
    pass "${n}: Cust-A EVPN Type-2 MAC routes learned across SR-ISIS fabric"
  else
    fail "${n}: Cust-A EVPN Type-2 MAC routes missing"
  fi
done

if [[ "${MODE}" == "baseline" ]]; then
  for check in \
    "ce-b1:10.20.0.11/24" "ce-b1:10.20.11.1/32" \
    "ce-b2:10.20.0.12/24" "ce-b2:10.20.12.1/32" \
    "custB-colo:10.20.0.10/24" "custB-colo:10.20.10.1/32"; do
    node="${check%%:*}"
    addr="${check##*:}"
    if linux_cmd "${node}" "ip -br addr show" | grep -q "${addr}"; then
      pass "FRR ${node} has pre-configured address ${addr}"
    else
      fail "FRR ${node} missing expected address ${addr}"
    fi
  done

  for pair in \
    "ce-b1:10.20.0.10:" \
    "ce-b1:10.20.0.12:" \
    "ce-b2:10.20.0.10:" \
    "custB-colo:10.20.0.11:"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    if frr_ping_fails "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "Baseline: Cust-B ${src_node} -> ${dst_ip} fails before VPLS-200 provisioning"
    else
      fail "Baseline: Cust-B ${src_node} -> ${dst_ip} UNEXPECTEDLY succeeded!"
    fi
  done
else
  # Customer B (10.20.0.0/24 + loopbacks 10.20.10/11/12.1)
  for pair in \
    "ce-b1:10.20.0.12:" \
    "ce-b2:10.20.0.11:" \
    "ce-b1:10.20.0.10:" \
    "ce-b2:10.20.0.10:" \
    "custB-colo:10.20.0.11:" \
    "custB-colo:10.20.0.12:" \
    "ce-b1:10.20.12.1:10.20.11.1" \
    "ce-b2:10.20.11.1:10.20.12.1" \
    "ce-b1:10.20.10.1:10.20.11.1" \
    "ce-b2:10.20.10.1:10.20.12.1" \
    "custB-colo:10.20.11.1:10.20.10.1" \
    "custB-colo:10.20.12.1:10.20.10.1"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    label="${src_node} -> ${dst_ip}${src_ip:+ (src ${src_ip})}"
    if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "Cust-B L2 E-LAN: ${label} = 0% loss"
    else
      fail "Cust-B L2 E-LAN: ${label} FAILED"
    fi
  done

  # EVPN Type-2 MAC routes populated for VPLS-200 across Headend & remote IXR-e2n PEs
  for n in sr1a sr1b ixr-b1 ixr-b2; do
    mac_out="$(sros_cmd "${n}" "show router bgp routes evpn mac" || true)"
    if echo "${mac_out}" | grep -E -q "65000:(2011|2012|2041|2042)"; then
      pass "${n}: Cust-B EVPN Type-2 MAC routes learned across SR-ISIS fabric"
    else
      fail "${n}: Cust-B EVPN Type-2 MAC routes missing"
    fi
  done

  # Strict Customer A <-> Customer B Isolation
  if frr_ping_fails ce-a1 "10.20.0.11" && frr_ping_fails ce-a1 "10.20.0.10" && \
     frr_ping_fails ce-b1 "10.10.0.11" && frr_ping_fails ce-b1 "10.10.0.10"; then
    pass "Tenant isolation: Customer A <-> Customer B traffic strictly blocked"
  else
    fail "Tenant isolation BREACH between Customer A and Customer B!"
  fi

  arp_a="$(linux_cmd custA-colo "ip neigh show dev bond0" || true)"
  arp_b="$(linux_cmd custB-colo "ip neigh show dev bond0" || true)"
  if ! echo "${arp_a}" | grep -q "^10\.20\." && ! echo "${arp_b}" | grep -q "^10\.10\."; then
    pass "Broadcast-domain isolation: clean ARP tables on custA-colo & custB-colo"
  else
    fail "Broadcast-domain isolation: cross-tenant ARP detected!"
  fi
fi

# ============================================================================
# 7. Optional Failover Test (--failover): sr1a Colo Ports 1/1/c3/1 & 1/1/c4/1 Shut
# ============================================================================
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  log_section "7. Headend Colo ESI Failover (sr1a 1/1/c3/1 & 1/1/c4/1 Shut -> sr1b)"

  info "Shutting sr1a colo ports 1/1/c3/1 (custA-colo) & 1/1/c4/1 (custB-colo)..."
  FAILOVER_SHUT=1
  sros_cfg sr1a "port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable" >/dev/null

  # Wait for fast LACP (~6-8s on virtual veths) & EVPN Type-1 AD-per-ES withdrawal
  for _ in $(seq 1 20); do
    pa="$(bond_active_ports custA-colo)"
    pb="$(bond_active_ports custB-colo)"
    if [[ "${pa}" == "1" ]] && [[ "${pb}" == "1" ]]; then
      break
    fi
    sleep 1
  done
  sleep 2

  sr1a_es_fo="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment" || true)"
  sr1b_es_fo="$(sros_cmd sr1b "show service system bgp-evpn ethernet-segment" || true)"
  if echo "${sr1a_es_fo}" | grep -E -q "ESI-CUSTA-COLO.*Down" && \
     echo "${sr1a_es_fo}" | grep -E -q "ESI-CUSTB-COLO.*Down" && \
     echo "${sr1b_es_fo}" | grep -E -q "ESI-CUSTA-COLO.*Enabled[[:space:]]+Up" && \
     echo "${sr1b_es_fo}" | grep -E -q "ESI-CUSTB-COLO.*Enabled[[:space:]]+Up"; then
    pass "ESI failover state: sr1a ESIs Down while sr1b ESI-CUSTA/B-COLO stay Up"
  else
    fail "ESI failover state check failed on sr1a/sr1b"
  fi

  if [[ "$(bond_active_ports custA-colo)" == "1" ]] && [[ "$(bond_active_ports custB-colo)" == "1" ]]; then
    pass "custA-colo & custB-colo bond0 converged cleanly to 1 active link (sr1b)"
  else
    fail "custA-colo/custB-colo bond0 did not converge to 1 active link"
  fi

  # Warm up MAC path on surviving PE sr1b then verify 0% loss across all 4 remote CEs
  linux_cmd custA-colo "ping -c 1 -W 1 10.10.0.11 >/dev/null 2>&1 || true"
  linux_cmd custB-colo "ping -c 1 -W 1 10.20.0.11 >/dev/null 2>&1 || true"

  for pair in \
    "ce-a1:10.10.0.10:" \
    "ce-a2:10.10.0.10:" \
    "ce-a1:10.10.10.1:10.10.11.1" \
    "ce-a2:10.10.10.1:10.10.12.1" \
    "ce-b1:10.20.0.10:" \
    "ce-b2:10.20.0.10:" \
    "ce-b1:10.20.10.1:10.20.11.1" \
    "ce-b2:10.20.10.1:10.20.12.1"; do
    IFS=':' read -r src_node dst_ip src_ip <<< "${pair}"
    label="${src_node} -> ${dst_ip}${src_ip:+ (src ${src_ip})}"
    if frr_ping_ok "${src_node}" "${dst_ip}" "${src_ip}"; then
      pass "Failover 0% loss via sr1b: ${label}"
    else
      fail "Failover FAILED via sr1b: ${label}"
    fi
  done

  info "Restoring sr1a colo ports 1/1/c3/1 & 1/1/c4/1..."
  sros_cfg sr1a "port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable" >/dev/null
  FAILOVER_SHUT=0

  rec_ok=0
  for _ in $(seq 1 25); do
    pa="$(bond_active_ports custA-colo)"
    pb="$(bond_active_ports custB-colo)"
    sr1a_es_rec="$(sros_cmd sr1a "show service system bgp-evpn ethernet-segment" || true)"
    if [[ "${pa}" == "2" ]] && [[ "${pb}" == "2" ]] && \
       echo "${sr1a_es_rec}" | grep -E -q "ESI-CUSTA-COLO.*Enabled[[:space:]]+Up" && \
       echo "${sr1a_es_rec}" | grep -E -q "ESI-CUSTB-COLO.*Enabled[[:space:]]+Up"; then
      rec_ok=1
      break
    fi
    sleep 2
  done

  if [[ "${rec_ok}" -eq 1 ]]; then
    pass "Recovery OK: sr1a ESI-CUSTA/B-COLO Up/allActive & custA/B-colo bond0 back to 2 active links"
  else
    fail "Recovery FAILED: sr1a ESIs or bond0 did not return to dual-active"
  fi

  if frr_ping_ok ce-a1 "10.10.10.1" "10.10.11.1" && frr_ping_ok ce-b2 "10.20.10.1" "10.20.12.1"; then
    pass "Post-recovery pings 0% loss for Customer A & Customer B"
  else
    fail "Post-recovery pings FAILED"
  fi
fi

# ============================================================================
# Summary
# ============================================================================
log_section "Verification Summary (${LAB_NAME} — ${MODE}$([[ "${RUN_FAILOVER}" -eq 1 ]] && echo " + failover" || true))"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 5 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 5 (${MODE}) verification checks PASSED!${NC}"
exit 0
