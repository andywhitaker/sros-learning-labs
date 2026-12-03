#!/usr/bin/env bash
set -euo pipefail

# Site 1 Stand-In NAT Firewall (site1-fw)
# Inside VLAN trunks:
#   eth1 -> site1-sr1a:1/1/c6/1 (VLAN 1000 Cust-A, VLAN 2000 Cust-B)
#   eth2 -> site1-sr1b:1/1/c6/1 (VLAN 1000 Cust-A, VLAN 2000 Cust-B)
# Outside links (Internet VPRN 999):
#   eth3 -> site1-sr1a:1/1/c7/1 (198.51.100.2/30 <-> 198.51.100.1/30)
#   eth4 -> site1-sr1b:1/1/c7/1 (198.51.100.6/30 <-> 198.51.100.5/30)
# Stateful SNAT Pool:
#   Customer A (10.10.0.0/16) -> 198.51.100.10
#   Customer B (10.20.0.0/16) -> 198.51.100.20

# Enable IPv4 forwarding and disable strict reverse-path filtering
# (required for asymmetric return paths across dual SR-1 peers)
sysctl -w net.ipv4.ip_forward=1 >/dev/null
sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null
sysctl -w net.ipv4.conf.default.rp_filter=0 >/dev/null

# Bring physical interfaces up
for ifc in eth1 eth2 eth3 eth4; do
    ip link set dev "${ifc}" up
    sysctl -w "net.ipv4.conf.${ifc}.rp_filter=0" >/dev/null
done

# Create 802.1Q inside VLAN subinterfaces (idempotent)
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

# Configure inside VLAN subinterface IPs
ip addr replace 10.10.250.2/30 dev eth1.1000
ip addr replace 10.20.250.2/30 dev eth1.2000
ip addr replace 10.10.250.6/30 dev eth2.1000
ip addr replace 10.20.250.6/30 dev eth2.2000

# Configure outside Internet VPRN 999 link IPs
ip addr replace 198.51.100.2/30 dev eth3
ip addr replace 198.51.100.6/30 dev eth4

# Bind Site 1 public SNAT pool IPs on loopback
ip addr replace 198.51.100.10/32 dev lo
ip addr replace 198.51.100.20/32 dev lo

# Remove Docker management default route so Internet traffic never leaks out eth0
while ip route del default 2>/dev/null; do :; done
while ip route del 10.10.0.0/16 2>/dev/null; do :; done
while ip route del 10.20.0.0/16 2>/dev/null; do :; done

# Default route toward Internet VPRN 999 (primary: site1-sr1a, backup: site1-sr1b)
ip route add default via 198.51.100.1 dev eth3 metric 100
ip route add default via 198.51.100.5 dev eth4 metric 200

# Return routes toward Customer A (VPRN 100 via VLAN 1000)
ip route add 10.10.0.0/16 via 10.10.250.1 dev eth1.1000 metric 100
ip route add 10.10.0.0/16 via 10.10.250.5 dev eth2.1000 metric 200

# Return routes toward Customer B (VPRN 200 via VLAN 2000)
ip route add 10.20.0.0/16 via 10.20.250.1 dev eth1.2000 metric 100
ip route add 10.20.0.0/16 via 10.20.250.5 dev eth2.2000 metric 200

# Load nftables security policy & stateful SNAT ruleset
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

        # Permit Customer A outbound to Internet VPRN 999
        iifname { "eth1.1000", "eth2.1000" } oifname { "eth3", "eth4" } ip saddr 10.10.0.0/16 counter accept

        # Permit Customer B outbound to Internet VPRN 999
        iifname { "eth1.2000", "eth2.2000" } oifname { "eth3", "eth4" } ip saddr 10.20.0.0/16 counter accept

        # Default deny all other forwarded traffic
        counter drop
    }
}

table ip nat {
    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;

        # Stateful SNAT per customer to Site 1 public pool
        oifname { "eth3", "eth4" } ip saddr 10.10.0.0/16 counter snat to 198.51.100.10
        oifname { "eth3", "eth4" } ip saddr 10.20.0.0/16 counter snat to 198.51.100.20
    }
}
EOF

echo "[site1-fw] Initialized successfully."
