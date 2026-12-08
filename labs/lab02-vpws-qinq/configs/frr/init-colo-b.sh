#!/bin/sh
set -eu

# Remove Docker management default route
ip route del default dev eth0 2>/dev/null || true

# Enable IPv4 forwarding
sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true

# Bring up physical QinQ trunk and create double-tagged 802.1Q-in-802.1Q subinterfaces
ip link set eth1 up
for stag in 201 202; do
  if ! ip link show "eth1.${stag}" >/dev/null 2>&1; then
    ip link add link eth1 name "eth1.${stag}" type vlan protocol 802.1Q id "${stag}"
  fi
  ip link set "eth1.${stag}" up
  for ctag in 10 20; do
    if ! ip link show "eth1.${stag}.${ctag}" >/dev/null 2>&1; then
      ip link add link "eth1.${stag}" name "eth1.${stag}.${ctag}" type vlan protocol 802.1Q id "${ctag}"
    fi
    ip link set "eth1.${stag}.${ctag}" up
  done
done

# Wait briefly for FRR daemons to accept vtysh connections
i=0
while [ "${i}" -lt 20 ]; do
  if vtysh -c "show version" >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 0.5
done
sleep 0.5

vtysh -b
