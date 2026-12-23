#!/usr/bin/env bash
# End-to-end verification suite for Lab 0:
#   Introduction to Nokia SR OS (MD-CLI)
#
# Usage:
#   ./labs/lab00-sros-intro/scripts/verify.sh             Full completion grade (Base IS-IS + CUST-A eBGP to ce1 + isolation)
#   ./labs/lab00-sros-intro/scripts/verify.sh --baseline  Baseline check (sr2 + ce1 reference ready, sr1 minimal starter)
#   ./labs/lab00-sros-intro/scripts/verify.sh --static    Midpoint check after Step 11 (Link 1 + LLDP + Base static route)
set -euo pipefail

MODE="full"
for arg in "$@"; do
  case "${arg}" in
    --baseline)
      MODE="baseline"
      ;;
    --static)
      MODE="static"
      ;;
    -h|--help)
      echo "Usage: $0 [--baseline | --static]"
      echo "  (default)    Full completion check: Base IS-IS L2 + CUST-A eBGP + Base/VPRN isolation"
      echo "  --baseline   Baseline check: sr2 reference ready, sr1 clean minimal starter"
      echo "  --static     Midpoint check (Base static routing): sr1 Link 1, LLDP, Base system IP & static route"
      exit 0
      ;;
    *)
      echo "Unknown option: ${arg}" >&2
      echo "Usage: $0 [--baseline | --static]" >&2
      exit 2
      ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/lab00-sros-intro.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "lab00-sros-intro")"
LAB_NAME="${LAB_NAME:-lab00-sros-intro}"

PASS=0
FAIL=0

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

ALL_NODES=(sr1 sr2 ce1)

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

sros_ping_zero_loss() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local vrf="${4:-}"
  local cmd="ping ${dst}"
  if [[ -n "${vrf}" ]]; then
    cmd+=" router-instance \"${vrf}\""
  fi
  if [[ -n "${src}" ]]; then
    cmd+=" source-address ${src}"
  fi
  cmd+=" count 3 interval 1"
  local out
  out="$(sros_cmd "${node}" "${cmd}" || true)"
  echo "${out}" | grep -qE "3 packets transmitted, 3 packets received, 0\.00% packet loss"
}

sros_ping_must_fail() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local vrf="${4:-}"
  local cmd="ping ${dst}"
  if [[ -n "${vrf}" ]]; then
    cmd+=" router-instance \"${vrf}\""
  fi
  if [[ -n "${src}" ]]; then
    cmd+=" source-address ${src}"
  fi
  cmd+=" count 2 interval 1 timeout 1"
  local out
  out="$(sros_cmd "${node}" "${cmd}" || true)"
  if echo "${out}" | grep -qE "[1-9][0-9]* packets received"; then
    return 1
  fi
  return 0
}

frr_cmd() {
  docker exec "$(cname ce1)" vtysh -c "$1" 2>/dev/null || true
}

ce_ping_zero_loss() {
  local dst="$1"
  local src="${2:-}"
  local out
  if [[ -n "${src}" ]]; then
    out="$(docker exec "$(cname ce1)" ping -c 3 -I "${src}" -W 1 "${dst}" 2>&1 || true)"
  else
    out="$(docker exec "$(cname ce1)" ping -c 3 -W 1 "${dst}" 2>&1 || true)"
  fi
  echo "${out}" | grep -qE "3 packets transmitted, 3 (packets )?received, 0(\.0+)?% packet loss"
}

info "Running Lab 0 verification in mode: ${MODE}"

# ----------------------------------------------------------------------------
# 1. Container Health & MDA Readiness
# ----------------------------------------------------------------------------
log_section "1. Container Health & Hardware Readiness (sr1, sr2, ce1)"

for n in "${ALL_NODES[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$(cname "${n}")" 2>/dev/null || echo "missing")"
  if [[ "${status}" == "running" ]]; then
    pass "Container $(cname "${n}") is running"
  else
    fail "Container $(cname "${n}") status=${status}"
  fi
done

for n in sr1 sr2; do
  mda_out="$(sros_cmd "${n}" "show mda" || true)"
  if echo "${mda_out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: MDA 1/1 (me12-100gb-qsfp28) is provisioned and up"
  else
    fail "${n}: MDA 1/1 (me12-100gb-qsfp28) is NOT up"
  fi
  if echo "${mda_out}" | grep -E -q "me16-25gb-sfp28\+2-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: MDA 1/2 (me16-25gb-sfp28+2-100gb-qsfp28) is provisioned and up"
  else
    fail "${n}: MDA 1/2 (me16-25gb-sfp28+2-100gb-qsfp28) is NOT up"
  fi
done

# ----------------------------------------------------------------------------
# 2. Reference Router (sr2) & Customer CE (ce1) Baseline (All Modes)
# ----------------------------------------------------------------------------
log_section "2. Reference Router (sr2) & Customer CE (ce1) Baseline"

sr2_p1="$(sros_cmd "sr2" "show port 1/1/c1/1" || true)"
if echo "${sr2_p1}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
   echo "${sr2_p1}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*network"; then
  pass "sr2: Port 1/1/c1/1 (Link 1: Base) is up (network / null)"
else
  fail "sr2: Port 1/1/c1/1 state/mode check failed"
fi

sr2_p2="$(sros_cmd "sr2" "show port 1/2/c1/1" || true)"
if echo "${sr2_p2}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
   echo "${sr2_p2}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*access" && \
   echo "${sr2_p2}" | grep -E -q "Encap Type[[:space:]]*:[[:space:]]*null" && \
   echo "${sr2_p2}" | grep -E -q "Oper Speed[[:space:]]*:[[:space:]]*25 Gbps"; then
  pass "sr2: Port 1/2/c1/1 (Link 2b -> ce1:eth2, 25G SFP28) is up (access / null / 25 Gbps)"
else
  fail "sr2: Port 1/2/c1/1 state/mode/encap/speed check failed"
fi

sr2_if="$(sros_cmd "sr2" "show router interface" || true)"
if echo "${sr2_if}" | grep -q "10.255.0.2/32" && echo "${sr2_if}" | grep -q "10.0.12.2/30"; then
  pass "sr2: router \"Base\" system (10.255.0.2/32) & to-sr1 (10.0.12.2/30) configured"
else
  fail "sr2: router \"Base\" interfaces missing"
fi

sr2_isis="$(sros_cmd "sr2" "show router isis status" || true)"
if echo "${sr2_isis}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
  pass "sr2: router \"Base\" IS-IS instance 0 is Oper Up"
else
  fail "sr2: router \"Base\" IS-IS instance 0 is NOT Oper Up"
fi

sr2_vprn="$(sros_cmd "sr2" "show service id 100 base" || true)"
sr2_sap="$(sros_cmd "sr2" "show service sap-using" || true)"
sr2_bgp="$(sros_cmd "sr2" "show router 100 bgp summary" || true)"
if echo "${sr2_vprn}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
   echo "${sr2_sap}" | grep -E -q "^1/2/c1/1[[:space:]]+100.*Up[[:space:]]+Up" && \
   echo "${sr2_bgp}" | grep -q "192.168.100.6" && \
   echo "${sr2_bgp}" | grep -E -q "65100.*1/1/1 \(IPv4\)"; then
  pass "sr2: vprn \"CUST-A\" (ID 100), SAP 1/2/c1/1 & eBGP to ce1 (AS 65100) are Up (1/1/1 IPv4)"
else
  fail "sr2: vprn \"CUST-A\" / SAP / eBGP to ce1 check failed"
fi

sr2_vrt="$(sros_cmd "sr2" "show router 100 route-table 172.16.100.10/32" || true)"
if echo "${sr2_vrt}" | grep -E -q "172\.16\.100\.10/32[[:space:]]+Remote[[:space:]]+BGP"; then
  pass "sr2: CUST-A learned ce1 loopback 172.16.100.10/32 via BGP"
else
  fail "sr2: CUST-A route 172.16.100.10/32 NOT learned via BGP"
fi

if sros_ping_zero_loss "sr2" "172.16.100.10" "172.16.100.2" "CUST-A"; then
  pass "Ping (Reference CUST-A): sr2 (172.16.100.2) -> ce1 (172.16.100.10) (3/3, 0% loss)"
else
  fail "Ping (Reference CUST-A): sr2 (172.16.100.2) -> ce1 (172.16.100.10) FAILED"
fi

# ----------------------------------------------------------------------------
# MODE: --baseline
# ----------------------------------------------------------------------------
if [[ "${MODE}" == "baseline" ]]; then
  log_section "3. Hands-On Router (sr1) Clean Starter State (--baseline)"

  sr1_ports="$(sros_cmd "sr1" "show port" || true)"
  if ! echo "${sr1_ports}" | grep -E -q "^1/1/c1/1[[:space:]]" && \
     ! echo "${sr1_ports}" | grep -E -q "^1/2/c1/1[[:space:]]"; then
    pass "sr1: Data ports 1/1/c1/1 & 1/2/c1/1 are unconfigured (clean starter)"
  else
    fail "sr1: Expected data ports unconfigured in baseline"
  fi

  sr1_if="$(sros_cmd "sr1" "show router interface" || true)"
  if ! echo "${sr1_if}" | grep -q "10.255.0.1/32" && ! echo "${sr1_if}" | grep -q "10.0.12.1/30"; then
    pass "sr1: router \"Base\" has no system IP or transit interface yet"
  else
    fail "sr1: Expected router \"Base\" unconfigured in baseline"
  fi

  sr1_svcs="$(sros_cmd "sr1" "show service service-using" || true)"
  if ! echo "${sr1_svcs}" | grep -E -q "^100[[:space:]]+VPRN"; then
    pass "sr1: vprn \"CUST-A\" (service-id 100) is unconfigured (clean starter)"
  else
    fail "sr1: Expected vprn 100 unconfigured in baseline"
  fi
fi

# ----------------------------------------------------------------------------
# MODE: --static (Midpoint after Step 5)
# ----------------------------------------------------------------------------
if [[ "${MODE}" == "static" ]]; then
  log_section "3. Hands-On Router (sr1) Link 1, LLDP & Base Static Routing (--static)"

  sr1_p1="$(sros_cmd "sr1" "show port 1/1/c1/1" || true)"
  if echo "${sr1_p1}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${sr1_p1}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*network"; then
    pass "sr1: Port 1/1/c1/1 (Link 1) is up (network / null)"
  else
    fail "sr1: Port 1/1/c1/1 state/mode check failed"
  fi

  sr1_lldp="$(sros_cmd "sr1" "show system lldp neighbor" || true)"
  if echo "${sr1_lldp}" | grep -E -q "1/1/c1/1.*sr2"; then
    pass "sr1: LLDP discovered neighbor sr2 on port 1/1/c1/1"
  else
    fail "sr1: LLDP neighbor sr2 NOT seen on port 1/1/c1/1"
  fi

  sr1_if="$(sros_cmd "sr1" "show router interface" || true)"
  if echo "${sr1_if}" | grep -q "10.255.0.1/32" && echo "${sr1_if}" | grep -q "10.0.12.1/30"; then
    pass "sr1: router \"Base\" system (10.255.0.1/32) & to-sr2 (10.0.12.1/30) are configured"
  else
    fail "sr1: router \"Base\" system or transit interface missing"
  fi

  sr1_rt="$(sros_cmd "sr1" "show router route-table 10.255.0.2/32" || true)"
  if echo "${sr1_rt}" | grep -E -q "10\.255\.0\.2/32[[:space:]]+Remote[[:space:]]+Static"; then
    pass "sr1: router \"Base\" route 10.255.0.2/32 is active via Static (pref 5)"
  else
    fail "sr1: Static route to 10.255.0.2/32 NOT active in router \"Base\""
  fi

  if sros_ping_zero_loss "sr1" "10.0.12.2"; then
    pass "Ping (Base transit): sr1 -> 10.0.12.2 (3/3, 0% loss)"
  else
    fail "Ping (Base transit): sr1 -> 10.0.12.2 FAILED"
  fi

  if sros_ping_zero_loss "sr1" "10.255.0.2" "10.255.0.1"; then
    pass "Ping (Base system): sr1 (10.255.0.1) -> sr2 (10.255.0.2) (3/3, 0% loss)"
  else
    fail "Ping (Base system): sr1 (10.255.0.1) -> sr2 (10.255.0.2) FAILED"
  fi

  if sros_ping_zero_loss "sr2" "10.255.0.1" "10.255.0.2"; then
    pass "Ping (Base system reverse): sr2 (10.255.0.2) -> sr1 (10.255.0.1) (3/3, 0% loss)"
  else
    fail "Ping (Base system reverse): sr2 (10.255.0.2) -> sr1 (10.255.0.1) FAILED"
  fi
fi

# ----------------------------------------------------------------------------
# MODE: full (Default — Complete Lab 0)
# ----------------------------------------------------------------------------
if [[ "${MODE}" == "full" ]]; then
  log_section "3. Hands-On Router (sr1) Ports & LLDP"

  sr1_p1="$(sros_cmd "sr1" "show port 1/1/c1/1" || true)"
  if echo "${sr1_p1}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${sr1_p1}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*network"; then
    pass "sr1: Port 1/1/c1/1 (Link 1: Base) is up (network / null)"
  else
    fail "sr1: Port 1/1/c1/1 state/mode check failed"
  fi

  sr1_p2="$(sros_cmd "sr1" "show port 1/2/c1/1" || true)"
  if echo "${sr1_p2}" | grep -E -q "Oper State[[:space:]]*:[[:space:]]*up" && \
     echo "${sr1_p2}" | grep -E -q "Configured Mode[[:space:]]*:[[:space:]]*access" && \
     echo "${sr1_p2}" | grep -E -q "Encap Type[[:space:]]*:[[:space:]]*null" && \
     echo "${sr1_p2}" | grep -E -q "Oper Speed[[:space:]]*:[[:space:]]*25 Gbps"; then
    pass "sr1: Port 1/2/c1/1 (Link 2a -> ce1:eth1, 25G SFP28) is up (access / null / 25 Gbps)"
  else
    fail "sr1: Port 1/2/c1/1 state/mode/encap/speed check failed"
  fi

  sr1_lldp="$(sros_cmd "sr1" "show system lldp neighbor" || true)"
  if echo "${sr1_lldp}" | grep -E -q "1/1/c1/1.*sr2"; then
    pass "sr1: LLDP discovered neighbor sr2 on port 1/1/c1/1"
  else
    fail "sr1: LLDP neighbor sr2 NOT seen on port 1/1/c1/1"
  fi

  sr2_lldp="$(sros_cmd "sr2" "show system lldp neighbor" || true)"
  if echo "${sr2_lldp}" | grep -E -q "1/1/c1/1.*sr1"; then
    pass "sr2: LLDP discovered neighbor sr1 on port 1/1/c1/1"
  else
    fail "sr2: LLDP neighbor sr1 NOT seen on port 1/1/c1/1"
  fi

  log_section "4. router \"Base\" — IS-IS L2 Routing & System Ping"

  sr1_if="$(sros_cmd "sr1" "show router interface" || true)"
  if echo "${sr1_if}" | grep -q "10.255.0.1/32" && echo "${sr1_if}" | grep -q "10.0.12.1/30"; then
    pass "sr1: router \"Base\" system (10.255.0.1/32) & to-sr2 (10.0.12.1/30) are configured"
  else
    fail "sr1: router \"Base\" interfaces missing"
  fi

  sr1_adj="$(sros_cmd "sr1" "show router isis adjacency" || true)"
  if echo "${sr1_adj}" | grep -E -q "sr2.*L2[[:space:]]+Up"; then
    pass "sr1: IS-IS L2 adjacency with sr2 is Up"
  else
    fail "sr1: IS-IS L2 adjacency with sr2 is NOT Up"
  fi

  sr1_rt="$(sros_cmd "sr1" "show router route-table 10.255.0.2/32" || true)"
  if echo "${sr1_rt}" | grep -E -q "10\.255\.0\.2/32[[:space:]]+Remote[[:space:]]+ISIS"; then
    pass "sr1: Base route 10.255.0.2/32 learned via ISIS (static replaced)"
  else
    fail "sr1: Base route 10.255.0.2/32 is NOT learned via ISIS"
  fi

  sr2_rt="$(sros_cmd "sr2" "show router route-table 10.255.0.1/32" || true)"
  if echo "${sr2_rt}" | grep -E -q "10\.255\.0\.1/32[[:space:]]+Remote[[:space:]]+ISIS"; then
    pass "sr2: Base route 10.255.0.1/32 automatically switched to ISIS (pref 18 < floating static 200)"
  else
    fail "sr2: Base route 10.255.0.1/32 is NOT learned via ISIS"
  fi

  if sros_ping_zero_loss "sr1" "10.255.0.2" "10.255.0.1"; then
    pass "Ping (Base IS-IS): sr1 (10.255.0.1) -> sr2 (10.255.0.2) (3/3, 0% loss)"
  else
    fail "Ping (Base IS-IS): sr1 (10.255.0.1) -> sr2 (10.255.0.2) FAILED"
  fi

  if sros_ping_zero_loss "sr2" "10.255.0.1" "10.255.0.2"; then
    pass "Ping (Base IS-IS reverse): sr2 (10.255.0.2) -> sr1 (10.255.0.1) (3/3, 0% loss)"
  else
    fail "Ping (Base IS-IS reverse): sr2 (10.255.0.2) -> sr1 (10.255.0.1) FAILED"
  fi

  log_section "5. service vprn \"CUST-A\" (ID 100) — Untagged SAP & eBGP"

  sr1_vprn="$(sros_cmd "sr1" "show service id 100 base" || true)"
  if echo "${sr1_vprn}" | grep -q "Service Id[[:space:]]*:[[:space:]]*100" && \
     echo "${sr1_vprn}" | grep -q "Admin State[[:space:]]*:[[:space:]]*Up" && \
     echo "${sr1_vprn}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up"; then
    pass "sr1: vprn \"CUST-A\" (service-id 100) is Admin Up / Oper Up"
  else
    fail "sr1: vprn \"CUST-A\" (service-id 100) is NOT Up"
  fi

  sr1_sap="$(sros_cmd "sr1" "show service sap-using" || true)"
  if echo "${sr1_sap}" | grep -E -q "^1/2/c1/1[[:space:]]+100.*Up[[:space:]]+Up"; then
    pass "sr1: Untagged SAP 1/2/c1/1 (VPRN 100) is Admin Up / Oper Up"
  else
    fail "sr1: Untagged SAP 1/2/c1/1 (VPRN 100) is NOT Up/Up"
  fi

  sr1_vbgps="$(sros_cmd "sr1" "show router 100 bgp summary" || true)"
  if echo "${sr1_vbgps}" | grep -q "192.168.100.2" && \
     echo "${sr1_vbgps}" | grep -E -q "65100.*1/1/1 \(IPv4\)"; then
    pass "sr1: CUST-A eBGP session to ce1 192.168.100.2 (AS 65100) Established (1/1/1 IPv4)"
  else
    fail "sr1: CUST-A eBGP session to ce1 192.168.100.2 (AS 65100) NOT Established with 1/1/1 IPv4"
  fi

  sr1_vrt="$(sros_cmd "sr1" "show router 100 route-table 172.16.100.10/32" || true)"
  if echo "${sr1_vrt}" | grep -E -q "172\.16\.100\.10/32[[:space:]]+Remote[[:space:]]+BGP"; then
    pass "sr1: CUST-A route 172.16.100.10/32 learned via BGP (VPRN static replaced)"
  else
    fail "sr1: CUST-A route 172.16.100.10/32 is NOT learned via BGP"
  fi

  ce1_rt="$(frr_cmd "show ip route 172.16.100.1/32")"
  if echo "${ce1_rt}" | grep -q 'Known via "bgp"'; then
    pass "ce1: route 172.16.100.1/32 automatically switched to BGP (AD 20 < floating static 200)"
  else
    fail "ce1: route 172.16.100.1/32 is NOT learned via BGP"
  fi

  if sros_ping_zero_loss "sr1" "192.168.100.2" "" "CUST-A"; then
    pass "Ping (CUST-A transit): sr1 -> ce1 192.168.100.2 (3/3, 0% loss)"
  else
    fail "Ping (CUST-A transit): sr1 -> ce1 192.168.100.2 FAILED"
  fi

  if sros_ping_zero_loss "sr1" "172.16.100.10" "172.16.100.1" "CUST-A"; then
    pass "Ping (CUST-A loopback): sr1 (172.16.100.1) -> ce1 (172.16.100.10) (3/3, 0% loss)"
  else
    fail "Ping (CUST-A loopback): sr1 (172.16.100.1) -> ce1 (172.16.100.10) FAILED"
  fi

  if ce_ping_zero_loss "172.16.100.1" "172.16.100.10"; then
    pass "Ping (CUST-A loopback reverse): ce1 (172.16.100.10) -> sr1 (172.16.100.1) (3/3, 0% loss)"
  else
    fail "Ping (CUST-A loopback reverse): ce1 (172.16.100.10) -> sr1 (172.16.100.1) FAILED"
  fi

  log_section "6. Routing Table Isolation Proof (router \"Base\" <-> vprn \"CUST-A\")"

  if sros_ping_must_fail "sr1" "172.16.100.10"; then
    pass "Isolation: router \"Base\" on sr1 CANNOT reach ce1 loopback 172.16.100.10"
  else
    fail "Isolation: router \"Base\" unexpectedly reached ce1 loopback 172.16.100.10!"
  fi

  if sros_ping_must_fail "sr1" "10.255.0.2" "" "CUST-A"; then
    pass "Isolation: vprn \"CUST-A\" on sr1 CANNOT reach Base system IP 10.255.0.2"
  else
    fail "Isolation: vprn \"CUST-A\" unexpectedly reached Base system IP 10.255.0.2!"
  fi
fi

# ----------------------------------------------------------------------------
# Summary
# ----------------------------------------------------------------------------
log_section "Verification Summary (${LAB_NAME} — ${MODE})"
echo -e "  Passed: ${GREEN}${PASS}${NC}"
echo -e "  Failed: ${RED}${FAIL}${NC}"

if [[ "${FAIL}" -gt 0 ]]; then
  echo -e "\n${RED}Lab 0 (${MODE}) verification FAILED (${FAIL} check(s) failed).${NC}"
  exit 1
fi

echo -e "\n${GREEN}All Lab 0 (${MODE}) verification checks PASSED!${NC}"
exit 0
