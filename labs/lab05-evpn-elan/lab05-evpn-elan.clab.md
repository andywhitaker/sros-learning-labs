---
title: "Lab 5: Pure L2 EVPN-MPLS E-LAN (Remote IXR-e2n PEs + Dual-Homed Colo)"
duration: 30m
---

In Lab 4, each remote CE reached its colocated router over its own point-to-point **EVPN-VPWS (`epipe`)** circuit — so site-to-site traffic between remote branches had to hairpin through the colo router.

In Lab 5, we replace those four point-to-point circuits with two multipoint **Pure Layer 2 EVPN-MPLS E-LAN (`VPLS-100` & `VPLS-200`)** broadcast domains across the exact same 13-node end-to-end **IS-IS Level-2 + SR-ISIS** fabric. Every customer's colocated router ([custA-colo](node:custA-colo) / [custB-colo](node:custB-colo)) and both remote CEs ([ce-a1](node:ce-a1)/[ce-a2](node:ce-a2) and [ce-b1](node:ce-b1)/[ce-b2](node:ce-b2)) now share one flat L2 subnet (`10.10.0.0/24` and `10.20.0.0/24`), with **zero SP Layer 3 IRB or VPRN** yet.

> **Connecting to SR OS nodes**: Right-click any SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and choose **SSH** (`admin` / `admin`). Commands targeting [agg1](node:agg1) and the six FRR customer routers can be run directly from this guide.

## Topology and addressing reference

| Role | Nodes | System IP / SID | Customer Subnet / Loopback |
|---|---|---|---|
| **Headend SR-1 ESI Pair & RRs** | [sr1a](node:sr1a), [sr1b](node:sr1b) | `10.255.0.11` (`16011`), `10.255.0.12` (`16012`) | `ESI-CUSTA-COLO` (`lag-1`), `ESI-CUSTB-COLO` (`lag-2`) |
| **MPLS Underlay Switch** | [agg1](node:agg1) | SR Linux `ixrd2l` (`mtu 9212`) | VLANs `101`/`201` (`sr1a`), `102`/`202` (`sr1b`) |
| **Remote IXR-e2n PEs (Cust-A)** | [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2) | `10.255.0.31` (`16031`), `10.255.0.32` (`16032`) | `VPLS-100` (`10100`, EVI `100`, RT `65000:100`) |
| **Remote IXR-e2n PEs (Cust-B)** | [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2) | `10.255.0.41` (`16041`), `10.255.0.42` (`16042`) | `VPLS-200` (`10200`, EVI `200`, RT `65000:200`) |
| **Customer A (Flat L2 E-LAN)** | [custA-colo](node:custA-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2) | — | `10.10.0.10`/`.11`/`.12` (`/24`), Lo `10.10.10`/`.11`/`.12.1` |
| **Customer B (Flat L2 E-LAN)** | [custB-colo](node:custB-colo), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2) | — | `10.20.0.10`/`.11`/`.12` (`/24`), Lo `10.20.10`/`.11`/`.12.1` |

## Verify the end-to-end IS-IS + SR-ISIS underlay

First, check [agg1](node:agg1) to confirm all four per-site MPLS underlay MAC-VRFs are up with jumbo `mtu 9212` so IS-IS padded hellos and MPLS-labeled EVPN frames pass untouched:

```sh exec=agg1
sr_cli -d "show network-instance summary"
```

Next, SSH into [sr1a](node:sr1a) (`admin` / `admin`) and confirm IS-IS Level-2 adjacencies (`sr1b`, `ixr-a1`, `ixr-b1`), all six SR-ISIS Prefix-SIDs (`16011`, `16012`, `16031`, `16032`, `16041`, `16042`), SR-ISIS tunnels, and all five iBGP EVPN sessions:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
```

You can run the same checks on a remote Access PE such as [ixr-a1](node:ixr-a1) — it runs full SR-ISIS and peers with both [sr1a](node:sr1a) and [sr1b](node:sr1b) as BGP EVPN Route Reflectors:

```text
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
```

## Inspect All-Active colo ESIs and pure L2 VPLS services

Check the dual-homed 802.3ad LACP `bond0` on [custA-colo](node:custA-colo) and [custB-colo](node:custB-colo). Both links (`eth1` -> [sr1a](node:sr1a) and `eth2` -> [sr1b](node:sr1b)) aggregate into a single LACP bundle because both SR-1 routers advertise the same LACP `system-id` and `administrative-key`:

```sh exec=custA-colo
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports|Partner Mac"
```

```sh exec=custB-colo
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports|Partner Mac"
```

Now SSH to [sr1a](node:sr1a) and verify `ESI-CUSTA-COLO`, `ESI-CUSTB-COLO`, `oper-group "CORE-EVPN"`, `VPLS-100`/`VPLS-200`, and confirm **zero VPRNs** are present yet:

```text
show service system bgp-evpn ethernet-segment
show service oper-group CORE-EVPN
show service service-using vpls
show service service-using vprn
```

## Test flat L2 broadcast-domain reachability and EVPN Type-2/Type-3 routes

Unlike Lab 4's hub-and-spoke VPWS, [ce-a1](node:ce-a1) and [ce-a2](node:ce-a2) now share `10.10.0.0/24` directly with [custA-colo](node:custA-colo) — remote branches talk PE-to-PE across `ixr-a1 <-> ixr-a2` over SR-ISIS without hairpinning through the colo router!

Test direct L2 subnet and loopback pings from [ce-a1](node:ce-a1) to [ce-a2](node:ce-a2) and [custA-colo](node:custA-colo):

```sh exec=ce-a1
ping -c 3 10.10.0.12 && ping -c 3 10.10.0.10 && ping -c 3 -I 10.10.11.1 10.10.12.1
```

Test Customer B from [ce-b1](node:ce-b1) to [ce-b2](node:ce-b2) and [custB-colo](node:custB-colo):

```sh exec=ce-b1
ping -c 3 10.20.0.12 && ping -c 3 10.20.0.10 && ping -c 3 -I 10.20.11.1 10.20.12.1
```

Inspect the ARP table on [custA-colo](node:custA-colo) to confirm both remote CEs (`10.10.0.11` and `10.10.0.12`) appear directly on `bond0` with zero Customer B leakage:

```sh exec=custA-colo
ip neigh show dev bond0
```

Back on [sr1a](node:sr1a) and [ixr-a1](node:ixr-a1), inspect the EVPN Type-2 MAC routes, Type-3 IMET (Ingress Replication) routes, and live VPLS FDB entries:

```text
show router bgp routes evpn mac
show router bgp routes evpn incl-mcast
show service id 10100 fdb detail
```

## Verify strict tenant isolation

Customer A (`VPLS-100`, RT `65000:100`) and Customer B (`VPLS-200`, RT `65000:200`) remain completely isolated at Layer 2. Confirm [ce-a1](node:ce-a1) cannot reach Customer B (`10.20.0.11` — expected 100% packet loss):

```sh exec=ce-a1
ping -c 2 -W 1 10.20.0.11 || echo "Isolated as expected"
```

## Live Headend ESI colo failover test

To watch EVPN Type-1 AD-per-ES mass-withdrawal and fast LACP failover in action, SSH into [sr1a](node:sr1a) and shut both colo ports (`1/1/c3/1` for [custA-colo](node:custA-colo) and `1/1/c4/1` for [custB-colo](node:custB-colo)):

```text
configure exclusive
port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable
commit
```

Wait 4–5 seconds for fast LACP to converge, then verify [custA-colo](node:custA-colo) `bond0` shifted cleanly to its single surviving uplink (`eth2` -> [sr1b](node:sr1b)) and that remote CEs still reach both colo routers at 0% loss:

```sh exec=custA-colo
cat /proc/net/bonding/bond0 | grep -E "Number of ports|Slave Interface|MII Status"
```

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-b2
ping -c 3 -I 10.20.12.1 10.20.10.1
```

Finally, re-enable `1/1/c3/1` and `1/1/c4/1` on [sr1a](node:sr1a) to restore full All-Active dual-homing:

```text
configure exclusive
port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable
commit
```

Next step: **Lab 6** adds Anycast IRB, Customer VPRNs (`VPRN-100`/`200`), a dual-homed stateful NAT firewall (`fw1`), and an isolated Internet `VPRN-999` (`isp1`) directly on top of this exact 13-node SR-MPLS fabric.
