---
title: "Lab 6: EVPN-IRB, Customer VPRNs, FW NAT Hairpin & Internet VPRN-999"
duration: 40m
---

Lab 6 builds directly on Lab 5's 13-node end-to-end SR-ISIS EVPN E-LAN fabric by adding **SP Layer 3 routing (`VPRN-100` & `VPRN-200` with Anycast IRB)**, a dual-homed **stateful NAT firewall ([fw1](node:fw1))**, and an isolated **Internet `VPRN-999`** peering via eBGP with [isp1](node:isp1) (`AS 65501`).

Every customer router ([custA-colo](node:custA-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [custB-colo](node:custB-colo), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) now has just a single static default route pointing to the SP Anycast IRB (`10.10.0.1` / `10.20.0.1`). Inter-site loopback traffic rides **MP-BGP VPN-IPv4 over SR-ISIS**, while Internet traffic hairpins through [fw1](node:fw1) into `VPRN-999` — leaving `router "Base"` on all six SP routers completely free of Internet routes.

> **Connecting to SR OS nodes**: Right-click any SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and choose **SSH** (`admin` / `admin`). Commands targeting [agg1](node:agg1), [fw1](node:fw1), [isp1](node:isp1), and all six FRR customer routers can be run directly from this guide.

## Architecture and port cheat sheet

| Headend Port (`sr1a` / `sr1b`) | Peer | Mode / Encap | Role |
|---|---|---|---|
| `1/1/c1/1` | [sr1b](node:sr1b) / [sr1a](node:sr1a) | `network` (`null`) | Intra-headend IS-IS L2 (metric `10`), SR-ISIS, `CORE-EVPN` |
| `1/1/c2/1` | [agg1](node:agg1) `e1-1` / `e1-2` | `network` (`dot1q`, `mtu 9004`) | MPLS underlay to remote IXR-e2n PEs (VLANs `101`/`201`, `102`/`202`) |
| `1/1/c3/1` | [custA-colo](node:custA-colo) `eth1`/`eth2` | `access` (`null`, `lag-1`) | `ESI-CUSTA-COLO` (`VPLS-100` -> `VPRN-100` IRB) |
| `1/1/c4/1` | [custB-colo](node:custB-colo) `eth1`/`eth2` | `access` (`null`, `lag-2`) | `ESI-CUSTB-COLO` (`VPLS-200` -> `VPRN-200` IRB) |
| `1/1/c5/1` | [fw1](node:fw1) `eth1` / `eth2` | `access` (`dot1q`) | **FW Inside Trunk**: VLAN `1000` (`VPRN-100`), VLAN `2000` (`VPRN-200`) |
| `1/1/c6/1` | [fw1](node:fw1) `eth3` / `eth4` | `access` (`null`) | **Separate FW Outside Port** in **Internet `VPRN-999`** |
| `1/1/c7/1` | [isp1](node:isp1) `eth1` / `eth2` | `access` (`null`) | Upstream eBGP `AS 65501` transit inside **`VPRN-999`** |

Anycast IRB gateways across all customer PEs: `10.10.0.1/24` (`00:00:5e:00:01:01`) in `VPRN-100`, `10.20.0.1/24` (`00:00:5e:00:02:01`) in `VPRN-200`.

## Verify underlay, EVPN + VPN-IPv4, and Anycast IRB

Confirm [agg1](node:agg1) underlay MAC-VRFs are up:

```sh exec=agg1
sr_cli -d "show network-instance summary"
```

SSH to [sr1a](node:sr1a) (`admin` / `admin`) and verify IS-IS L2 + SR-ISIS (`16011`–`16042`), BOTH `evpn` and `vpn-ipv4` iBGP Route Reflection sessions (5 Established each), `ESI-CUSTA/B-COLO`, and all five services (`VPLS-100/200`, `VPRN-100/200`, `VPRN-999`):

```text
show router isis prefix-sids
show router bgp summary family evpn
show router bgp summary family vpn-ipv4
show service system bgp-evpn ethernet-segment
show service service-using
```

## Test SP VPRN loopback-to-loopback routing and EvL[I] ARP sync

Because every customer router only carries `0.0.0.0/0 -> 10.{10,20}.0.1`, loopback-to-loopback pings between sites prove **Anycast IRB + MP-BGP VPN-IPv4 over SR-ISIS**.

Ping across Customer A loopbacks from [ce-a1](node:ce-a1) (`10.10.11.1`) to [ce-a2](node:ce-a2) (`10.10.12.1`) and [custA-colo](node:custA-colo) (`10.10.10.1`):

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 10.10.12.1 && ping -c 3 -I 10.10.11.1 10.10.10.1
```

Ping across Customer B loopbacks from [ce-b1](node:ce-b1) (`10.20.11.1`) to [ce-b2](node:ce-b2) (`10.20.12.1`) and [custB-colo](node:custB-colo) (`10.20.10.1`):

```sh exec=ce-b1
ping -c 3 -I 10.20.11.1 10.20.12.1 && ping -c 3 -I 10.20.11.1 10.20.10.1
```

Confirm strict multi-tenant isolation (blocked across both VPRNs and [fw1](node:fw1) lateral drop rules):

```sh exec=ce-a1
ping -c 2 -W 1 -I 10.10.11.1 10.20.11.1 || echo "Isolated as expected"
```

On [sr1a](node:sr1a) and [sr1b](node:sr1b), inspect `VPRN-100` ARP synchronization (`EvL[I]` / EVPN local-ES sync for `10.10.0.10`) and VPN-IPv4 routes:

```text
show router 100 arp
show router 100 route-table
```

## Verify Internet VPRN-999 and Base router isolation

Inspect [isp1](node:isp1) (`AS 65501`) to confirm eBGP is Established to BOTH [sr1a](node:sr1a) (`192.0.2.1`) and [sr1b](node:sr1b) (`192.0.2.5`) and receiving the public NAT pool `198.51.100.0/24` via ECMP:

```sh exec=isp1
vtysh -c "show ip bgp summary" -c "show ip bgp 198.51.100.0/24"
```

SSH to [sr1a](node:sr1a) and contrast `VPRN-999` (which holds `0.0.0.0/0`, `1.1.1.1/32`, `8.8.8.8/32`, `198.18.10.0/24`, and `198.51.100.0/24`) against `router "Base"` (`No. of Routes: 0` for `1.1.1.1/32`):

```text
show router 999 bgp summary family ipv4
show router 999 route-table
show router route-table 1.1.1.1/32
```

Then check [ixr-a1](node:ixr-a1) to confirm remote Access PEs automatically learn `0.0.0.0/0` in `VPRN-100` over SR-ISIS while keeping `router "Base"` free of Internet routes:

```text
show router 100 route-table 0.0.0.0/0
show router route-table 1.1.1.1/32
```

## Test end-to-end Internet reachability and stateful SNAT on fw1

Test Internet reachability (`1.1.1.1`, `8.8.8.8`, `198.18.10.1`) from both remote CEs and colocated routers:

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 1.1.1.1 && ping -c 3 -I 10.10.11.1 8.8.8.8 && ping -c 3 -I 10.10.11.1 198.18.10.1
```

```sh exec=custA-colo
ping -c 3 -I 10.10.10.1 1.1.1.1 && ping -c 3 -I 10.10.10.1 8.8.8.8
```

```sh exec=ce-b2
ping -c 3 -I 10.20.12.1 1.1.1.1 && ping -c 3 -I 10.20.12.1 8.8.8.8
```

Inspect live stateful SNAT translations (`10.10.* -> 198.51.100.10`, `10.20.* -> 198.51.100.20`) and `nftables` hit counters on [fw1](node:fw1):

```sh exec=fw1
conntrack -L 2>/dev/null | head -n 20
```

```sh exec=fw1
nft list ruleset
```

## Live Headend firewall failover test (cpe-check)

To simulate a Headend firewall link failure on [sr1a](node:sr1a), SSH to [sr1a](node:sr1a) and shut both its FW inside trunk (`1/1/c5/1`) and FW outside port (`1/1/c6/1`):

```text
configure exclusive
port 1/1/c5/1 admin-state disable
port 1/1/c6/1 admin-state disable
commit
```

Within ~3 seconds, SR OS `cpe-check` (`1s`/`drop 2`) withdraws `sr1a`'s `0.0.0.0/0` in `VPRN-100`/`200` and `198.51.100.0/24` from [isp1](node:isp1), while [fw1](node:fw1) shifts return and outbound traffic onto `eth2`/`eth4` via [sr1b](node:sr1b).

Confirm [isp1](node:isp1) now routes `198.51.100.0/24` exclusively via [sr1b](node:sr1b) (`192.0.2.5`) and verify [ce-a1](node:ce-a1) and [custB-colo](node:custB-colo) stay at 0% packet loss:

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 1.1.1.1
```

```sh exec=custB-colo
ping -c 3 -I 10.20.10.1 8.8.8.8
```

Finally, re-enable `1/1/c5/1` and `1/1/c6/1` on [sr1a](node:sr1a) to restore dual-path ECMP:

```text
configure exclusive
port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable
commit
```
