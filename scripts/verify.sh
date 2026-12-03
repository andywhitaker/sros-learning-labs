#!/usr/bin/env bash
# End-to-end verification suite for the Nokia 7750 SR-1 SP Collapsed Core / PE / IGW Lab
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LAB_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
TOPO_FILE="${LAB_DIR}/sp-collapsed-core.clab.yml"

LAB_NAME="$(awk '/^name:/ {print $2; exit}' "${TOPO_FILE}" 2>/dev/null || echo "sp-collapsed-core")"
LAB_NAME="${LAB_NAME:-sp-collapsed-core}"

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

SR1_NODES=(site1-sr1a site1-sr1b site2-sr1a site2-sr1b site3-sr1a site3-sr1b)
RR_NODES=(rr1 rr2)
CUST_NODES=(site1-custA site1-custB site2-custA site2-custB site3-custA site3-custB)
AGG_NODES=(site1-agg site2-agg site3-agg)
FW_NODES=(site1-fw site2-fw)
ISP_NODES=(isp1 isp2)

declare -A NODE_ESI=(
  [site1-sr1a]="ESI-01"
  [site1-sr1b]="ESI-01"
  [site2-sr1a]="ESI-02"
  [site2-sr1b]="ESI-02"
  [site3-sr1a]="ESI-03"
  [site3-sr1b]="ESI-03"
)

declare -A CUST_LO=(
  [site1-custA]="10.10.11.1"
  [site1-custB]="10.20.11.1"
  [site2-custA]="10.10.12.1"
  [site2-custB]="10.20.12.1"
  [site3-custA]="10.10.13.1"
  [site3-custB]="10.20.13.1"
)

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

linux_cmd() {
  local node="$1"
  local cmd="$2"
  docker exec "$(cname "${node}")" sh -c "${cmd}" 2>/dev/null
}

sros_ping() {
  local node="$1"
  local dst="$2"
  local src="${3:-}"
  local cmd="ping ${dst} count 3"
  if [[ -n "${src}" ]]; then
    cmd="ping ${dst} source-address ${src} count 3"
  fi
  local out
  out="$(sros_cmd "${node}" "${cmd}" || true)"
  echo "${out}" | grep -E -q "[1-3] packets? received|0\.00% packet loss"
}

# ----------------------------------------------------------------------------
# 1. Container Health & Hardware / MDA Checks
# ----------------------------------------------------------------------------
log_section "1. Container Status & SR OS Hardware / MDA Checks"

ALL_NODES=("${SR1_NODES[@]}" "${RR_NODES[@]}" "${CUST_NODES[@]}" "${AGG_NODES[@]}" "${FW_NODES[@]}" "${ISP_NODES[@]}")
for n in "${ALL_NODES[@]}"; do
  status="$(docker inspect -f '{{.State.Status}}' "$(cname "${n}")" 2>/dev/null || echo "missing")"
  if [[ "${status}" == "running" ]]; then
    pass "Container $(cname "${n}") is running"
  else
    fail "Container $(cname "${n}") status=${status}"
  fi
done

for n in "${SR1_NODES[@]}"; do
  out="$(sros_cmd "${n}" "show mda" || true)"
  if echo "${out}" | grep -E -q "me12-100gb-qsfp28[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: MDA 1/1 me12-100gb-qsfp28 is provisioned and up"
  else
    fail "${n}: MDA 1/1 me12-100gb-qsfp28 not up"
  fi
done

for n in "${CUST_NODES[@]}"; do
  out="$(sros_cmd "${n}" "show card" || true)"
  if echo "${out}" | grep -q "cpm-ixr-e2n" && echo "${out}" | grep -E -q "imm4-sfp\+4-sfp\+[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: 7250 IXR-e2n CPM & IMM card are up"
  else
    fail "${n}: 7250 IXR-e2n card check failed"
  fi
done

# ----------------------------------------------------------------------------
# 2. Underlay: OSPF Area 0, SR-MPLS (SRGB 16000-23999) & RR Overload
# ----------------------------------------------------------------------------
log_section "2. Underlay: OSPF Area 0, SR-MPLS Tunnel Table & RR Overload"

for n in "${SR1_NODES[@]}"; do
  ospf_out="$(sros_cmd "${n}" "show router ospf neighbor" || true)"
  full_cnt="$(echo "${ospf_out}" | grep -c "[[:space:]]Full[[:space:]]" || true)"
  expected=4
  if [[ "${n}" == site3-* ]]; then
    expected=3
  fi
  if [[ "${full_cnt}" -ge "${expected}" ]]; then
    pass "${n}: OSPF Full neighbors = ${full_cnt} (expected >= ${expected})"
  else
    fail "${n}: OSPF Full neighbors = ${full_cnt} (expected >= ${expected})"
  fi

  tt_out="$(sros_cmd "${n}" "show router tunnel-table protocol ospf" || true)"
  psid_out="$(sros_cmd "${n}" "show router ospf prefix-sids" || true)"
  missing_sids=()
  for sid_pair in "10.255.0.11:11" "10.255.0.12:12" "10.255.0.21:21" "10.255.0.22:22" "10.255.0.31:31" "10.255.0.32:32"; do
    ip_addr="${sid_pair%%:*}"
    sid_idx="${sid_pair##*:}"
    if ! echo "${psid_out}" | grep -q "${ip_addr}/32"; then
      missing_sids+=("prefix-sid:${ip_addr}(idx=${sid_idx})")
    fi
    # Skip self system IP in remote tunnel-table
    case "${n}:${ip_addr}" in
      site1-sr1a:10.255.0.11|site1-sr1b:10.255.0.12|site2-sr1a:10.255.0.21|site2-sr1b:10.255.0.22|site3-sr1a:10.255.0.31|site3-sr1b:10.255.0.32)
        continue
        ;;
    esac
    if ! echo "${tt_out}" | grep -q "${ip_addr}/32"; then
      missing_sids+=("tunnel:${ip_addr}")
    fi
  done
  if [[ "${#missing_sids[@]}" -eq 0 ]]; then
    pass "${n}: SR-MPLS OSPF tunnels & Prefix-SIDs (16011-16032) present for all PEs"
  else
    fail "${n}: SR-MPLS missing ${missing_sids[*]}"
  fi
done

for rr in "${RR_NODES[@]}"; do
  ospf_st="$(sros_cmd "${rr}" "show router ospf status" || true)"
  if echo "${ospf_st}" | grep -qi "In Overload State[[:space:]]*:[[:space:]]*True"; then
    pass "${rr}: OSPF overload state is True (out-of-data-path)"
  else
    fail "${rr}: OSPF overload state NOT True"
  fi
done

# ----------------------------------------------------------------------------
# 3. Control Plane: BGP Route Reflector Sessions (EVPN + VPN-IPv4)
# ----------------------------------------------------------------------------
log_section "3. Control Plane: Dedicated RR BGP (EVPN & VPN-IPv4)"

for n in "${SR1_NODES[@]}"; do
  bgp_out="$(sros_cmd "${n}" "show router bgp summary" || true)"
  summary_tail="$(echo "${bgp_out}" | awk '/^Neighbor/{flag=1} flag')"
  if echo "${summary_tail}" | grep -q "10.255.0.101" && \
     echo "${summary_tail}" | grep -q "10.255.0.102" && \
     echo "${summary_tail}" | grep -q "(VpnIPv4)" && \
     echo "${summary_tail}" | grep -q "(Evpn)" && \
     ! echo "${summary_tail}" | grep -E -q "Idle|Active|Connect|OpenSent|OpenConfirm"; then
    pass "${n}: BGP sessions to rr1 & rr2 Established (VPN-IPv4 + EVPN)"
  else
    fail "${n}: BGP RR sessions not all Established"
  fi
done

for rr in "${RR_NODES[@]}"; do
  bgp_out="$(sros_cmd "${rr}" "show router bgp summary" || true)"
  summary_tail="$(echo "${bgp_out}" | awk '/^Neighbor/{flag=1} flag')"
  vpn_cnt="$(echo "${summary_tail}" | grep -c "(VpnIPv4)" || true)"
  evpn_cnt="$(echo "${summary_tail}" | grep -c "(Evpn)" || true)"
  if [[ "${vpn_cnt}" -eq 7 && "${evpn_cnt}" -eq 7 ]] && \
     ! echo "${summary_tail}" | grep -E -q "Idle|Active|Connect|OpenSent|OpenConfirm"; then
    pass "${rr}: All 6 PE RR clients + peer RR Established (7/7 VPN-IPv4 & EVPN)"
  else
    fail "${rr}: Expected 7 Established peers (found VpnIPv4=${vpn_cnt}, Evpn=${evpn_cnt})"
  fi
done

# ----------------------------------------------------------------------------
# 4. Access Aggregation (LACP) & EVPN All-Active ESI
# ----------------------------------------------------------------------------
log_section "4. Access Aggregation (SR Linux LACP) & EVPN All-Active ESI"

for agg in "${AGG_NODES[@]}"; do
  lag_out="$(srl_cmd "${agg}" "show interface lag1" || true)"
  if echo "${lag_out}" | grep -qi "lag1 is up"; then
    pass "${agg}: lag1 is up"
  else
    fail "${agg}: lag1 is NOT up"
  fi
done

for n in "${SR1_NODES[@]}"; do
  lag_out="$(sros_cmd "${n}" "show lag 1" || true)"
  if echo "${lag_out}" | grep -E -q "^1[[:space:]]+up[[:space:]]+up"; then
    pass "${n}: lag-1 is admin/oper up"
  else
    fail "${n}: lag-1 is NOT up"
  fi

  esi_name="${NODE_ESI[${n}]}"
  esi_out="$(sros_cmd "${n}" "show service system bgp-evpn ethernet-segment name \"${esi_name}\"" || true)"
  if echo "${esi_out}" | grep -q "Oper State[[:space:]]*:[[:space:]]*Up" && \
     echo "${esi_out}" | grep -q "Oper Multi-homing[[:space:]]*:[[:space:]]*allActive"; then
    pass "${n}: EVPN All-Active ${esi_name} is Up (allActive)"
  else
    fail "${n}: EVPN All-Active ${esi_name} check failed"
  fi
done

# ----------------------------------------------------------------------------
# 5. L2 EVPN Stretch (Per-Site VLAN Normalization 101/102/103 & 201/202/203)
# ----------------------------------------------------------------------------
log_section "5. L2 EVPN Stretch Across Sites 1-2-3 (VLAN Normalization)"

for pair in \
  "site1-custA:10.10.0.12:Cust-A S1(V101)->S2(V102)" \
  "site1-custA:10.10.0.13:Cust-A S1(V101)->S3(V103)" \
  "site2-custA:10.10.0.13:Cust-A S2(V102)->S3(V103)" \
  "site1-custB:10.20.0.12:Cust-B S1(V201)->S2(V202)" \
  "site1-custB:10.20.0.13:Cust-B S1(V201)->S3(V203)" \
  "site2-custB:10.20.0.13:Cust-B S2(V202)->S3(V203)"; do
  IFS=':' read -r src_node dst_ip desc <<< "${pair}"
  if sros_ping "${src_node}" "${dst_ip}"; then
    pass "L2 EVPN ping ${desc} (${dst_ip})"
  else
    fail "L2 EVPN ping ${desc} (${dst_ip})"
  fi
done

# ----------------------------------------------------------------------------
# 6. L3 VPRN Loopback Reachability & Multi-Tenant Isolation
# ----------------------------------------------------------------------------
log_section "6. L3 VPRN Anycast IRB, Loopback Reachability & Multi-Tenant Isolation"

# Verify Anycast IRB GW reachability on all 6 CEs (also populates EVPN-IRB L3 neighbor sync)
for pair in \
  "site1-custA:10.10.0.1:Cust-A S1 -> Anycast GW" \
  "site2-custA:10.10.0.1:Cust-A S2 -> Anycast GW" \
  "site3-custA:10.10.0.1:Cust-A S3 -> Anycast GW" \
  "site1-custB:10.20.0.1:Cust-B S1 -> Anycast GW" \
  "site2-custB:10.20.0.1:Cust-B S2 -> Anycast GW" \
  "site3-custB:10.20.0.1:Cust-B S3 -> Anycast GW"; do
  IFS=':' read -r src_node dst_ip desc <<< "${pair}"
  if sros_ping "${src_node}" "${dst_ip}"; then
    pass "Anycast IRB ping ${desc} (${dst_ip})"
  else
    fail "Anycast IRB ping ${desc} (${dst_ip})"
  fi
done

for pair in \
  "site1-custA:10.10.12.1:10.10.11.1:Cust-A Lo S1->S2" \
  "site1-custA:10.10.13.1:10.10.11.1:Cust-A Lo S1->S3" \
  "site2-custA:10.10.13.1:10.10.12.1:Cust-A Lo S2->S3" \
  "site1-custB:10.20.12.1:10.20.11.1:Cust-B Lo S1->S2" \
  "site1-custB:10.20.13.1:10.20.11.1:Cust-B Lo S1->S3" \
  "site2-custB:10.20.13.1:10.20.12.1:Cust-B Lo S2->S3"; do
  IFS=':' read -r src_node dst_ip src_ip desc <<< "${pair}"
  if sros_ping "${src_node}" "${dst_ip}" "${src_ip}"; then
    pass "VPRN ping ${desc} (${src_ip} -> ${dst_ip})"
  else
    fail "VPRN ping ${desc} (${src_ip} -> ${dst_ip})"
  fi
done

# Negative tests: Cust-A must NEVER reach Cust-B (isolated in SR-1 VPRNs & FW nftables)
for pair in \
  "site1-custA:10.20.11.1:10.10.11.1:Cust-A S1 -> Cust-B S1" \
  "site1-custA:10.20.0.11:10.10.11.1:Cust-A S1 -> Cust-B S1 L2" \
  "site2-custB:10.10.12.1:10.20.12.1:Cust-B S2 -> Cust-A S2"; do
  IFS=':' read -r src_node dst_ip src_ip desc <<< "${pair}"
  if sros_ping "${src_node}" "${dst_ip}" "${src_ip}"; then
    fail "ISOLATION BREACH: ${desc} (${src_ip} -> ${dst_ip}) unexpectedly succeeded!"
  else
    pass "Tenant isolation verified: ${desc} (${src_ip} -> ${dst_ip}) blocked"
  fi
done

# ----------------------------------------------------------------------------
# 7. Collapsed Firewall Hairpin, Stateful NAT & Internet VPRN 999
# ----------------------------------------------------------------------------
log_section "7. Collapsed Firewall Hairpin, Stateful SNAT & Internet VPRN 999"

for cust in "${CUST_NODES[@]}"; do
  src_lo="${CUST_LO[${cust}]}"
  for inet_dst in 1.1.1.1 8.8.8.8 198.18.10.1 198.18.20.1; do
    if sros_ping "${cust}" "${inet_dst}" "${src_lo}"; then
      pass "Internet reachability: ${cust} (${src_lo}) -> ${inet_dst}"
    else
      fail "Internet reachability: ${cust} (${src_lo}) -> ${inet_dst}"
    fi
  done
done

# Verify conntrack stateful SNAT entries on site1-fw and site2-fw
fw1_ct="$(linux_cmd site1-fw "conntrack -L 2>/dev/null" || true)"
if echo "${fw1_ct}" | grep -q "198.51.100.10" && echo "${fw1_ct}" | grep -q "198.51.100.20"; then
  pass "site1-fw conntrack shows stateful SNAT to 198.51.100.10 (Cust-A) and 198.51.100.20 (Cust-B)"
else
  fail "site1-fw conntrack missing expected SNAT translations (198.51.100.10/.20)"
fi

fw2_ct="$(linux_cmd site2-fw "conntrack -L 2>/dev/null" || true)"
if echo "${fw2_ct}" | grep -q "203.0.113.10" && echo "${fw2_ct}" | grep -q "203.0.113.20"; then
  pass "site2-fw conntrack shows stateful SNAT to 203.0.113.10 (Cust-A) and 203.0.113.20 (Cust-B)"
else
  fail "site2-fw conntrack missing expected SNAT translations (203.0.113.10/.20)"
fi

# Verify Base router has ZERO Internet routes and VPRN 999 has them
for n in site1-sr1a site1-sr1b site2-sr1a site2-sr1b; do
  base_rt="$(sros_cmd "${n}" "show router route-table 1.1.1.1/32" || true)"
  if echo "${base_rt}" | grep -q "No. of Routes: 0"; then
    pass "${n}: Base router has ZERO Internet route for 1.1.1.1/32"
  else
    fail "${n}: Base router unexpectedly contains 1.1.1.1/32!"
  fi

  v999_rt="$(sros_cmd "${n}" "show router 999 route-table" || true)"
  if echo "${v999_rt}" | grep -q "1.1.1.1/32" && \
     echo "${v999_rt}" | grep -q "8.8.8.8/32" && \
     echo "${v999_rt}" | grep -q "198.18.10.0/24" && \
     echo "${v999_rt}" | grep -q "198.18.20.0/24" && \
     echo "${v999_rt}" | grep -q "0.0.0.0/0"; then
    pass "${n}: Internet VPRN 999 has 0.0.0.0/0, 1.1.1.1/32, 8.8.8.8/32, 198.18.10.0/24 & 198.18.20.0/24"
  else
    fail "${n}: Internet VPRN 999 missing expected Internet routes"
  fi
done

for n in site3-sr1a site3-sr1b; do
  base_rt="$(sros_cmd "${n}" "show router route-table 1.1.1.1/32" || true)"
  if echo "${base_rt}" | grep -q "No. of Routes: 0"; then
    pass "${n}: Base router has ZERO Internet route for 1.1.1.1/32"
  else
    fail "${n}: Base router unexpectedly contains 1.1.1.1/32!"
  fi
done

# ----------------------------------------------------------------------------
# 8. Optional Failover Test (--failover)
# ----------------------------------------------------------------------------
if [[ "${RUN_FAILOVER}" -eq 1 ]]; then
  log_section "8. Failover Test: Site 1 Firewall Outage -> Site 2 FW/ISP Failover"
  info "Bringing down site1-fw inside/outside links (eth1, eth2, eth3, eth4)..."
  linux_cmd site1-fw "ip link set eth1 down; ip link set eth2 down; ip link set eth3 down; ip link set eth4 down"
  sleep 8

  for cust in site1-custA site1-custB site3-custA site3-custB; do
    src_lo="${CUST_LO[${cust}]}"
    if sros_ping "${cust}" "8.8.8.8" "${src_lo}" && sros_ping "${cust}" "1.1.1.1" "${src_lo}"; then
      pass "Failover OK: ${cust} (${src_lo}) reaches 1.1.1.1 & 8.8.8.8 via Site 2 FW/ISP"
    else
      fail "Failover FAILED: ${cust} (${src_lo}) lost Internet during Site 1 FW outage"
    fi
  done

  fw2_fo_ct="$(linux_cmd site2-fw "conntrack -L 2>/dev/null" || true)"
  if echo "${fw2_fo_ct}" | grep -q "10.10.11.1" && echo "${fw2_fo_ct}" | grep -q "10.10.13.1"; then
    pass "site2-fw conntrack confirms Site 1 (10.10.11.1) and Site 3 (10.10.13.1) failed over to Site 2 FW"
  else
    fail "site2-fw conntrack did not observe Site 1 / Site 3 failover flows"
  fi

  info "Restoring site1-fw links and re-applying fw-init.sh..."
  linux_cmd site1-fw "ip link set eth1 up; ip link set eth2 up; ip link set eth3 up; ip link set eth4 up; /usr/local/bin/fw-init.sh"
  info "Waiting for SR-1 cpe-check recovery & VPRN 999 eBGP re-advertisement of 198.51.100.0/24 to isp1..."
  for _ in $(seq 1 40); do
    if linux_cmd isp1 "vtysh -c 'show ip bgp 198.51.100.0/24'" | grep -q "192.0.2.1"; then
      break
    fi
    sleep 1
  done
  sleep 2

  if sros_ping site1-custA "1.1.1.1" "10.10.11.1" && sros_ping site3-custA "1.1.1.1" "10.10.13.1"; then
    pass "Recovery OK: Site 1 and Site 3 Internet reachability restored (198.51.100.0/24 re-advertised to isp1)"
  else
    fail "Recovery FAILED after bringing site1-fw back up"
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
