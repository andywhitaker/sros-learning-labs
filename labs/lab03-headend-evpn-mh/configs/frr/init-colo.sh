#!/usr/bin/env bash
set -euo pipefail

# Remove Docker management default route so customer routing is self-contained
ip route del default dev eth0 2>/dev/null || true

sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# Create 802.3ad LACP bond0 facing sr1a (eth1) and sr1b (eth2)
ip link del bond0 2>/dev/null || true
ip link add bond0 type bond mode 802.3ad miimon 100 lacp_rate fast lacp_active on xmit_hash_policy layer3+4 min_links 1

ip link set eth1 down
ip link set eth2 down
ip link set eth1 master bond0
ip link set eth2 master bond0
ip link set bond0 up
ip link set eth1 up
ip link set eth2 up

# Create customer trunk 802.1Q VLAN subinterfaces on bond0 (VLAN 11 -> Site 1, VLAN 12 -> Site 2)
ip link add link bond0 name bond0.11 type vlan id 11
ip link add link bond0 name bond0.12 type vlan id 12
ip link set bond0.11 up
ip link set bond0.12 up

# Allow zebra to learn new netlink interfaces, then apply frr.conf
sleep 0.5
for _ in $(seq 1 20); do
  if vtysh -c "show version" >/dev/null 2>&1; then
    break
  fi
  sleep 0.5
done
vtysh -b
