#!/bin/sh
set -eu

# Remove Docker management default route
ip route del default dev eth0 2>/dev/null || true

sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || true
sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null || true
sysctl -qw net.ipv4.conf.default.rp_filter=0 2>/dev/null || true

# Dual-homed Linux 802.3ad LACP bond0 across sr2a:1/1/c5/1 (eth1) & sr2b:1/1/c5/1 (eth2)
if ! ip link show bond0 >/dev/null 2>&1; then
  ip link add bond0 address 02:bb:00:00:00:01 type bond \
    mode 802.3ad lacp_rate fast miimon 100 xmit_hash_policy layer3+4 ad_select stable
fi

if [ ! -e /sys/class/net/eth1/master ]; then
  ip link set eth1 down
  ip link set eth1 master bond0
fi
if [ ! -e /sys/class/net/eth2/master ]; then
  ip link set eth2 down
  ip link set eth2 master bond0
fi
ip link set bond0 up

# Customer B VLAN subinterfaces over bond0 (VLAN 11 -> Site 1, VLAN 12 -> Site 2)
if ! ip link show bond0.11 >/dev/null 2>&1; then
  ip link add link bond0 name bond0.11 type vlan id 11
fi
ip link set bond0.11 up

if ! ip link show bond0.12 >/dev/null 2>&1; then
  ip link add link bond0 name bond0.12 type vlan id 12
fi
ip link set bond0.12 up

# Give zebra netlink a moment to register bond0.11 / bond0.12 before applying FRR config
sleep 0.5
i=0
while [ "$i" -lt 20 ]; do
  if vtysh -c "show version" >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 0.5
done

vtysh -b
