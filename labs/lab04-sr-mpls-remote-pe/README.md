# Lab 4 — End-to-End SR-MPLS & RFC 8214 EVPN-VPWS to Remote `7250 IXR-e2n` Access PEs

> **Native VS Code Lab Guide**: Open [`lab04-sr-mpls-remote-pe.clab.md`](lab04-sr-mpls-remote-pe.clab.md) in the VS Code Containerlab extension for interactive node links and runnable verification steps.

## Learning Objectives

1. **Extend SR-MPLS all the way to the access edge**: Run **IS-IS Level-2** (`49.0001`), **SR-ISIS** (SRGB `16000–23999`, TI-LFA), and **iBGP EVPN** directly on four remote **Nokia 7250 IXR-e2n** Access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`).
2. **Use L2 aggregation purely as MPLS underlay transport**: Configure `agg1` (Nokia SR Linux 26.7.2, `mtu 9212`) to switch each remote IXR-e2n underlay link onto its own per-site VLAN (`101`, `102`, `201`, `202`) into routed network dot1q subinterfaces on headend `7750 SR-1` pair `sr1a` & `sr1b`.
3. **Operate redundant Headend BGP EVPN Route Reflectors + Dual-Homed All-Active ESIs**: `sr1a` (`cluster-id 10.255.0.11`) and `sr1b` (`cluster-id 10.255.0.12`) reflect EVPN routes to all four remote IXR-e2n PEs while terminating two independent All-Active LACP ESIs (`ESI-CUSTA-COLO` on `lag-1`, `ESI-CUSTB-COLO` on `lag-2`) toward dual-homed colocated customer routers (`custA-colo`, `custB-colo`) protected by `oper-group "CORE-EVPN"`.
4. **Verify remote-PE ECMP aliasing and seamless SR-MPLS transit failover**: Observe every remote `7250 IXR-e2n` aliasing across both `sr1a` and `sr1b` over `isis:` tunnels, and shut `sr1a`'s colo ports (`1/1/c3/1` & `1/1/c4/1`) to confirm EVPN Type-1 withdrawal shifts all four remote PEs to `sr1b` (with `ixr-a1` & `ixr-b1` seamlessly transiting `sr1a` as an SR-MPLS LSR via SID `16012`) at 0% packet loss.

---

## Topology Overview (13 Nodes)

```text
          +------------------+                     +------------------+
          |    custA-colo    |                     |    custB-colo    |
          | FRR (Lo .10.1)   |                     | FRR (Lo .20.10.1)|
          | bond0.11 / .12   |                     | bond0.11 / .12   |
          +----+--------+----+                     +----+--------+----+
         eth1 |          | eth2                   eth1 |          | eth2
              |          +-------------+   +-----------+          |
              |                        |   |                      |
              |  c3/1 (lag-1)    c4/1  |   |  c3/1 (lag-1)   c4/1 | (lag-2)
       +------+------------------------+---+----------------------+------+
       |  sr1a (7750 SR-1)  <---- c1/1 (10.0.11.0/31) ---->  sr1b (SR-1) |
       |  10.255.0.11 / SID 16011        metric 10   10.255.0.12 / 16012 |
       |  BGP EVPN RR (.11)                          BGP EVPN RR (.12)   |
       |  CORE-EVPN: c1/1, c2/1                      CORE-EVPN: c1/1,c2/1|
       +------------+---------------------------------------+------------+
          c2/1 (dot1q: 101, 201)                     c2/1 (dot1q: 102, 202)
                    |                                       |
                    +----------+                 +----------+
                               | e1-1       e1-2 |
                            +--+-----------------+--+
                            |  agg1 (SR Linux ixrd2l)|
                            |  Pure L2 MPLS Underlay |
                            |  MTU 9212, 4x MAC-VRFs |
                            +-+------+------+------+-+
                         e1-3 | e1-4 | e1-5 | e1-6 |
            +-----------------+  +---+  +---+  +-----------------+
            | c1/1               | c1/1 | c1/1                   | c1/1
     +------+------+      +------+------+      +------+------+   +------+------+
     |   ixr-a1    |      |   ixr-a2    |      |   ixr-b1    |   |   ixr-b2    |
     | 7250 IXR-e2n|      | 7250 IXR-e2n|      | 7250 IXR-e2n|   | 7250 IXR-e2n|
     | .31 / 16031 |      | .32 / 16032 |      | .41 / 16041 |   | .42 / 16042 |
     | Epipe 101   |      | Epipe 102   |      | Epipe 201   |   | Epipe 202   |
     +------+------+      +------+------+      +------+------+   +------+------+
            | c2/1               | c2/1               | c2/1            | c2/1
     +------+------+      +------+------+      +------+------+   +------+------+
     |    ce-a1    |      |    ce-a2    |      |    ce-b1    |   |    ce-b2    |
     | 10.10.1.2   |      | 10.10.2.2   |      | 10.20.1.2   |   | 10.20.2.2   |
     | Lo .11.1    |      | Lo .12.1    |      | Lo .20.11.1 |   | Lo .20.12.1 |
     +-------------+      +-------------+      +-------------+   +-------------+
```

---

## Addressing & Service Reference

### SP Underlay (IS-IS L2 Area `49.0001`, SRGB `16000–23999`, TI-LFA)

| Node | Platform | System IP | Node SID | Underlay Point-to-Point Links |
|---|---|---|---|---|
| `sr1a` | 7750 SR-1 | `10.255.0.11/32` | `16011` (`11`) | `c1/1` `10.0.11.0/31` (`sr1b`, m10), `c2/1:101` `10.0.101.0/31` (`ixr-a1`), `c2/1:201` `10.0.201.0/31` (`ixr-b1`) |
| `sr1b` | 7750 SR-1 | `10.255.0.12/32` | `16012` (`12`) | `c1/1` `10.0.11.1/31` (`sr1a`, m10), `c2/1:102` `10.0.102.0/31` (`ixr-a2`), `c2/1:202` `10.0.202.0/31` (`ixr-b2`) |
| `ixr-a1` | 7250 IXR-e2n | `10.255.0.31/32` | `16031` (`31`) | `c1/1` `10.0.101.1/31` -> `agg1:e1-3` -> VLAN `101` -> `sr1a` |
| `ixr-a2` | 7250 IXR-e2n | `10.255.0.32/32` | `16032` (`32`) | `c1/1` `10.0.102.1/31` -> `agg1:e1-4` -> VLAN `102` -> `sr1b` |
| `ixr-b1` | 7250 IXR-e2n | `10.255.0.41/32` | `16041` (`41`) | `c1/1` `10.0.201.1/31` -> `agg1:e1-5` -> VLAN `201` -> `sr1a` |
| `ixr-b2` | 7250 IXR-e2n | `10.255.0.42/32` | `16042` (`42`) | `c1/1` `10.0.202.1/31` -> `agg1:e1-6` -> VLAN `202` -> `sr1b` |

### Headend ESIs & RFC 8214 EVPN-VPWS Services

| Service | ID / EVI | RT | Headend ESI / LAG / SAP | Headend AC (Local -> Remote) | Remote IXR-e2n PE / SAP | Remote AC (Local -> Remote) |
|---|---|---|---|---|---|---|
| `CUST-A-SITE1` | `101` | `65000:101` | `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`), `lag-1:11` | `11` -> `101` | `ixr-a1`, `sap 1/1/c2/1` | `101` -> `11` |
| `CUST-A-SITE2` | `102` | `65000:102` | `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`), `lag-1:12` | `12` -> `102` | `ixr-a2`, `sap 1/1/c2/1` | `102` -> `12` |
| `CUST-B-SITE1` | `201` | `65000:201` | `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`), `lag-2:11` | `11` -> `201` | `ixr-b1`, `sap 1/1/c2/1` | `201` -> `11` |
| `CUST-B-SITE2` | `202` | `65000:202` | `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`), `lag-2:12` | `12` -> `202` | `ixr-b2`, `sap 1/1/c2/1` | `202` -> `12` |

### Customer-Managed FRR Addressing

| Customer | Colo Router (`bond0` 802.3ad LACP) | Remote Site 1 CE | Remote Site 2 CE |
|---|---|---|---|
| **Customer A** | `custA-colo`: Lo `10.10.10.1/32`, `bond0.11` `10.10.1.1/30`, `bond0.12` `10.10.2.1/30` | `ce-a1`: `eth1` `10.10.1.2/30`, Lo `10.10.11.1/32` | `ce-a2`: `eth1` `10.10.2.2/30`, Lo `10.10.12.1/32` |
| **Customer B** | `custB-colo`: Lo `10.20.10.1/32`, `bond0.11` `10.20.1.1/30`, `bond0.12` `10.20.2.1/30` | `ce-b1`: `eth1` `10.20.1.2/30`, Lo `10.20.11.1/32` | `ce-b2`: `eth1` `10.20.2.2/30`, Lo `10.20.12.1/32` |

---

## Quick Start

```bash
cd labs/lab04-sr-mpls-remote-pe

# Deploy the 13-node topology
make deploy

# Run baseline control-plane & data-plane verification
make verify

# Run full verification including headend colo ESI failover & recovery
make verify-failover

# Destroy and clean up runtime state
make destroy
```
