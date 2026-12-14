#!/usr/bin/env bash
# End-to-end verification suite for Lab 3:
#   SR-MPLS Underlay (IS-IS L2 + SR-ISIS) & Basic EVPN-VPWS (RFC 8214)
#
# Usage:
#   ./scripts/verify.sh             Full completion grade (Customer A + Customer B)
#   ./scripts/verify.sh --baseline  Baseline check (Customer A working, Customer B unconfigured)
set -euo pipefail

MODE="full"
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline]"
      echo "  (default)    Full completion check: SR-MPLS underlay, iBGP EVPN, Customer A + Customer B"
      echo "  --baseline   Baseline check: Customer A working, Customer B PE underlay/services unconfigured"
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
TOPO_FILE="${LAB_DIR}/lab03-sr-mpls-evpn-vpws.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab03-sr-mpls-evpn-vpws")"
LAB_NAME="${LAB_NAME:-lab03-sr-mpls-evpn-vpws}"

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

HEADEND_NODES=(sr1a sr1b)
IXR_REF_NODES=(ixr-a1 ixr-a2)
IXR_BUILD_NODES=(ixr-b1 ixr-b2)
IXR_NODES=(ixr-a1 ixr-a2 ixr-b1 ixr-b2)
SP_ROUTERS=(sr1a sr1b ixr-a1 ixr-a2 ixr-b1 ixr-b2)
COLO_NODES=(custA-colo custB-colo)
CE_NODES=(ce-a1 ce-a2 ce-b1 ce-b2)
ALL_NODES=(sr1a sr1b agg1 ixr-a1 ixr-a2 ixr-b1 ixr-b2 custA-colo custB-colo ce-a1 ce-a2 ce-b1 ce-b2)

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
  for _ in 1 2; do
    if [[ -n "${src}" ]]; then
      docker exec "$(cname "${node}")" ping -c 1 -W 2 -I "${src}" "${dst}" >/dev/null 2>&1 || true
      out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 -I "${src}" "${dst}" 2>&1 || true)"
    else
      docker exec "$(cname "${node}")" ping -c 1 -W 2 "${dst}" >/dev/null 2>&1 || true
      out="$(docker exec "$(cname "${node}")" ping -c 3 -W 2 "${dst}" 2>&1 || true)"
    fi
    if echo "${out}" | grep -qE "3 packets transmitted, 3 (packets )?received, 0(\.0+)?% packet loss"; then
      return 0
    fi
    sleep 2
  done
  return 1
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

info "Running Lab 3 verification in mode: ${MODE}"

# ----------------------------------------------------------------------------
# 1. Container Health & SR OS Hardware Checks (All 13 Nodes)
# ----------------------------------------------------------------------------
log_section "1. Container Health & SR OS Hardware Checks (All 13 Nodes)"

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
# 2. SP L2 Transport Mux (agg1): MTU 9212 & 4x Per-Site Underlay MAC-VRFs
# ----------------------------------------------------------------------------
log_section "2. SP L2 Transport Mux (agg1): MTU 9212 & Per-Site Underlay MAC-VRFs"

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

for mvrf in mac-vrf-ixr-a1 mac-vrf-ixr-a2 mac-vrf-ixr-b1 mac-vrf-ixr-b2; do
  mv_out="$(srl_cmd agg1 "info from state network-instance ${mvrf} oper-state" || true)"
  if echo "${mv_out}" | grep -q "oper-state up"; then
    pass "agg1: ${mvrf} is oper-state up"
  else
    fail "agg1: ${mvrf} is NOT oper-state up"
  fi
done

# ----------------------------------------------------------------------------
# 3. SR-MPLS Underlay: IS-IS Level-2 & SR-ISIS Prefix-SIDs
# ----------------------------------------------------------------------------
log_section "3. SR-MPLS Underlay: IS-IS Level-2 & SR-ISIS Prefix-SIDs"

REF_SIDS=(
  "10.0.0.1:101:sr1a"
  "10.0.0.2:102:sr1b"
  "10.0.0.11:111:ixr-a1"
  "10.0.0.12:112:ixr-a2"
)

ALL_SIDS=(
  "10.0.0.1:101:sr1a"
  "10.0.0.2:102:sr1b"
  "10.0.0.11:111:ixr-a1"
  "10.0.0.12:112:ixr-a2"
  "10.0.0.21:121:ixr-b1"
  "10.0.0.22:122:ixr-b2"
)

if [[ "${MODE}" == "baseline" ]]; then
  for n in sr1a sr1b ixr-a1 ixr-a2; do
    expected_adj=1
    if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
      expected_adj=2
    fi

    up_cnt=0
    for _ in $(seq 1 20); do
      isis_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
      up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
      if [[ "${up_cnt}" -eq "${expected_adj}" ]]; then
        break
      fi
      sleep 2
    done
    if [[ "${up_cnt}" -eq "${expected_adj}" ]]; then
      pass "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj} in baseline)"
    else
      fail "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj} in baseline)"
    fi

    missing=()
    for _ in $(seq 1 15); do
      psid_out="$(sros_cmd "${n}" "show router isis prefix-sids" || true)"
      tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol isis" || true)"
      missing=()
      for pair in "${REF_SIDS[@]}"; do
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
        break
      fi
      sleep 2
    done
    if [[ "${#missing[@]}" -eq 0 ]] && \
       ! echo "${psid_out}" | grep -E -q "^10\.0\.0\.2[12]/32"; then
      pass "${n}: all 4 baseline SR-ISIS Prefix-SIDs (16101/102/111/112) & 3 tunnels present; ixr-b1/b2 absent"
    else
      fail "${n}: baseline SR-ISIS state mismatch (missing: ${missing[*]:-none})"
    fi
  done

  for entry in "ixr-b1:10.0.0.21:10.255.3.1" "ixr-b2:10.0.0.22:10.255.4.1"; do
    IFS=':' read -r ixr sys_ip link_ip <<< "${entry}"
    if_out="$(sros_cmd "${ixr}" "show router interface" || true)"
    isis_out="$(sros_cmd "${ixr}" "show router isis adjacency" || true)"
    up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
    if echo "${if_out}" | grep -q "${sys_ip}/32" && \
       echo "${if_out}" | grep -q "${link_ip}/31" && \
       [[ "${up_cnt}" -eq 0 ]]; then
      pass "${ixr}: base interfaces (${sys_ip}/32, ${link_ip}/31) UP and IS-IS intentionally unconfigured"
    else
      fail "${ixr}: expected base interfaces UP and zero IS-IS adjacencies in baseline"
    fi
  done
else
  for n in "${SP_ROUTERS[@]}"; do
    expected_adj=1
    if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
      expected_adj=3
    fi

    up_cnt=0
    for _ in $(seq 1 20); do
      isis_out="$(sros_cmd "${n}" "show router isis adjacency" || true)"
      up_cnt="$(echo "${isis_out}" | grep -E -c "[[:space:]]L2[[:space:]]+Up[[:space:]]" || true)"
      if [[ "${up_cnt}" -ge "${expected_adj}" ]]; then
        break
      fi
      sleep 2
    done
    if [[ "${up_cnt}" -ge "${expected_adj}" ]]; then
      pass "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj})"
    else
      fail "${n}: IS-IS L2 Up adjacencies = ${up_cnt} (expected ${expected_adj})"
    fi

    missing=()
    for _ in $(seq 1 15); do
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
        break
      fi
      sleep 2
    done
    if [[ "${#missing[@]}" -eq 0 ]]; then
      pass "${n}: all 6 SR-ISIS Prefix-SIDs (16101/102/111/112/121/122) & 5 remote SR-ISIS tunnels present"
    else
      fail "${n}: Missing SR-ISIS state: ${missing[*]}"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 4. Overlay Control Plane: iBGP EVPN Route Reflection (AS 65000)
# ----------------------------------------------------------------------------
log_section "4. Overlay Control Plane: iBGP EVPN Route Reflection (AS 65000)"

if [[ "${MODE}" == "baseline" ]]; then
  for n in sr1a sr1b ixr-a1 ixr-a2; do
    expected_bgp=2
    if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
      expected_bgp=3
    fi
    est_cnt=0
    for _ in $(seq 1 25); do
      bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
      est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
      if [[ "${est_cnt}" -eq "${expected_bgp}" ]]; then
        break
      fi
      sleep 2
    done
    if [[ "${est_cnt}" -eq "${expected_bgp}" ]]; then
      pass "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp} in baseline)"
    else
      fail "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp} in baseline)"
    fi
  done

  for ixr in "${IXR_BUILD_NODES[@]}"; do
    bgp_out="$(sros_cmd "${ixr}" "show router bgp summary family evpn" || true)"
    est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
    if [[ "${est_cnt}" -eq 0 ]]; then
      pass "${ixr}: iBGP EVPN intentionally unconfigured in baseline"
    else
      fail "${ixr}: expected 0 Established iBGP EVPN peers in baseline (got ${est_cnt})"
    fi
  done
else
  for n in "${SP_ROUTERS[@]}"; do
    expected_bgp=2
    if [[ "${n}" == "sr1a" || "${n}" == "sr1b" ]]; then
      expected_bgp=5
    fi
    est_cnt=0
    for _ in $(seq 1 25); do
      bgp_out="$(sros_cmd "${n}" "show router bgp summary family evpn" || true)"
      est_cnt="$(echo "${bgp_out}" | grep -E -c "65000[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+[^[:space:]]+[[:space:]]+[0-9]+/[0-9]+/[0-9]+" || true)"
      if [[ "${est_cnt}" -ge "${expected_bgp}" ]]; then
        break
      fi
      sleep 2
    done
    if [[ "${est_cnt}" -ge "${expected_bgp}" ]]; then
      pass "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp})"
    else
      fail "${n}: iBGP EVPN Established peers = ${est_cnt} (expected ${expected_bgp})"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 5. RFC 8214 EVPN-VPWS Services & Single-Homed Colo Trunks
# ----------------------------------------------------------------------------
log_section "5. RFC 8214 EVPN-VPWS Services & Single-Homed Colo Trunks"

# Single-homed colo FRR trunks (no LACP/bond0)
for entry in "custA-colo:10.10.1.1/30:10.10.2.1/30:10.10.10.1/32" "custB-colo:10.20.1.1/30:10.20.2.1/30:10.20.10.1/32"; do
  IFS=':' read -r cnode ip11 ip12 loip <<< "${entry}"
  addr_out="$(docker exec "$(cname "${cnode}")" ip -br addr show 2>/dev/null || true)"
  if echo "${addr_out}" | grep -q "${ip11}" && \
     echo "${addr_out}" | grep -q "${ip12}" && \
     echo "${addr_out}" | grep -q "${loip}" && \
     ! docker exec "$(cname "${cnode}")" test -e /proc/net/bonding/bond0 2>/dev/null; then
    pass "${cnode}: single-homed 802.1Q trunk eth1.11/eth1.12 & loopback UP (no bond0/LACP)"
  else
    fail "${cnode}: single-homed trunk or loopback check failed"
  fi
done

# Customer A (Reference — always Up/Up; retry briefly for EVPN-VPWS Type-1 AD convergence)
sr1a_ep_ok=0
for _ in $(seq 1 20); do
  sr1a_svc="$(sros_cmd sr1a "show service service-using" || true)"
  sr1a_sap="$(sros_cmd sr1a "show service sap-using" || true)"
  if echo "${sr1a_svc}" | grep -E -q "^101[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${sr1a_svc}" | grep -E -q "^102[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
     echo "${sr1a_sap}" | grep -E -q "^1/1/c3/1:11[[:space:]]+101.*Up[[:space:]]+Up" && \
     echo "${sr1a_sap}" | grep -E -q "^1/1/c3/1:12[[:space:]]+102.*Up[[:space:]]+Up"; then
    sr1a_ep_ok=1
    break
  fi
  sleep 2
done
if [[ "${sr1a_ep_ok}" -eq 1 ]]; then
  pass "sr1a: Reference Cust-A EVPN-VPWS Epipes 101 & 102 and colo SAPs 1/1/c3/1:11,12 are Up/Up"
else
  fail "sr1a: Reference Cust-A EVPN-VPWS Epipes 101/102 or SAPs not Up/Up"
fi

for entry in "ixr-a1:101:10.0.0.1" "ixr-a2:102:10.0.0.1"; do
  IFS=':' read -r ixr sid headend_ip <<< "${entry}"
  ep_ok=0
  for _ in $(seq 1 20); do
    svc_out="$(sros_cmd "${ixr}" "show service service-using" || true)"
    evpn_out="$(sros_cmd "${ixr}" "show service id ${sid} evpn-mpls" || true)"
    if echo "${svc_out}" | grep -E -q "^${sid}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
       echo "${evpn_out}" | grep -q "${headend_ip}" && \
       echo "${evpn_out}" | grep -E -q "isis:[0-9]+"; then
      ep_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${ep_ok}" -eq 1 ]]; then
    pass "${ixr}: Reference Epipe ${sid} Up/Up with EVPN-MPLS binding to sr1a (${headend_ip}) over SR-ISIS"
  else
    fail "${ixr}: Reference Epipe ${sid} or SR-ISIS EVPN-MPLS binding to ${headend_ip} failed"
  fi
done

# Customer B (Baseline vs Full)
sr1b_p3="$(sros_cmd sr1b "show port 1/1/c3/1" || true)"
if echo "${sr1b_p3}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
   echo "${sr1b_p3}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*access" && \
   echo "${sr1b_p3}" | grep -E -qi "Encap Type[[:space:]]*:[[:space:]]*(802\.1q|q-tag)"; then
  pass "sr1b: Port 1/1/c3/1 (custB-colo single-homed trunk) is up (access / 802.1q)"
else
  fail "sr1b: Port 1/1/c3/1 (custB-colo trunk) state/mode/encap check failed"
fi

if [[ "${MODE}" == "baseline" ]]; then
  sr1b_svc="$(sros_cmd sr1b "show service service-using" || true)"
  if ! echo "${sr1b_svc}" | grep -E -q "^20[12][[:space:]]+Epipe"; then
    pass "sr1b: Customer B Epipes 201 & 202 are intentionally unconfigured in baseline"
  else
    fail "sr1b: Customer B Epipes 201/202 should NOT exist in baseline"
  fi

  for ixr in "${IXR_BUILD_NODES[@]}"; do
    ixr_svc="$(sros_cmd "${ixr}" "show service service-using" || true)"
    if ! echo "${ixr_svc}" | grep -E -q "^20[12][[:space:]]+Epipe"; then
      pass "${ixr}: Customer B EVPN-VPWS Epipe is intentionally unconfigured in baseline"
    else
      fail "${ixr}: expected no Customer B Epipe in baseline"
    fi
  done
else
  sr1b_ep_ok=0
  for _ in $(seq 1 20); do
    sr1b_svc="$(sros_cmd sr1b "show service service-using" || true)"
    sr1b_sap="$(sros_cmd sr1b "show service sap-using" || true)"
    if echo "${sr1b_svc}" | grep -E -q "^201[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
       echo "${sr1b_svc}" | grep -E -q "^202[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
       echo "${sr1b_sap}" | grep -E -q "^1/1/c3/1:11[[:space:]]+201.*Up[[:space:]]+Up" && \
       echo "${sr1b_sap}" | grep -E -q "^1/1/c3/1:12[[:space:]]+202.*Up[[:space:]]+Up"; then
      sr1b_ep_ok=1
      break
    fi
    sleep 2
  done
  if [[ "${sr1b_ep_ok}" -eq 1 ]]; then
    pass "sr1b: Customer B EVPN-VPWS Epipes 201 & 202 and colo SAPs 1/1/c3/1:11,12 are Up/Up"
  else
    fail "sr1b: Customer B EVPN-VPWS Epipes 201/202 or SAPs not Up/Up"
  fi

  for entry in "ixr-b1:201:10.0.0.2" "ixr-b2:202:10.0.0.2"; do
    IFS=':' read -r ixr sid headend_ip <<< "${entry}"
    ep_ok=0
    for _ in $(seq 1 20); do
      svc_out="$(sros_cmd "${ixr}" "show service service-using" || true)"
      evpn_out="$(sros_cmd "${ixr}" "show service id ${sid} evpn-mpls" || true)"
      if echo "${svc_out}" | grep -E -q "^${sid}[[:space:]]+Epipe[[:space:]]+Up[[:space:]]+Up" && \
         echo "${evpn_out}" | grep -q "${headend_ip}" && \
         echo "${evpn_out}" | grep -E -q "isis:[0-9]+"; then
        ep_ok=1
        break
      fi
      sleep 2
    done
    if [[ "${ep_ok}" -eq 1 ]]; then
      pass "${ixr}: Epipe ${sid} Up/Up with EVPN-MPLS binding to sr1b (${headend_ip}) over SR-ISIS"
    else
      fail "${ixr}: Epipe ${sid} or SR-ISIS EVPN-MPLS binding to ${headend_ip} failed"
    fi
  done
fi

# ----------------------------------------------------------------------------
# 6. End-to-End Customer Data-Plane Connectivity & Tenant Isolation
# ----------------------------------------------------------------------------
log_section "6. End-to-End Customer Data-Plane Connectivity & Tenant Isolation"

declare -a CUSTA_PINGS=(
  "ce-a1:10.10.1.1::Cust-A Site 1 transit (ce-a1 -> custA-colo eth1.11)"
  "ce-a2:10.10.2.1::Cust-A Site 2 transit (ce-a2 -> custA-colo eth1.12 via sr1b->sr1a SR-MPLS)"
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
  for check in \
    "ce-b1:10.20.1.2/30" "ce-b1:10.20.11.1/32" \
    "ce-b2:10.20.2.2/30" "ce-b2:10.20.12.1/32"; do
    node="${check%%:*}"
    addr="${check##*:}"
    if docker exec "$(cname "${node}")" ip -br addr show 2>/dev/null | grep -q "${addr}"; then
      pass "FRR ${node} has pre-configured address ${addr}"
    else
      fail "FRR ${node} missing expected address ${addr}"
    fi
  done

  declare -a CUSTB_BASELINE_FAIL=(
    "ce-b1:10.20.1.1::Baseline: Cust-B Site 1 transit fails before provisioning (ce-b1 -> custB-colo)"
    "ce-b2:10.20.2.1::Baseline: Cust-B Site 2 transit fails before provisioning (ce-b2 -> custB-colo)"
    "ce-b1:10.20.10.1:10.20.11.1:Baseline: Cust-B Site 1 loopback fails before provisioning"
    "ce-b2:10.20.10.1:10.20.12.1:Baseline: Cust-B Site 2 loopback fails before provisioning"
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
    "ce-b1:10.20.1.1::Cust-B Site 1 transit (ce-b1 -> custB-colo eth1.11 via sr1a->sr1b SR-MPLS)"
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
# Summary
# ----------------------------------------------------------------------------
log_section "Verification Summary (${LAB_NAME} — ${MODE})"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 3 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 3 (${MODE}) verification checks PASSED!${NC}"
exit 0
