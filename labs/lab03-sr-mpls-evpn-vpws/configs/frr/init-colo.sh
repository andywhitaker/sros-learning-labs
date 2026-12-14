#!/bin/sh
set -eu

# Remove Docker management default route so customer routing uses only lab links
ip route del default dev eth0 2>/dev/null || true

# Enable IPv4 forwarding for hub-and-spoke L3 routing between remote sites
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# Bring up physical trunk and create customer-chosen 802.1Q VLAN subinterfaces (11 & 12)
ip link set eth1 up
for vid in 11 12; do
  if ! ip link show "eth1.${vid}" >/dev/null 2>&1; then
    ip link add link eth1 name "eth1.${vid}" type vlan protocol 802.1Q id "${vid}"
  fi
  ip link set "eth1.${vid}" up
done

# Wait briefly for FRR daemons (zebra/mgmtd/staticd) to accept vtysh connections
i=0
while [ "${i}" -lt 20 ]; do
  if vtysh -c "show version" >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 0.5
done
sleep 0.5

# Apply /etc/frr/frr.conf now that VLAN subinterfaces exist
vtysh -b
