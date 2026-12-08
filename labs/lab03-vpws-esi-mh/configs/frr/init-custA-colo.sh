#!/bin/sh
set -eu

# Remove Docker management default route
ip route del default dev eth0 2>/dev/null || true

sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || true
sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null || true
sysctl -qw net.ipv4.conf.default.rp_filter=0 2>/dev/null || true

# Single-homed dot1q trunk to sr2a:1/1/c4/1 (VLAN 11)
ip link set eth1 up
if ! ip link show eth1.11 >/dev/null 2>&1; then
  ip link add link eth1 name eth1.11 type vlan id 11
fi
ip link set eth1.11 up

# Give zebra netlink a moment to register eth1.11 before applying FRR config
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
