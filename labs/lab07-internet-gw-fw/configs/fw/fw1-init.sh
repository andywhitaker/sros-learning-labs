#!/usr/bin/env bash
set -euo pipefail

# Lab 7 Stand-In Stateful NAT Firewall (fw1)
# Inside VLAN trunks (Customer VPRN-100 & VPRN-200):
#   eth1 -> sr1a:1/1/c5/1 (VLAN 1000 VPRN-100, VLAN 2000 VPRN-200)
#   eth2 -> sr1b:1/1/c5/1 (VLAN 1000 VPRN-100, VLAN 2000 VPRN-200)
# Outside links (Dedicated Internet VPRN-999):
#   eth3 -> sr1a:1/1/c6/1 (198.51.100.2/30 <-> 198.51.100.1/30)
#   eth4 -> sr1b:1/1/c6/1 (198.51.100.6/30 <-> 198.51.100.5/30)
# Stateful SNAT Pool:
#   Customer A (10.10.0.0/16) -> 198.51.100.10
#   Customer B (10.20.0.0/16) -> 198.51.100.20

sysctl -w net.ipv4.ip_forward=1 >/dev/null
sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null
sysctl -w net.ipv4.conf.default.rp_filter=0 >/dev/null
sysctl -w net.ipv4.conf.all.ignore_routes_with_linkdown=1 >/dev/null 2>&1 || true
sysctl -w net.netfilter.nf_conntrack_icmp_timeout=180 >/dev/null 2>&1 || true

for ifc in eth1 eth2 eth3 eth4; do
    ip link set dev "${ifc}" up
    sysctl -w "net.ipv4.conf.${ifc}.rp_filter=0" >/dev/null
done

for parent in eth1 eth2; do
    for vid in 1000 2000; do
        subif="${parent}.${vid}"
        if ! ip link show "${subif}" >/dev/null 2>&1; then
            ip link add link "${parent}" name "${subif}" type vlan id "${vid}"
        fi
        ip link set dev "${subif}" up
        sysctl -w "net.ipv4.conf.${subif}.rp_filter=0" >/dev/null
    done
done

ip addr replace 10.10.250.2/30 dev eth1.1000
ip addr replace 10.20.250.2/30 dev eth1.2000
ip addr replace 10.10.250.6/30 dev eth2.1000
ip addr replace 10.20.250.6/30 dev eth2.2000

ip addr replace 198.51.100.2/30 dev eth3
ip addr replace 198.51.100.6/30 dev eth4

ip addr replace 198.51.100.10/32 dev lo
ip addr replace 198.51.100.20/32 dev lo

# Remove Docker management default route so Internet traffic never leaks via eth0
while ip route del default 2>/dev/null; do :; done
while ip route del 10.10.0.0/16 2>/dev/null; do :; done
while ip route del 10.20.0.0/16 2>/dev/null; do :; done

# Primary (sr1a metric 100) and backup (sr1b metric 200) routes
ip route add default via 198.51.100.1 dev eth3 metric 100
ip route add default via 198.51.100.5 dev eth4 metric 200

ip route add 10.10.0.0/16 via 10.10.250.1 dev eth1.1000 metric 100
ip route add 10.10.0.0/16 via 10.10.250.5 dev eth2.1000 metric 200

ip route add 10.20.0.0/16 via 10.20.250.1 dev eth1.2000 metric 100
ip route add 10.20.0.0/16 via 10.20.250.5 dev eth2.2000 metric 200

nft -f - <<'EOF'
flush ruleset

table inet filter {
    chain forward {
        type filter hook forward priority filter; policy drop;

        # Permit stateful return flows
        ct state established,related accept

        # Explicitly block lateral traffic between Customer A (VLAN 1000) and Customer B (VLAN 2000)
        iifname { "eth1.1000", "eth2.1000" } oifname { "eth1.2000", "eth2.2000" } counter drop
        iifname { "eth1.2000", "eth2.2000" } oifname { "eth1.1000", "eth2.1000" } counter drop

        # Permit Customer A outbound to Internet VPRN-999
        iifname { "eth1.1000", "eth2.1000" } oifname { "eth3", "eth4" } ip saddr 10.10.0.0/16 counter accept

        # Permit Customer B outbound to Internet VPRN-999
        iifname { "eth1.2000", "eth2.2000" } oifname { "eth3", "eth4" } ip saddr 10.20.0.0/16 counter accept

        # Default deny all other forwarded traffic
        counter drop
    }
}

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;

        # Stateful SNAT per customer to public NAT pool
        oifname { "eth3", "eth4" } ip saddr 10.10.0.0/16 counter snat to 198.51.100.10
        oifname { "eth3", "eth4" } ip saddr 10.20.0.0/16 counter snat to 198.51.100.20
    }
}
EOF

# Background next-hop health monitor matching SR OS cpe-check (1s interval, 2 drops)
# Required because SR-SIM admin-down does not drop peer Linux veth carrier.
if [[ -f /tmp/fw-nh-monitor.pid ]]; then
    old_pid="$(cat /tmp/fw-nh-monitor.pid 2>/dev/null || true)"
    if [[ -n "${old_pid}" ]] && kill -0 "${old_pid}" 2>/dev/null; then
        kill "${old_pid}" 2>/dev/null || true
    fi
fi

setsid /bin/sh -c '
fail_out=0
fail_a=0
fail_b=0
while true; do
    if ping -c 1 -W 1 -I eth3 198.51.100.1 >/dev/null 2>&1; then
        fail_out=0
        ip route replace default via 198.51.100.1 dev eth3 metric 100 2>/dev/null || true
    else
        fail_out=$((fail_out + 1))
        if [ "$fail_out" -ge 2 ]; then
            ip route del default via 198.51.100.1 dev eth3 metric 100 2>/dev/null || true
        fi
    fi

    if ping -c 1 -W 1 -I eth1.1000 10.10.250.1 >/dev/null 2>&1; then
        fail_a=0
        ip route replace 10.10.0.0/16 via 10.10.250.1 dev eth1.1000 metric 100 2>/dev/null || true
    else
        fail_a=$((fail_a + 1))
        if [ "$fail_a" -ge 2 ]; then
            ip route del 10.10.0.0/16 via 10.10.250.1 dev eth1.1000 metric 100 2>/dev/null || true
        fi
    fi

    if ping -c 1 -W 1 -I eth1.2000 10.20.250.1 >/dev/null 2>&1; then
        fail_b=0
        ip route replace 10.20.0.0/16 via 10.20.250.1 dev eth1.2000 metric 100 2>/dev/null || true
    else
        fail_b=$((fail_b + 1))
        if [ "$fail_b" -ge 2 ]; then
            ip route del 10.20.0.0/16 via 10.20.250.1 dev eth1.2000 metric 100 2>/dev/null || true
        fi
    fi

    sleep 1
done
' </dev/null >/dev/null 2>&1 &
echo $! > /tmp/fw-nh-monitor.pid

echo "[fw1] Initialized successfully."
