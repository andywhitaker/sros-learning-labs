---
title: "Lab 4 — End-to-End SR-MPLS & EVPN-VPWS to Remote 7250 IXR-e2n Access PEs"
duration: 35m
---

In Labs 1 through 3, the remote `7250 IXR-e2n` access nodes only bridged raw Layer 2 frames back to the headend `7750 SR-1` pair. This lab pushes **IS-IS Level-2**, **Segment Routing (SR-ISIS)**, **iBGP EVPN**, and **RFC 8214 EVPN-VPWS** all the way out to the four remote access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)).

What changes in the network:
- **Headend ESI pair & BGP Route Reflectors** ([sr1a](node:sr1a) and [sr1b](node:sr1b)): run two independent All-Active LACP ESIs toward the colocated customer routers ([custA-colo](node:custA-colo) on `ESI-CUSTA-COLO`, [custB-colo](node:custB-colo) on `ESI-CUSTB-COLO`), act as redundant **iBGP EVPN Route Reflectors** (`cluster-id 10.255.0.11` and `.12`) for the four remote IXR-e2n PEs, and protect both ESI LAGs with `oper-group "CORE-EVPN"`.
- **Aggregation switch** ([agg1](node:agg1)): stays pure Layer 2 (`mtu 9212`), switching each remote IXR-e2n's MPLS underlay link onto its own per-site VLAN (`101`, `102`, `201`, `202`) up to routed dot1q subinterfaces on [sr1a](node:sr1a) and [sr1b](node:sr1b).
- **Remote access PEs** ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)): each runs full SR OS IS-IS + SR-ISIS (`16031`/`16032`/`16041`/`16042`) and terminates its customer's RFC 8214 EVPN-VPWS right at the access edge with `ecmp 2` aliasing across both headend PEs.
- **Customer-managed routers** ([custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)): lightweight FRR containers that route site-to-site through their dual-homed colocated hub routers (`bond0.11` and `bond0.12`).

> **Connecting to SR OS nodes**: Right-click any SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and choose **SSH** (`admin` / `admin`). Command blocks targeting [agg1](node:agg1) and the six FRR customer routers can be run directly from this guide.

## Architecture and addressing cheat sheet

Every SP router in this lab — both headend `7750 SR-1` nodes and all four remote `7250 IXR-e2n` access PEs — participates in one unified **IS-IS Level-2** (`49.0001`) + **SR-ISIS** (SRGB `16000–23999`, TI-LFA) underlay:

| Node | Role | System / Loopback IP | SR Node SID | Underlay / Access Interfaces |
|---|---|---|---|---|
| [sr1a](node:sr1a) | Headend PE-A / RR | `10.255.0.11/32` | `16011` (idx `11`) | `c1/1` (`10.0.11.0/31` -> `sr1b`), `c2/1:101` (`10.0.101.0/31` -> `ixr-a1`), `c2/1:201` (`10.0.201.0/31` -> `ixr-b1`), `lag-1`/`lag-2` -> colos |
| [sr1b](node:sr1b) | Headend PE-B / RR | `10.255.0.12/32` | `16012` (idx `12`) | `c1/1` (`10.0.11.1/31` -> `sr1a`), `c2/1:102` (`10.0.102.0/31` -> `ixr-a2`), `c2/1:202` (`10.0.202.0/31` -> `ixr-b2`), `lag-1`/`lag-2` -> colos |
| [agg1](node:agg1) | L2 Underlay Switch | — | — | `mtu 9212`; `e1-1` (VLAN `101`/`201` -> `sr1a`), `e1-2` (VLAN `102`/`202` -> `sr1b`), `e1-3..6` -> IXRs |
| [ixr-a1](node:ixr-a1) | Remote PE (Cust-A S1) | `10.255.0.31/32` | `16031` (idx `31`) | `c1/1` (`10.0.101.1/31` -> `sr1a`), `c2/1` (`sap` -> `ce-a1`) |
| [ixr-a2](node:ixr-a2) | Remote PE (Cust-A S2) | `10.255.0.32/32` | `16032` (idx `32`) | `c1/1` (`10.0.102.1/31` -> `sr1b`), `c2/1` (`sap` -> `ce-a2`) |
| [ixr-b1](node:ixr-b1) | Remote PE (Cust-B S1) | `10.255.0.41/32` | `16041` (idx `41`) | `c1/1` (`10.0.201.1/31` -> `sr1a`), `c2/1` (`sap` -> `ce-b1`) |
| [ixr-b2](node:ixr-b2) | Remote PE (Cust-B S2) | `10.255.0.42/32` | `16042` (idx `42`) | `c1/1` (`10.0.202.1/31` -> `sr1b`), `c2/1` (`sap` -> `ce-b2`) |
| [custA-colo](node:custA-colo) | Cust-A Colo Hub | `10.10.10.1/32` | — | `bond0` (`eth1`+`eth2` LACP), `bond0.11` (`10.10.1.1/30`), `bond0.12` (`10.10.2.1/30`) |
| [custB-colo](node:custB-colo) | Cust-B Colo Hub | `10.20.10.1/32` | — | `bond0` (`eth1`+`eth2` LACP), `bond0.11` (`10.20.1.1/30`), `bond0.12` (`10.20.2.1/30`) |
| [ce-a1](node:ce-a1) / [ce-a2](node:ce-a2) | Cust-A Remote CEs | `10.10.11.1` / `10.10.12.1` | — | `eth1`: `10.10.1.2/30` / `10.10.2.2/30` (default gw -> `custA-colo`) |
| [ce-b1](node:ce-b1) / [ce-b2](node:ce-b2) | Cust-B Remote CEs | `10.20.11.1` / `10.20.12.1` | — | `eth1`: `10.20.1.2/30` / `10.20.2.2/30` (default gw -> `custB-colo`) |

### RFC 8214 EVPN-VPWS service mapping

| Service | ID / EVI | Route Target | Headend Pair (`sr1a` & `sr1b`) | Remote Access PE (`7250 IXR-e2n`) |
|---|---|---|---|---|
| `CUST-A-SITE1` | `101` | `target:65000:101` | `ESI-CUSTA-COLO`, `sap lag-1:11`, local `11` -> remote `101` | [ixr-a1](node:ixr-a1): `sap 1/1/c2/1`, local `101` -> remote `11` (`ecmp 2`) |
| `CUST-A-SITE2` | `102` | `target:65000:102` | `ESI-CUSTA-COLO`, `sap lag-1:12`, local `12` -> remote `102` | [ixr-a2](node:ixr-a2): `sap 1/1/c2/1`, local `102` -> remote `12` (`ecmp 2`) |
| `CUST-B-SITE1` | `201` | `target:65000:201` | `ESI-CUSTB-COLO`, `sap lag-2:11`, local `11` -> remote `201` | [ixr-b1](node:ixr-b1): `sap 1/1/c2/1`, local `201` -> remote `11` (`ecmp 2`) |
| `CUST-B-SITE2` | `202` | `target:65000:202` | `ESI-CUSTB-COLO`, `sap lag-2:12`, local `12` -> remote `202` | [ixr-b2](node:ixr-b2): `sap 1/1/c2/1`, local `202` -> remote `12` (`ecmp 2`) |

## Verify L2 underlay transport on agg1

Unlike Labs 1–3, [agg1](node:agg1) does not touch customer VLANs at all. It simply transports each remote IXR-e2n's MPLS underlay link onto a per-site VLAN (`101`, `102`, `201`, `202`) up to [sr1a](node:sr1a) or [sr1b](node:sr1b) with `mtu 9212` so MPLS-labeled frames pass cleanly.

Check that all four underlay `mac-vrf` instances are up on [agg1](node:agg1):

```sh exec=agg1
sr_cli -d "show network-instance summary"
```

Confirm jumbo MTU (`9212`) across all six underlay transport ports (`ethernet-1/1` through `ethernet-1/6`):

```sh exec=agg1
sr_cli -d "info from state interface ethernet-1/* mtu"
```

## Verify end-to-end IS-IS and SR-ISIS across all 6 SP routers

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`) and inspect the IS-IS underlay, Prefix-SIDs, and SR-ISIS tunnel table:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

What to look for on [sr1a](node:sr1a):
- **3 `L2 Up` adjacencies**: [sr1b](node:sr1b) (metric `10`), [ixr-a1](node:ixr-a1) (VLAN `101`, metric `100`), and [ixr-b1](node:ixr-b1) (VLAN `201`, metric `100`).
- **6 Prefix-SIDs** in the SR-ISIS database: `10.255.0.11` (`16011`), `.12` (`16012`), `.31` (`16031`), `.32` (`16032`), `.41` (`16041`), and `.42` (`16042`).
- **5 remote `isis (0)` tunnels** installed in the tunnel table.

Now SSH to a remote access PE such as [ixr-a1](node:ixr-a1) (`admin` / `admin`) and run the same three commands:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

Notice that even though [ixr-a1](node:ixr-a1) only has one physical uplink (to [sr1a](node:sr1a)), it installs SR-ISIS tunnels to **both** [sr1a](node:sr1a) (`10.255.0.11`, 1 hop) and [sr1b](node:sr1b) (`10.255.0.12`, 2 hops via `sr1a -> sr1b` using SID `16012`).

## Verify headend LACP ESIs, BGP EVPN RRs, and remote ECMP aliasing

First check the 802.3ad LACP `bond0` interfaces on both colocated customer routers directly from this guide. Because [sr1a](node:sr1a) and [sr1b](node:sr1b) share LACP `system-id 00:00:00:00:00:11` on `lag-1` and `00:00:00:00:00:22` on `lag-2`, each customer router bundles `eth1` and `eth2` into a single 2-port aggregator:

```sh exec=custA-colo
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports|Partner Mac"
```

```sh exec=custB-colo
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports|Partner Mac"
```

Next, on [sr1a](node:sr1a) (and [sr1b](node:sr1b)), verify the 5 Established iBGP EVPN RR sessions, both All-Active ESIs, EVPN Type-4 peer discovery, and `oper-group "CORE-EVPN"`:

```text
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment name "ESI-CUSTA-COLO"
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
show service oper-group "CORE-EVPN"
```

Now inspect dual-PE ECMP aliasing directly on a remote `7250 IXR-e2n` Access PE — for example [ixr-a1](node:ixr-a1) (Epipe `101`) or [ixr-b2](node:ixr-b2) (Epipe `202`):

```text
show router bgp summary family evpn
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
```

Both `10.255.0.11` ([sr1a](node:sr1a)) and `10.255.0.12` ([sr1b](node:sr1b)) appear `Up` over `isis:` tunnels — meaning the remote access PE natively load-balances across the dual-homed headend ESI pair using end-to-end SR-MPLS.

## Test end-to-end customer reachability and isolation

Customer traffic flows from each remote FRR CE into its local `7250 IXR-e2n` Epipe SAP, gets pushed across SR-ISIS + EVPN-VPWS to [sr1a](node:sr1a)/[sr1b](node:sr1b), egresses tagged VLAN `11` or `12` onto `bond0`, and routes site-to-site through [custA-colo](node:custA-colo) or [custB-colo](node:custB-colo).

Test Customer A from [ce-a1](node:ce-a1) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across to [ce-a2](node:ce-a2) (`10.10.12.1`):

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 10.10.10.1 && ping -c 3 -I 10.10.11.1 10.10.12.1
```

Test Customer B from [ce-b1](node:ce-b1) to [custB-colo](node:custB-colo) (`10.20.10.1`) and across to [ce-b2](node:ce-b2) (`10.20.12.1`):

```sh exec=ce-b1
ping -c 3 -I 10.20.11.1 10.20.10.1 && ping -c 3 -I 10.20.11.1 10.20.12.1
```

Verify strict tenant isolation (Customer A cannot reach Customer B, expect 100% packet loss):

```sh exec=ce-a1
ping -c 2 -W 1 -I 10.10.11.1 10.20.10.1 || true
```

## Failover exercise: headend colo ESI outage on sr1a

Shut both colocated customer-facing ports (`1/1/c3/1` for `ESI-CUSTA-COLO` and `1/1/c4/1` for `ESI-CUSTB-COLO`) on [sr1a](node:sr1a). Because [sr1a](node:sr1a) stays up in the IS-IS/SR-ISIS underlay, watch how EVPN Type-1 mass-withdrawal tells all four remote `7250 IXR-e2n` PEs to steer 100% of traffic to [sr1b](node:sr1b) — including [ixr-a1](node:ixr-a1) and [ixr-b1](node:ixr-b1), whose MPLS frames now transit [sr1a](node:sr1a) as a pure SR-MPLS LSR (SID `16012`) to reach [sr1b](node:sr1b)!

1. On [sr1a](node:sr1a), disable both colo ESI access ports:

```text
configure exclusive
port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable
commit
```

2. Confirm [custA-colo](node:custA-colo) `bond0` drops to 1 active port (`eth2` -> [sr1b](node:sr1b)):

```sh exec=custA-colo
cat /proc/net/bonding/bond0 | grep -E "MII Status|Slave Interface|Number of ports"
```

3. On [ixr-a1](node:ixr-a1), verify `10.255.0.11` ([sr1a](node:sr1a)) was withdrawn and only `10.255.0.12` ([sr1b](node:sr1b)) remains active over its SR-ISIS tunnel:

```text
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
```

4. Confirm zero packet loss for both Customer A ([ce-a1](node:ce-a1) <-> [ce-a2](node:ce-a2)) and Customer B ([ce-b1](node:ce-b1) <-> [ce-b2](node:ce-b2)) during the outage:

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 10.10.12.1
```

```sh exec=ce-b1
ping -c 3 -I 10.20.11.1 10.20.12.1
```

5. Restore `1/1/c3/1` and `1/1/c4/1` on [sr1a](node:sr1a) and verify both ESIs, both `bond0` links, and dual-PE ECMP aliasing across all four IXR-e2n PEs recover cleanly:

```text
configure exclusive
port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable
commit
```

To run the full automated baseline and failover verification suite from a host terminal in `labs/lab04-sr-mpls-remote-pe`:

```sh
make verify
make verify-failover
```
