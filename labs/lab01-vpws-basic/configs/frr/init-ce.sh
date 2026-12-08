#!/bin/sh
set -eu

# Remove Docker management default route so customer routing uses only lab links
ip route del default dev eth0 2>/dev/null || true

sysctl -w net.ipv4.ip_forward=1 >/dev/null 2>&1 || true
ip link set eth1 up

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

vtysh -b
