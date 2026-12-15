---
title: "Lab 4 — EVPN Multihoming (All-Active ESI, LACP & Aliasing)"
duration: 45m
---

This lab builds **RFC 7432 / RFC 8214 EVPN All-Active Multihoming** across two Nokia 7750 SR-1 headend PEs ([sr1a](node:sr1a) and [sr1b](node:sr1b)) and four remote Nokia 7250 IXR-e2n access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)). Both colocated customer hubs ([custA-colo](node:custA-colo) and [custB-colo](node:custB-colo)) connect via standard **802.3ad LACP (`bond0`)** across the two headend PEs, allowing every remote PE to hash traffic across **both** headend PEs using **All-Active ECMP aliasing** over SR-MPLS.

> **Launching & stopping this lab:** Click the **▶ Play (Deploy)** button on the VS Code Containerlab TopoViewer toolbar to deploy the topology (see [`../../getting-started.html`](../../getting-started.html)), or run `sudo containerlab deploy -t lab04-evpn-multihoming.clab.yml` from `labs/lab04-evpn-multihoming` (inspect management IPs with `sudo containerlab inspect -t lab04-evpn-multihoming.clab.yml`). When finished, click **■ Stop / Destroy (with cleanup)** in TopoViewer or run `sudo containerlab destroy -t lab04-evpn-multihoming.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide.

---

## 1. Lab scope & overview

In Lab 3 you built an IS-IS + SR-MPLS underlay, iBGP EVPN Route Reflection, and single-homed EVPN-VPWS circuits. In production, a single headend PE or colo handoff port is a single point of failure.

In Lab 4, both [sr1a](node:sr1a) and [sr1b](node:sr1b) act as an **All-Active Ethernet Segment (ESI)** pair facing each customer's dual-homed colocated router (`bond0`). Because both PEs advertise matching LACP identity (`system-id`, `system-priority`, `administrative-key`) and a shared 10-byte ESI, EVPN handles multi-chassis coordination natively over iBGP — with no proprietary MC-LAG inter-chassis protocol required.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: The entire IS-IS L2 + SR-ISIS underlay (`16101`–`16122`) and iBGP EVPN mesh (`AS 65000`) across all six SP routers, [agg1](node:agg1) (`mtu 9212`, `mac-vrf-ixr-*`), `oper-group "CORE-EVPN"` on [sr1a](node:sr1a) & [sr1b](node:sr1b), all FRR routers, and **all of Customer A** (`lag-1`, `ESI-CUSTA-COLO`, and Epipes `101`/`102` with dual-PE ECMP aliasing on [ixr-a1](node:ixr-a1) and [ixr-a2](node:ixr-a2)).

- **Your hands-on task**: Provision **Customer B** EVPN All-Active multihoming from end to end — build `lag-2` and `ESI-CUSTB-COLO` on [sr1a](node:sr1a) & [sr1b](node:sr1b), build EVPN-VPWS Epipes `201` & `202` on [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2), verify Type-1/Type-4 routes and ECMP aliasing, and validate live PE failover.

## 2. Trace EVPN multihoming & aliasing

Follow how a loopback-to-loopback ping moves from [ce-a1](node:ce-a1) (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and onward to [ce-a2](node:ce-a2) (`10.10.12.1`):

1. [ce-a1](node:ce-a1) sends an **untagged** Ethernet frame out `eth1` (`10.10.1.2/30`) toward its gateway `10.10.1.1`.

2. [ixr-a1](node:ixr-a1) ingresses the frame on `sap 1/1/c2/1` in `epipe "CUST-A-SITE1"` (`service-id 101`, `evi 101`). Because both [sr1a](node:sr1a) and [sr1b](node:sr1b) advertised EVPN **Type-1 EAD/ES** + **EAD/EVI** routes for `ESI-CUSTA-COLO` (`eth-tag 11`), [ixr-a1](node:ixr-a1) installs **2-way ECMP aliasing** (`ecmp 2`) across BOTH SR-ISIS tunnels:
   - **Path A**: Outer SR Node-SID `16101` (`sr1a`) + Inner EVPN-VPWS service label from `sr1a`
   - **Path B**: Outer SR Node-SID `16102` (`sr1b`) + Inner EVPN-VPWS service label from `sr1b` (transiting `sr1a` as an SR-MPLS LSR over `to-sr1b`)

3. [agg1](node:agg1) switches the MPLS-labeled Ethernet frame transparently at Layer 2 (`mtu 9212`) across `mac-vrf-ixr-a1` onto VLAN `101` (`e1-1.101`) toward [sr1a](node:sr1a).

4. Whichever headend PE receives the flow ([sr1a](node:sr1a) directly, or [sr1b](node:sr1b) via `10.0.11.0/31`) pops the MPLS labels, pushes customer VLAN `11`, and transmits out `sap lag-1:11` over **802.3ad LACP** into [custA-colo](node:custA-colo)'s `bond0.11`.

5. [custA-colo](node:custA-colo) routes the packet at Layer 3 out `bond0.12` (VLAN `12`), hashing over `eth1` ([sr1a](node:sr1a)) or `eth2` ([sr1b](node:sr1b)). The receiving headend PE encapsulates it into Epipe `102` (`evi 102`, SR Node-SID `16112`) toward [ixr-a2](node:ixr-a2) and [ce-a2](node:ce-a2).

6. **Core-isolation safety (`CORE-EVPN`)**: Both `lag-1` and `lag-2` include `monitor-oper-group "CORE-EVPN"` and `standby-signaling lacp`. If a headend PE loses both core ports (`1/1/c1/1` and `1/1/c2/1`), it automatically signals LACP standby toward the colo router so traffic never blackholes into an isolated PE.

---

### Addressing, ESI & EVPN-VPWS cheat sheet

| Customer | ESI & LACP (`sr1a` / `sr1b`) | Epipe / EVI / RT | Headend SAP & Eth-Tag | Remote PE (`System IP` / `SID`) | Remote CE IP / Loopback | Status |
|---|---|---|---|---|---|---|
| **Cust-A** | `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`) · `lag-1` (`sys-id :11`, key `100`) | `101` / `101` / `65000:101` | `lag-1:11` (`11` <-> `101`) | [ixr-a1](node:ixr-a1) (`10.0.0.11` / `16111`) | [ce-a1](node:ce-a1) (`10.10.1.2/30` · `10.10.11.1/32`) | Pre-configured |
| **Cust-A** | `ESI-CUSTA-COLO` (shared `lag-1`) | `102` / `102` / `65000:102` | `lag-1:12` (`12` <-> `102`) | [ixr-a2](node:ixr-a2) (`10.0.0.12` / `16112`) | [ce-a2](node:ce-a2) (`10.10.2.2/30` · `10.10.12.1/32`) | Pre-configured |
| **Cust-B** | `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`) · `lag-2` (`sys-id :22`, key `200`) | `201` / `201` / `65000:201` | `lag-2:11` (`11` <-> `201`) | [ixr-b1](node:ixr-b1) (`10.0.0.21` / `16121`) | [ce-b1](node:ce-b1) (`10.20.1.2/30` · `10.20.11.1/32`) | **You build** |
| **Cust-B** | `ESI-CUSTB-COLO` (shared `lag-2`) | `202` / `202` / `65000:202` | `lag-2:12` (`12` <-> `202`) | [ixr-b2](node:ixr-b2) (`10.0.0.22` / `16122`) | [ce-b2](node:ce-b2) (`10.20.2.2/30` · `10.20.12.1/32`) | **You build** |

Headend PEs: [sr1a](node:sr1a) (`10.0.0.1/32`, SID `16101`, RR `cluster-id 10.0.0.1`) & [sr1b](node:sr1b) (`10.0.0.2/32`, SID `16102`, RR `cluster-id 10.0.0.2`). Colo loopbacks: `custA-colo` `10.10.10.1/32`, `custB-colo` `10.20.10.1/32`.

## 3. Verify Customer A as a working reference

Before configuring Customer B, inspect Customer A's live All-Active ESI, LACP `bond0`, and remote ECMP aliasing as your working blueprint.

---

### 1. Ping across Customer A

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across [custA-colo](node:custA-colo) to [ce-a2](node:ce-a2) (`10.10.12.1`):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, confirming Customer A's dual-homed EVPN-VPWS service is operational out of the box.

---

### 2. Inspect custA-colo 802.3ad LACP bond0

Check Linux bonding state on [custA-colo](node:custA-colo) to confirm both links (`eth1` -> `sr1a`, `eth2` -> `sr1b`) are aggregated into a single 802.3ad bundle:

```sh exec=custA-colo
cat /proc/net/bonding/bond0
```

> **Expected:** `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:11` (the shared LACP `system-id` configured on both `sr1a` and `sr1b`).

---

### 3. Inspect headend ESI, LAG & Type-4 routes on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and inspect `lag-1`, `CORE-EVPN`, `ESI-CUSTA-COLO`, and EVPN Type-4 ES routes:

```text
show lag 1
show service oper-group "CORE-EVPN"
show service system bgp-evpn ethernet-segment name "ESI-CUSTA-COLO"
show router bgp routes evpn eth-seg
```

> **Expected:** `lag-1` is `Up/Up`, `CORE-EVPN` is `up`, `ESI-CUSTA-COLO` shows `Oper State: Up` and `Oper Multi-homing: allActive`, and the Type-4 table shows `01:00:00:00:00:01:00:00:01:00` learned from `10.0.0.2` (`sr1b`).

---

### 4. Inspect dual-PE ECMP aliasing on ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to see how EVPN Type-1 EAD routes create 2-way SR-ISIS ECMP aliasing toward both headend PEs:

```text
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
show router bgp routes evpn auto-disc
```

> **Expected:** Both `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`) appear as `Up` over `isis:` tunnels for `ESI-CUSTA-COLO`, backed by Type-1 EAD/ES (`MaxET`) and EAD/EVI (`eth-tag 11`) routes.

## 4. Confirm Customer B baseline state

Customer B's FRR routers, SR-MPLS underlay, and iBGP EVPN sessions are already up — only Customer B's LAG, ESI, and EVPN-VPWS Epipes are missing.

---

### 1. Check custB-colo bond0 has no active LACP partner yet

Inspect `bond0` on [custB-colo](node:custB-colo):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

> **Expected:** No active LACP partner matching `00:00:00:00:00:22` yet because `lag-2` has not been configured on `sr1a` or `sr1b`.

---

### 2. Confirm Customer B ping currently fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

> **Expected:** `100% packet loss` until Customer B's ESI and EVPN-VPWS services are provisioned.

---

### 3. Verify underlay & iBGP EVPN are ready on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm all 6 SR-ISIS Node-SIDs (`16101`–`16122`) and both RR sessions (`10.0.0.1`, `10.0.0.2`) are established while no Epipe exists yet:

```text
show router isis prefix-sids
show router bgp summary family evpn
show service service-using
```

> **Expected:** All 6 Node-SIDs are present, 2 iBGP EVPN peers (`10.0.0.1` and `10.0.0.2`) are established, and `show service service-using` returns `No Matching Entries`.

---

### 4. Optional: run baseline verification from host

From a host terminal in `labs/lab04-evpn-multihoming`, verify the clean starting baseline:

```sh
./scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming underlay, iBGP EVPN, and Customer A are healthy while Customer B is cleanly unconfigured.

## 5. Configure All-Active LAG & ESI on sr1a and sr1b

Port `1/1/c4/1` (toward [custB-colo](node:custB-colo)) is already broken out and set to `mode access` / `encap-type dot1q` on both headend PEs. You will bind it into `lag-2` with matching LACP parameters and associate `lag-2` with `ethernet-segment "ESI-CUSTB-COLO"`.

---

### 1. Configure lag-2 and ESI-CUSTB-COLO on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and apply the Customer B All-Active LAG and Ethernet Segment configuration:

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 32768
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 100
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:02:00:00:02:00
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

> **Expected:** Commit succeeds cleanly. `top` returns from the `association lag "lag-2"` sub-context back to `/configure` before enabling the Ethernet Segment.

---

### 2. Configure matching lag-2 and ESI-CUSTB-COLO on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin`) and configure the matching `lag-2` (`priority 200` on `1/1/c4/1`) and identical 10-byte ESI:

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 32768
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 200
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:02:00:00:02:00
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

> **Expected:** Both headend PEs now present the exact same LACP Partner System ID (`00:00:00:00:00:22`) and Key (`200`) to `custB-colo`.

---

### 3. Verify LACP bond0, ESI state & EVPN Type-4 ES routes

First verify `bond0` on [custB-colo](node:custB-colo):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

Then on [sr1a](node:sr1a), inspect `lag-2`, `ESI-CUSTB-COLO`, and EVPN Type-4 ES routes:

```text
show lag 2
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

> **Expected:** `custB-colo` reports `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:22`. On `sr1a`, `ESI-CUSTB-COLO` is `Oper State: Up`, `Oper Multi-homing: allActive`, and `eth-seg` shows `01:00:00:00:00:02:00:00:02:00` advertised by `10.0.0.2` (`sr1b`).

## 6. Configure Customer B EVPN-VPWS Epipes on sr1a and sr1b

Now bind Customer B's colocated trunk VLANs (`lag-2:11` and `lag-2:12`) to RFC 8214 EVPN-VPWS services `CUST-B-SITE1` (`201`, `evi 201`) and `CUST-B-SITE2` (`202`, `evi 202`) on both headend PEs. Because each SAP lives on `lag-2` (associated with `ESI-CUSTB-COLO`), SR OS automatically stamps the non-zero ESI onto its EVPN Type-1 EAD/EVI routes.

---

### 1. Configure Epipes 201 & 202 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and create `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b1)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20101"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo VLAN 11 (ESI-CUSTB-COLO -> ixr-b1)"
service epipe "CUST-B-SITE1" sap lag-2:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20201"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo VLAN 12 (ESI-CUSTB-COLO -> ixr-b2)"
service epipe "CUST-B-SITE2" sap lag-2:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

> **Expected:** `sr1a` commits cleanly and begins advertising Type-1 EAD/EVI routes for EVI `201` (`eth-tag 11`) and EVI `202` (`eth-tag 12`) with `ESI-CUSTB-COLO`.

---

### 2. Configure Epipes 201 & 202 on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin`) and apply the matching services with `sr1b`'s unique Route Distinguishers (`65000:20102` and `65000:20202`):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b1)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo VLAN 11 (ESI-CUSTB-COLO -> ixr-b1)"
service epipe "CUST-B-SITE1" sap lag-2:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo VLAN 12 (ESI-CUSTB-COLO -> ixr-b2)"
service epipe "CUST-B-SITE2" sap lag-2:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

> **Expected:** Both headend PEs now advertise identical `ESI-CUSTB-COLO` Type-1 EAD/ES and EAD/EVI routes toward the Route Reflector clients.

---

### 3. Verify headend Epipes & SAPs

Check service and SAP status on [sr1a](node:sr1a) (and optionally [sr1b](node:sr1b)):

```text
show service service-using
show service sap-using
```

> **Expected:** Epipes `101`, `102`, `201`, and `202` are all listed, with `lag-2:11` and `lag-2:12` SAPs `Up/Up` (services `201`/`202` come `Oper Up` once the remote IXR-e2n endpoints advertise their matching `eth-tag`s in Step 7).

## 7. Configure remote access PEs ixr-b1 and ixr-b2

Now provision the remote EVPN-VPWS endpoints on [ixr-b1](node:ixr-b1) (`Epipe 201`) and [ixr-b2](node:ixr-b2) (`Epipe 202`) with `ecmp 2` so each remote PE resolves `ESI-CUSTB-COLO` across both `sr1a` and `sr1b` simultaneously.

---

### 1. Configure Epipe 201 on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and create `CUST-B-SITE1` (`service-id 201`, local `eth-tag 201`, remote `eth-tag 11`, `ecmp 2`):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ixr-b1 <-> ESI-CUSTB-COLO)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20121"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c2/1 description "Cust-B Site 1 CE untagged access (ce-b1:eth1)"
service epipe "CUST-B-SITE1" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
commit
exit all
```

> **Expected:** `ixr-b1` imports `target:65000:201` from both `sr1a` and `sr1b` and binds `epipe 201` over SR-ISIS.

---

### 2. Configure Epipe 202 on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin`) and create `CUST-B-SITE2` (`service-id 202`, local `eth-tag 202`, remote `eth-tag 12`, `ecmp 2`):

```text
configure global
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ixr-b2 <-> ESI-CUSTB-COLO)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20222"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c2/1 description "Cust-B Site 2 CE untagged access (ce-b2:eth1)"
service epipe "CUST-B-SITE2" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

> **Expected:** `ixr-b2` brings up `epipe 202` with dual-PE ECMP aliasing toward `sr1a` and `sr1b`.

---

### 3. Verify EVPN Type-1 routes & dual-PE ECMP aliasing

On [ixr-b1](node:ixr-b1) (and repeat with `202` on [ixr-b2](node:ixr-b2)), inspect the EVPN Type-1 auto-discovery routes and ESI ECMP destinations:

```text
show service id 201 base
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
show router bgp routes evpn auto-disc
```

> **Expected:** `epipe 201` is `Admin Up / Oper Up`, and `evpn-mpls esi` shows BOTH `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`) as `Up` over `isis:` SR-MPLS tunnels.

## 8. Verify end-to-end reachability & live PE failover

Test Customer B data-plane forwarding, multi-tenant isolation, and live headend PE failover with zero packet loss.

---

### 1. Ping across Customer B & confirm isolation

Ping from [ce-b1](node:ce-b1) to [custB-colo](node:custB-colo) (`10.20.10.1`), across to [ce-b2](node:ce-b2) (`10.20.12.1`), and verify isolation from Customer A (`10.10.11.1`):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

> **Expected:** Both Customer B pings return `0% packet loss`, while the ping to Customer A (`10.10.11.1`) fails with `100% packet loss`.

---

### 2. Trigger live headend failover on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and shut Customer B's colo port `1/1/c4/1` (`lag-2` / `ESI-CUSTB-COLO`):

```text
configure global
port 1/1/c4/1 admin-state disable
commit
exit all
```

> **Expected:** `lag-2` and `ESI-CUSTB-COLO` transition `Oper State: Down` on `sr1a`, triggering immediate EVPN Type-1 EAD/ES mass withdrawal toward all remote PEs.

---

### 3. Verify failover convergence & 0% packet loss

Check `bond0` on [custB-colo](node:custB-colo) and ping from [ce-b1](node:ce-b1) to [ce-b2](node:ce-b2):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

On [ixr-b1](node:ixr-b1), verify `10.0.0.1` (`sr1a`) was withdrawn and 100% of traffic now resolves via `10.0.0.2` (`sr1b`, transiting `sr1a` as an SR-MPLS LSR using Node-SID `16102`):

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `custB-colo` `bond0` remains `up` with `Number of ports: 1` (`eth2` -> `sr1b`), `ixr-b1` lists ONLY `10.0.0.2` (`isis:`) as `Up`, and `ce-b1` -> `ce-b2` passes at `0% packet loss`.

---

### 4. Restore sr1a port 1/1/c4/1 & verify recovery

Re-enable `1/1/c4/1` on [sr1a](node:sr1a):

```text
configure global
port 1/1/c4/1 admin-state enable
commit
exit all
```

Verify dual-PE ECMP aliasing returns on [ixr-b1](node:ixr-b1) (`10.0.0.1` and `10.0.0.2` both `Up`):

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `ESI-CUSTB-COLO` returns `Oper State: Up`, `custB-colo` `bond0` recovers `Number of ports: 2`, and `ixr-b1` restores dual-PE ECMP aliasing across both `sr1a` and `sr1b`.

---

### 5. Run the automated completion & failover grading suites

From a host terminal in `labs/lab04-evpn-multihoming`, run full verification and the automated failover test (which uses an `EXIT` trap to guarantee ports are always restored):

```sh
./scripts/verify.sh
./scripts/verify.sh --failover
```

> **Expected:** All verification and failover checks pass with `0 FAILED`. Complete reference configs for [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab TopoViewer toolbar, or run `sudo containerlab destroy -t lab04-evpn-multihoming.clab.yml --cleanup` from `labs/lab04-evpn-multihoming`.
