# Lab 5 — Pure L2 EVPN-MPLS E-LAN (Remote `7250 IXR-e2n` PEs + Dual-Homed Colo Routers)

Lab 5 upgrades Lab 4's point-to-point EVPN-VPWS circuits into multipoint **Pure Layer 2 EVPN-MPLS E-LAN (`VPLS-100` & `VPLS-200`)** — putting each customer's colocated router (`custA-colo` / `custB-colo`) and both remote CE sites (`ce-a1`/`ce-a2`, `ce-b1`/`ce-b2`) onto **one flat L2 broadcast domain** over an end-to-end **IS-IS Level-2 + SR-ISIS** fabric, with **zero SP Layer 3 IRB or VPRN** yet.

> **Interactive Containerlab GUI Lab Guide**: Open [`lab05-evpn-elan.clab.md`](lab05-evpn-elan.clab.md) in the VS Code Containerlab extension (TopoViewer 0.28.1) for a paginated walkthrough with canvas node highlighting and one-click commands on `agg1` and all 6 FRR customer routers.

---

## Topology & Architecture (13 Nodes)

| Layer | Nodes | Platform / Image | Addressing & Role |
|---|---|---|---|
| **SP Headend ESI Pair & RRs** | `sr1a`, `sr1b` | Nokia `7750 SR-1` (`srsim:26.10.R1`) | `10.255.0.11`/`.12` (SIDs `16011`/`16012`), IS-IS L2 + SR-ISIS + TI-LFA, BGP EVPN RRs (`AS 65000`), `ESI-CUSTA-COLO` & `ESI-CUSTB-COLO` (`all-active` LACP), `oper-group "CORE-EVPN"` |
| **SP Underlay Switch** | `agg1` | Nokia SR Linux `ixrd2l` (`26.7.2`) | Pure L2 MPLS underlay transport (`mtu 9212`), switching remote IXR links onto VLANs `101`/`102`/`201`/`202` |
| **Remote SP Access PEs** | `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2` | Nokia `7250 IXR-e2n` (`srsim:26.10.R1`) | `10.255.0.31`/`.32`/`.41`/`.42` (SIDs `16031`/`16032`/`16041`/`16042`), full IS-IS L2 + SR-ISIS + EVPN-MPLS `VPLS-100`/`VPLS-200` |
| **Colocated Customer Routers** | `custA-colo`, `custB-colo` | FRR `10.7.1` | 802.3ad LACP `bond0` (`eth1` -> `sr1a`, `eth2` -> `sr1b`), `10.10.0.10/24` (Lo `10.10.10.1/32`) & `10.20.0.10/24` (Lo `10.20.10.1/32`) |
| **Remote Customer CEs** | `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2` | FRR `10.7.1` | Untagged `eth1` directly in the customer's flat L2 broadcast domain (`10.10.0.11`/`.12`, `10.20.0.11`/`.12`) + site loopbacks |

### Pure L2 EVPN-MPLS E-LAN Services

| Service | Service ID | EVI | Route Target | Member PEs & SAPs | Customer Broadcast Domain |
|---|---|---|---|---|---|
| **`VPLS-100`** | `10100` | `100` | `target:65000:100` | `sr1a`/`sr1b` (`sap lag-1`, `ESI-CUSTA-COLO`), `ixr-a1` (`sap 1/1/c2/1`), `ixr-a2` (`sap 1/1/c2/1`) | **`10.10.0.0/24`** (`custA-colo` `.10`, `ce-a1` `.11`, `ce-a2` `.12`) |
| **`VPLS-200`** | `10200` | `200` | `target:65000:200` | `sr1a`/`sr1b` (`sap lag-2`, `ESI-CUSTB-COLO`), `ixr-b1` (`sap 1/1/c2/1`), `ixr-b2` (`sap 1/1/c2/1`) | **`10.20.0.0/24`** (`custB-colo` `.10`, `ce-b1` `.11`, `ce-b2` `.12`) |

### What Changed from Lab 4?

- In **Lab 4**, each remote CE had its own dedicated point-to-point **EVPN-VPWS (`epipe`)** circuit (`101`, `102`, `201`, `202`) back to the colo router, so `ce-a1` and `ce-a2` had to hairpin through `custA-colo` on separate VLANs to reach each other.
- In **Lab 5**, the SP replaces those point-to-point `epipe`s with multipoint **EVPN-MPLS E-LAN (`VPLS-100` & `VPLS-200`)** using **EVPN Type-2 MAC routes** and **Type-3 IMET (Ingress Replication)** over SR-ISIS. Now `ce-a1`, `ce-a2`, and `custA-colo` sit directly on `10.10.0.0/24` (and `ce-b1`, `ce-b2`, `custB-colo` on `10.20.0.0/24`) — remote CEs talk directly PE-to-PE over SR-ISIS while `custA/B-colo` stay dual-homed All-Active via `ESI-CUSTA/B-COLO`.
- Still **zero SP L3 routing** (`VPRN` count = 0) — Lab 6 adds Anycast IRB, Customer VPRNs, stateful NAT firewall hairpinning, and Internet `VPRN-999` on top of this exact broadcast domain.

---

## Quickstart

```bash
cd labs/lab05-evpn-elan
make deploy            # Deploy all 13 nodes (mgmt 172.20.45.0/24)
make verify            # Run baseline underlay, EVPN E-LAN, full-mesh & isolation checks
make verify-failover   # Include live sr1a colo port failover (1/1/c3/1 & 1/1/c4/1) & recovery
make destroy           # Clean up containers and runtime state
```

---

## Useful CLI Verification Commands

- **SR OS (`sr1a` / `sr1b` / `ixr-a1`, SSH `admin`/`admin`)**:
  - `show router isis adjacency`
  - `show router isis prefix-sids`
  - `show router tunnel-table protocol isis`
  - `show router bgp summary family evpn`
  - `show service system bgp-evpn ethernet-segment`
  - `show service id 10100 fdb detail`
  - `show router bgp routes evpn mac`
  - `show router bgp routes evpn incl-mcast`
- **FRR Colo Routers (`custA-colo` / `custB-colo`)**:
  - `cat /proc/net/bonding/bond0`
  - `ip neigh show dev bond0`
  - `ping -c 3 -I 10.10.10.1 10.10.11.1`
