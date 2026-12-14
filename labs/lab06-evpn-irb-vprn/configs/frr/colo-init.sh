#!/usr/bin/env bash
set -euo pipefail

# Colocated Customer Router Init (802.3ad LACP bond0 -> sr1a & sr1b)
# Removes Docker management default route so customer traffic never leaks via eth0.
while ip route del default dev eth0 2>/dev/null; do :; done

sysctl -w net.ipv4.conf.all.rp_filter=0 >/dev/null 2>&1 || true
sysctl -w net.ipv4.conf.default.rp_filter=0 >/dev/null 2>&1 || true

if ! ip link show bond0 >/dev/null 2>&1; then
    ip link add bond0 type bond mode 802.3ad miimon 100 lacp_rate fast xmit_hash_policy layer3+4
fi

for member in eth1 eth2; do
    if ip link show "${member}" >/dev/null 2>&1; then
        ip link set "${member}" down
        ip link set "${member}" master bond0 2>/dev/null || true
    fi
done

ip link set bond0 up
for member in eth1 eth2; do
    if ip link show "${member}" >/dev/null 2>&1; then
        ip link set "${member}" up
    fi
done

# Apply integrated FRR configuration now that bond0 is present
vtysh -b
