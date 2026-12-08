---
title: "Lab 3 — 1-Sided vs. 2-Sided EVPN-VPWS All-Active ESI Multihoming (RFC 8214)"
duration: 35m
---

In Labs 1 and 2, every virtual wire terminated on a single PE. Here we introduce a **4-node SP MPLS core** (IS-IS Level-2 + SR-ISIS + TI-LFA + iBGP EVPN) and compare two real-world **RFC 8214 EVPN-VPWS** multihoming models side by side:

- **Customer A — One-Sided Virtual ES**: [ixr-a1](node:ixr-a1) bundles two uplinks in a static LAG (`lag-1`) through [agg1](node:agg1) to [sr1a](node:sr1a) (VLAN `111`) and [sr1b](node:sr1b) (VLAN `112`), forming Virtual Ethernet Segment `ESI-CUSTA-ACC`. At the headend/colo side, [custA-colo](node:custA-colo) is **single-homed** to [sr2a](node:sr2a) (`1/1/c4/1:11`, no colo ESI).
- **Customer B — Two-Sided End-to-End LACP ESI**: [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) feed [agg1](node:agg1)'s All-Active LACP `lag1` into [sr1a](node:sr1a)/[sr1b](node:sr1b) (`ESI-CUSTB-ACC`), while [custB-colo](node:custB-colo) runs Linux **802.3ad LACP `bond0`** across [sr2a](node:sr2a) and [sr2b](node:sr2b) (`ESI-CUSTB-COLO`). Both ends alias across both remote PEs.
- **Core-isolation protection**: `oper-group "CORE-EVPN"` on all four SR-1 PEs monitors core ports (`1/1/c1/1`, `1/1/c2/1`, `1/1/c3/1`) and drives LACP standby signaling on `lag-1` and `lag-2`. On [agg1](node:agg1), SR Linux Event-Handler oper-groups (`og-custA-u1` / `og-custA-u2`) propagate upstream link loss to [ixr-a1](node:ixr-a1) so its static `lag-1` never blackholes frames.

> **Connecting to SR OS nodes**: Right-click any SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [sr2a](node:sr2a), [sr2b](node:sr2b), [ixr-a1](node:ixr-a1), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and choose **SSH** (`admin` / `admin`). Command blocks for [agg1](node:agg1) and the five FRR routers can be run directly from this guide.

## Architecture and addressing cheat sheet

How RFC 8214 EVPN-VPWS builds stateless L2 pseudowires across redundant PEs:

1. **EVPN Type-4 (`eth-seg`)**: Peers sharing an Ethernet Segment (`sr1a` <-> `sr1b` for `ESI-CUSTA-ACC` & `ESI-CUSTB-ACC`; `sr2a` <-> `sr2b` for `ESI-CUSTB-COLO`) discover each other via the auto-derived ES-Import Route Target.
2. **EVPN Type-1 AD-per-ES (`auto-disc`, `MAX-ET`)**: Each PE advertises an All-Active AD-per-ES route. Withdrawing it on access failure triggers mass-withdrawal on the remote PEs.
3. **EVPN Type-1 AD-per-EVI (`auto-disc`, `eth-tag`)**: Signals the per-Epipe VPWS service label and local attachment-circuit Ethernet Tag (`101`, `201`, `202` on access; `11`, `12` on colo).
4. **1-Sided vs. 2-Sided Aliasing**: For Customer A (`epipe 101`), only [sr2a](node:sr2a) performs ECMP aliasing toward `{sr1a, sr1b}`. For Customer B (`epipe 201` and `202`), **both** sides perform ECMP aliasing (`{sr1a, sr1b} <-> {sr2a, sr2b}`).

### Node and underlay cheat sheet

| Node | Role | Loopback / IP | SR Node SID | Key Links |
|---|---|---|---|---|
| [sr1a](node:sr1a) | Access PE-A | `10.255.0.11/32` | `16011` (idx `11`) | `c1/1` -> `sr1b`, `c2/1` -> `sr2a`, `c3/1` -> `sr2b`, `c4/1` (`vES 111`), `c5/1` (`lag-1`) |
| [sr1b](node:sr1b) | Access PE-B | `10.255.0.12/32` | `16012` (idx `12`) | `c1/1` -> `sr1a`, `c2/1` -> `sr2b`, `c3/1` -> `sr2a`, `c4/1` (`vES 112`), `c5/1` (`lag-1`) |
| [sr2a](node:sr2a) | Colo PE-A | `10.255.0.21/32` | `16021` (idx `21`) | `c1/1` -> `sr2b`, `c2/1` -> `sr1a`, `c3/1` -> `sr1b`, `c4/1` (`custA-colo`), `c5/1` (`lag-2`) |
| [sr2b](node:sr2b) | Colo PE-B | `10.255.0.22/32` | `16022` (idx `22`) | `c1/1` -> `sr2a`, `c2/1` -> `sr1b`, `c3/1` -> `sr1a`, `c5/1` (`lag-2` -> `custB-colo`) |
| [agg1](node:agg1) | Agg Switch | — | — | `e1-1`/`e1-2` (Cust-A `111`/`112`), `lag1` (`e1-7`+`e1-8`, Cust-B `201`/`202`), `e1-3..6` -> IXRs |
| [ixr-a1](node:ixr-a1) | Cust-A Access PE | Local `epipe 101` | — | Static `lag-1` (`c1/1`+`c2/1`) -> `agg1:e1-3/e1-4`, `c3/1` -> `ce-a1` |
| [ixr-b1](node:ixr-b1) / [ixr-b2](node:ixr-b2) | Cust-B Access PEs | Local `epipe 201`/`202` | — | `c1/1` -> `agg1:e1-5`/`e1-6`, `c2/1` -> `ce-b1`/`ce-b2` |
| [ce-a1](node:ce-a1) / [custA-colo](node:custA-colo) | Cust-A FRR | `10.10.11.1` / `10.10.10.1` | — | `10.10.1.2/30` (`eth1`) <-> `10.10.1.1/30` (`eth1.11`, single-homed) |
| [ce-b1](node:ce-b1) / [ce-b2](node:ce-b2) / [custB-colo](node:custB-colo) | Cust-B FRR | `10.20.11.1` / `.12.1` / `.10.1` | — | `10.20.1.0/30` (`bond0.11`), `10.20.2.0/30` (`bond0.12`) over LACP `bond0` |

### EVPN-VPWS service mapping

| Service | ID / EVI | RT | Access Side (`sr1a` + `sr1b`) | Headend / Colo Side (`sr2a` / `sr2b`) | Model |
|---|---|---|---|---|---|
| `CUST-A-SITE1` | `101` | `65000:101` | `ESI-CUSTA-ACC` (Virtual), `c4/1:111`/`112`, tag `101` | `sr2a` ONLY, `c4/1:11`, tag `11` (no ESI) | **1-Sided ESI** |
| `CUST-B-SITE1` | `201` | `65000:201` | `ESI-CUSTB-ACC` (`lag-1:201`), tag `201` | `ESI-CUSTB-COLO` (`lag-2:11`), tag `11` (`sr2a`+`sr2b`) | **2-Sided ESI** |
| `CUST-B-SITE2` | `202` | `65000:202` | `ESI-CUSTB-ACC` (`lag-1:202`), tag `202` | `ESI-CUSTB-COLO` (`lag-2:12`), tag `12` (`sr2a`+`sr2b`) | **2-Sided ESI** |

## Verify the 4-node IS-IS and SR-ISIS core mesh

Open SSH to [sr1a](node:sr1a) (or [sr2a](node:sr2a), `admin` / `admin`) and confirm the full-mesh Level-2 IS-IS underlay, SR-ISIS Prefix-SIDs, and iBGP EVPN sessions:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
```

What to look for:
- **3 `L2 Up` adjacencies** on every core PE (intra-pair `c1/1` metric `10`; cross-core `c2/1` and `c3/1` metric `100`).
- **4 Prefix-SIDs**: `10.255.0.11/32` (`16011`), `10.255.0.12/32` (`16012`), `10.255.0.21/32` (`16021`), `10.255.0.22/32` (`16022`), plus 3 remote `isis (0)` tunnels.
- **3 Established** iBGP EVPN sessions (`AS 65000`) on every PE.

## Verify access aggregation, IXR-e2n Epipes, and LACP bonds

Check [agg1](node:agg1) first — confirm Customer B's `lag1` negotiated shared partner-id `00:00:00:00:00:11` (`IN_SYNC`) across [sr1a](node:sr1a) and [sr1b](node:sr1b):

```sh exec=agg1
sr_cli -d "info from state interface lag1 lag member *"
```

Confirm all four P2P MAC-VRFs and the two SR Linux Event-Handler oper-groups (`og-custA-u1` and `og-custA-u2`) are up on [agg1](node:agg1):

```sh exec=agg1
sr_cli -d "show network-instance summary"
```

```sh exec=agg1
sr_cli -d "info from state system event-handler instance * oper-state"
```

Now inspect the dual-homed Linux 802.3ad LACP `bond0` on [custB-colo](node:custB-colo) (expect `Number of ports: 2` and `Partner Mac Address: 00:00:00:00:00:22` on both `eth1` and `eth2`):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

By contrast, confirm [custA-colo](node:custA-colo) has only a single-homed dot1q interface `eth1.11` (`10.10.1.1/30`):

```sh exec=custA-colo
ip -br addr show eth1.11
```

On [ixr-a1](node:ixr-a1) (SSH `admin` / `admin`), verify the static dual-uplink `lag-1` (2 active ports `1/1/c1/1` and `1/1/c2/1`) and MPLS-free local `epipe 101`:

```text
show lag 1 detail
show service service-using
```

## Inspect 1-sided vs. 2-sided EVPN-VPWS aliasing

On [sr1a](node:sr1a), inspect both Access Ethernet Segments (`ESI-CUSTA-ACC` Virtual vs. `ESI-CUSTB-ACC` LACP), Type-4 peer routes, and **outbound aliasing toward `ESI-CUSTB-COLO`** (`sr2a` + `sr2b`):

```text
show service system bgp-evpn ethernet-segment name "ESI-CUSTA-ACC"
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-ACC"
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

Now on [sr2a](node:sr2a), verify `ESI-CUSTB-COLO`, and compare Customer A (`epipe 101` aliasing `ESI-CUSTA-ACC`) with Customer B (`epipe 201` aliasing `ESI-CUSTB-ACC`):

```text
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
show service id 201 evpn-mpls esi 01:00:00:00:00:01:00:00:02:00
```

Notice that on [sr2b](node:sr2b), `show service service-using` shows **only** `201` and `202` — Customer A (`101`) is intentionally absent on [sr2b](node:sr2b) because it is single-homed to [sr2a](node:sr2a).

## Test end-to-end loopback reachability and isolation

Test Customer A loopback-to-loopback from [ce-a1](node:ce-a1) (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`):

```sh exec=ce-a1
ping -c 4 -I 10.10.11.1 10.10.10.1
```

Test Customer B hub-and-spoke reachability from [ce-b1](node:ce-b1) (`10.20.11.1`) to [custB-colo](node:custB-colo) (`10.20.10.1`) and across the colo hub to [ce-b2](node:ce-b2) (`10.20.12.1`):

```sh exec=ce-b1
ping -c 4 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 4 -I 10.20.11.1 10.20.12.1
```

Confirm strict multi-tenant L2 isolation — Customer A cannot reach Customer B:

```sh exec=ce-a1
ping -c 2 -W 1 -I 10.10.11.1 10.20.10.1
```

## Exercise A: Access-side failover (Virtual ES and LACP ESI together)

Shut both access-facing ports on [sr1a](node:sr1a) (`1/1/c4/1` for Customer A Virtual ES and `1/1/c5/1` for Customer B LACP `lag-1`) to confirm **both** customers survive an access PE outage at 0% loss.

1. On [sr1a](node:sr1a), disable `1/1/c4/1` and `1/1/c5/1`:

```text
configure exclusive
port 1/1/c4/1 admin-state disable
port 1/1/c5/1 admin-state disable
commit
```

2. Observe both failover mechanisms working in parallel:
   - On [agg1](node:agg1), `og-custA-u1` propagates `ethernet-1/1` down to `ethernet-1/3`, so [ixr-a1](node:ixr-a1)'s static `lag-1` immediately shifts 100% of Customer A traffic to uplink 2 (`1/1/c2/1` -> VLAN `112` -> [sr1b](node:sr1b)).
   - On [agg1](node:agg1), `lag1` drops `ethernet-1/7` and shifts 100% of Customer B traffic to `ethernet-1/8` ([sr1b](node:sr1b)):

```sh exec=agg1
sr_cli -d "info from state interface ethernet-1/3 oper-state"
```

```sh exec=agg1
sr_cli -d "info from state interface lag1 lag member *"
```

   - Verify **both** Customer A and Customer B stay at 0% loss:

```sh exec=ce-a1
ping -c 4 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-b1
ping -c 4 -I 10.20.11.1 10.20.12.1
```

3. Restore both access ports on [sr1a](node:sr1a):

```text
configure exclusive
port 1/1/c4/1 admin-state enable
port 1/1/c5/1 admin-state enable
commit
```

## Exercise B: Headend/Colo failover (2-sided ESI advantage)

Now compare the headend/colo side by shutting [sr2a](node:sr2a)'s Customer B LAG port `1/1/c5/1` (`ESI-CUSTB-COLO`). Customer B fails over smoothly to [sr2b](node:sr2b) via 802.3ad `bond0` and EVPN Type-1 withdrawal, whereas Customer A (`sr2a:1/1/c4/1`) has no colo ESI backup if its port or PE fails.

1. On [sr2a](node:sr2a), disable `1/1/c5/1`:

```text
configure exclusive
port 1/1/c5/1 admin-state disable
commit
```

2. Inspect `bond0` on [custB-colo](node:custB-colo) (`eth1` down, `eth2` up -> [sr2b](node:sr2b)) and verify 0% loss for both remote sites ([ce-b1](node:ce-b1) and [ce-b2](node:ce-b2)):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 4 -I 10.20.11.1 10.20.12.1
```

```sh exec=ce-b2
ping -c 4 -I 10.20.12.1 10.20.10.1
```

3. On [sr1a](node:sr1a), `show router bgp routes evpn auto-disc` shows `10.255.0.21` withdrawn for `ESI-CUSTB-COLO` while `10.255.0.22` ([sr2b](node:sr2b)) carries both Epipes `201` and `202`.

4. Restore `1/1/c5/1` on [sr2a](node:sr2a):

```text
configure exclusive
port 1/1/c5/1 admin-state enable
commit
```

To run the automated baseline and failover verification suites from a host terminal in `labs/lab03-vpws-esi-mh`:

```sh
make verify
make verify-failover
```
