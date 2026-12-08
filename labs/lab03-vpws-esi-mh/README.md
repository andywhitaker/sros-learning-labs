# Lab 3 — 1-Sided vs. 2-Sided EVPN-VPWS All-Active ESI Multihoming (RFC 8214)

Lab 3 builds a **13-node Service Provider EVPN-VPWS multihoming lab** over a 4-node **IS-IS Level-2 + SR-ISIS + TI-LFA + iBGP EVPN** full-mesh core, directly contrasting **1-Sided Access ESI** (Customer A) against **2-Sided End-to-End ESI** (Customer B).

> **Interactive VS Code Lab Guide**: Open [`lab03-vpws-esi-mh.clab.md`](lab03-vpws-esi-mh.clab.md) in the VS Code Containerlab extension for paginated step-by-step exercises and one-click execution buttons.

---

## Architecture Overview

```
     [custA-colo] (FRR)                     [custB-colo] (FRR)
     eth1.11 (Single-Homed, NO ESI)         bond0 (802.3ad LACP: eth1+eth2)
            |                                   /               \
            | 1/1/c4/1:11                      / 1/1/c5/1        \ 1/1/c5/1
            v                                 v  (lag-2)          v  (lag-2)
       +---------+  c1/1 (metric 10)   +---------+
       |  sr2a   |=====================|  sr2b   |   Headend / Colo PE Pair
       | .21/32  |                     | .22/32  |   ESI-CUSTB-COLO (All-Active)
       | SID 21  |                     | SID 22  |   CORE-EVPN oper-group
       +---------+                     +---------+
         |  \                             /  |
   c2/1  |   \ c3/1 (metric 100)    c3/1 /   | c2/1
  (m100) |    \                         /    | (m100)
         |     \       IS-IS L2        /     |
         |      \     SR-ISIS +       /      |
         |       \    iBGP EVPN      /       |
         |        \   Full Mesh     /        |
         |         X               /         |
         |        / \             /          |
       +---------+   c1/1 (m10)  +---------+
       |  sr1a   |===============|  sr1b   |         Access PE Pair
       | .11/32  |               | .12/32  |         ESI-CUSTA-ACC (Virtual ES)
       | SID 11  |               | SID 12  |         ESI-CUSTB-ACC (LACP lag-1)
       +---------+               +---------+
         |     \                   /     |
    c4/1 | c5/1 \ (lag-1) (lag-1) / c5/1 | c4/1
   (v111)|       v               v       |(v112)
         |     +-------------------+     |
         +---->|       agg1        |<----+           Nokia SR Linux (ixrd2l)
               |  (SR Linux 26.7)  |                 e1-1/e1-2 + oper-group.py
               +-------------------+                 lag1 (e1-7 + e1-8, LACP)
                /   \         |    \
         e1-3  / e1-4\   e1-5 |     \ e1-6
              v       v       v      v
         +--------+      +--------+  +--------+
         | ixr-a1 |      | ixr-b1 |  | ixr-b2 |      3x 7250 IXR-e2n Access PEs
         | lag-1  |      | Ep 201 |  | Ep 202 |      (MPLS-free local Epipes)
         +--------+      +--------+  +--------+
             |               |           |
          c3/1            c2/1        c2/1
             v               v           v
         [ce-a1]         [ce-b1]     [ce-b2]         Customer FRR CEs
```

### Key Design Highlights

1. **4-Node SP Core Full Mesh (`sr1a`, `sr1b`, `sr2a`, `sr2b` — `7750 SR-1`, `srsim:26.10.R1`)**:
   - **Underlay**: IS-IS Level-2 (`area-address [49.0001]`, `wide-metrics-only true`, `ti-lfa`), SR-ISIS (`SRGB 16000–23999`, Node SIDs `16011`, `16012`, `16021`, `16022`), 6-link square + cross mesh (`metric 10` intra-pair, `metric 100` cross-core).
   - **Overlay**: Full-mesh iBGP EVPN (`AS 65000`, `connect-retry 5`, `rapid-withdrawal true`, `rapid-update evpn`, `peer-ip-tracking true`).
   - **Core-Isolation Protection**: `oper-group "CORE-EVPN"` monitors core ports `1/1/c1/1`, `1/1/c2/1`, and `1/1/c3/1` on all four PEs and drives `monitor-oper-group "CORE-EVPN"` + `standby-signaling lacp` on `lag-1` and `lag-2`.
2. **Customer A — 1-Sided Access Virtual ES (`Epipe 101`, EVI `101`, RT `65000:101`)**:
   - Remote Access PE `ixr-a1` (`7250 IXR-e2n`, MPLS-free local `epipe 101`) bundles `1/1/c1/1` and `1/1/c2/1` (`autonegotiate false`) in static `lag-1` toward `agg1` (`e1-3` -> VLAN `111` -> `sr1a:1/1/c4/1`; `e1-4` -> VLAN `112` -> `sr1b:1/1/c4/1`).
   - `sr1a` & `sr1b` form **Virtual Ethernet Segment `ESI-CUSTA-ACC`** (`01:00:00:00:00:01:00:00:01:00`, `type virtual`, `all-active`).
   - `agg1` runs SR Linux Event-Handler `oper-group.py` (`og-custA-u1` / `og-custA-u2`) to propagate `e1-1`/`e1-2` link loss down to `e1-3`/`e1-4`, ensuring `ixr-a1`'s static `lag-1` fails over with 0% packet loss.
   - At the colo side, `custA-colo` (`eth1.11`, `10.10.1.1/30`, Lo `10.10.10.1/32`) is **single-homed** to `sr2a:1/1/c4/1:11` (no ESI on `sr2a`; `epipe 101` is not configured on `sr2b`).
3. **Customer B — 2-Sided End-to-End LACP ESI (`Epipe 201` & `Epipe 202`, EVI `201`/`202`, RT `65000:201`/`65000:202`)**:
   - Access side: `ixr-b1` (`ce-b1`) and `ixr-b2` (`ce-b2`) connect through `agg1`'s All-Active LACP `lag1` (`e1-7` -> `sr1a:1/1/c5/1`, `e1-8` -> `sr1b:1/1/c5/1`, VLANs `201` & `202`) forming **`ESI-CUSTB-ACC`** (`01:00:00:00:00:01:00:00:02:00`, `lag-1`, LACP `system-id 00:00:00:00:00:11`, `admin-key 100`).
   - Headend/Colo side: `custB-colo` runs Linux **802.3ad LACP `bond0`** (`eth1` -> `sr2a:1/1/c5/1`, `eth2` -> `sr2b:1/1/c5/1`, `bond0.11` & `bond0.12`) forming **`ESI-CUSTB-COLO`** (`01:00:00:00:00:02:00:00:02:00`, `lag-2`, LACP `system-id 00:00:00:00:00:22`, `admin-key 200`).
   - Both sides install bidirectional ECMP aliasing over SR-ISIS (`{sr1a, sr1b} <-> {sr2a, sr2b}`), and `custB-colo` routes hub-and-spoke between `ce-b1` (`10.20.11.1/32`) and `ce-b2` (`10.20.12.1/32`).

---

## Node & Addressing Summary

| Node | Kind / Image | Role | Loopback / System IP | Access / Service Addressing |
|---|---|---|---|---|
| `sr1a` | `nokia_srsim` (`sr-1`) | Access PE-A | `10.255.0.11/32` (SID `16011`) | `c4/1:111` (`ESI-CUSTA-ACC`), `lag-1:201,202` (`ESI-CUSTB-ACC`) |
| `sr1b` | `nokia_srsim` (`sr-1`) | Access PE-B | `10.255.0.12/32` (SID `16012`) | `c4/1:112` (`ESI-CUSTA-ACC`), `lag-1:201,202` (`ESI-CUSTB-ACC`) |
| `sr2a` | `nokia_srsim` (`sr-1`) | Colo PE-A | `10.255.0.21/32` (SID `16021`) | `c4/1:11` (`custA-colo`), `lag-2:11,12` (`ESI-CUSTB-COLO`) |
| `sr2b` | `nokia_srsim` (`sr-1`) | Colo PE-B | `10.255.0.22/32` (SID `16022`) | `lag-2:11,12` (`ESI-CUSTB-COLO`) |
| `agg1` | `nokia_srlinux` (`ixrd2l`) | Agg Switch | — | `e1-1.111`, `e1-2.112`, `lag1.201`, `lag1.202`, `og-custA-u1/u2` |
| `ixr-a1` | `nokia_srsim` (`ixr-e2n`) | Cust-A Access PE | — | Static `lag-1` (`c1/1`+`c2/1`) <-> `c3/1` (local `epipe 101`) |
| `ixr-b1` | `nokia_srsim` (`ixr-e2n`) | Cust-B S1 Access PE | — | `c1/1` <-> `c2/1` (local `epipe 201`) |
| `ixr-b2` | `nokia_srsim` (`ixr-e2n`) | Cust-B S2 Access PE | — | `c1/1` <-> `c2/1` (local `epipe 202`) |
| `ce-a1` | `linux` (`frr:10.7.1`) | Cust-A Remote CE | `10.10.11.1/32` | `eth1`: `10.10.1.2/30` (gw `10.10.1.1`) |
| `custA-colo` | `linux` (`frr:10.7.1`) | Cust-A Colo Router | `10.10.10.1/32` | `eth1.11`: `10.10.1.1/30` (single-homed to `sr2a`) |
| `ce-b1` | `linux` (`frr:10.7.1`) | Cust-B Site 1 CE | `10.20.11.1/32` | `eth1`: `10.20.1.2/30` (gw `10.20.1.1`) |
| `ce-b2` | `linux` (`frr:10.7.1`) | Cust-B Site 2 CE | `10.20.12.1/32` | `eth1`: `10.20.2.2/30` (gw `10.20.2.1`) |
| `custB-colo` | `linux` (`frr:10.7.1`) | Cust-B Colo Router | `10.20.10.1/32` | `bond0.11`: `10.20.1.1/30`, `bond0.12`: `10.20.2.1/30` (LACP `bond0`) |

---

## Quick Start

```bash
cd labs/lab03-vpws-esi-mh
make deploy           # Deploy 13-node topology (mgmt subnet 172.20.43.0/24)
make verify           # Run full control-plane & data-plane verification
make verify-failover  # Run verification + Access-side (Test A) & Colo-side (Test B) failover
make destroy          # Tear down and clean up runtime state
```
