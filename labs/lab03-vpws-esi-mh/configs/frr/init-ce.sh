#!/bin/sh
set -eu

# Remove Docker management default route so FRR installs the customer default route cleanly
ip route del default dev eth0 2>/dev/null || true

sysctl -qw net.ipv4.ip_forward=1 2>/dev/null || true
sysctl -qw net.ipv4.conf.all.rp_filter=0 2>/dev/null || true
sysctl -qw net.ipv4.conf.default.rp_filter=0 2>/dev/null || true

ip link set eth1 up 2>/dev/null || true

# Wait briefly for FRR daemons, then apply integrated config
i=0
while [ "$i" -lt 20 ]; do
  if vtysh -c "show version" >/dev/null 2>&1; then
    break
  fi
  i=$((i + 1))
  sleep 0.5
done

vtysh -b
