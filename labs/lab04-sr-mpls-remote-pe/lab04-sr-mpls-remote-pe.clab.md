---
title: "Lab 4 — Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)"
duration: 45m
---

In the last lab (Lab 3), we added Active/Active dual-headend multihoming (`lag-2` and `ESI-CUSTB-COLO`) on [sr1a](node:sr1a) and [sr1b](node:sr1b), while the remote Nokia 7250 IXR-e2n access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) stayed pure Layer 2 switches connected through an aggregation LAG. In this lab, both headend Ethernet Segments carry over pre-built, and we retire the Layer 2 aggregation LAG to add **SR-MPLS** and **RFC 8214 EVPN-VPWS** directly on the remote access PEs so each PE discovers headend services dynamically via BGP and load-balances across both [sr1a](node:sr1a) and [sr1b](node:sr1b) with ECMP aliasing. **Customer A** starts running as a live reference while you bring **Customer B** onto SR-MPLS end to end.

> **Launching & stopping this lab:** Click **▶ Play (Deploy)** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --reconfigure` from the repository root (inspect with `containerlab inspect -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml`). When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the SR-MPLS fabric & Customer A reference**: Verify the headend SR-ISIS/iBGP Route Reflectors, pre-built `lag-2`/`ESI-CUSTB-COLO` carried over from Lab 3, and Customer A's live `ecmp 2` EVPN-VPWS circuits. *(Steps 2–4)*
- **Build the SR-MPLS & iBGP EVPN underlay ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2))**: Upgrade the remote IXRs from pure L2 by configuring IS-IS Level-2 with SRGB Node-SIDs (`121`, `122`) and iBGP `evpn` peering to Route Reflectors [sr1a](node:sr1a) and [sr1b](node:sr1b). *(Steps 5–6)*
- **Signal RFC 8214 EVPN-VPWS circuits (`epipe 201`, `202`)**: Replace manual hop-by-hop VLAN stitching with BGP-signaled reciprocal `eth-tag` attachment circuits and `ecmp 2` aliasing across [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b). *(Step 7)*
- **Verify ECMP aliasing & live headend failover**: Confirm dual SR-ISIS next-hops (`16101` & `16102`) in the forwarding plane and prove seamless convergence when a headend fails. *(Step 8)*

In Lab 3 you mastered dual-homed Active/Active LACP multihoming (`lag-2` and `ESI-CUSTB-COLO`) on [sr1a](node:sr1a) and [sr1b](node:sr1b), while the remote IXR access PEs remained pure Layer 2 devices connected through an aggregation LAG.

In Lab 4, **both headend Ethernet Segments (`lag-1`/`ESI-CUSTA-COLO` and `lag-2`/`ESI-CUSTB-COLO`) are already up from the start** — zero repetition and zero backwards steps. Instead, we retire the Layer 2 aggregation LAG and extend **SR-MPLS + EVPN-VPWS** directly to every remote `7250 IXR-e2n`:

- **Segment Routing (Node-SIDs & SRGB `16000–23999`)**: IS-IS advertises a short global index per router (`101`–`122`). Every PE adds `16000 + index` to compute globally consistent MPLS transport labels (`16101`–`16122`) and install shortest-path `isis (0)` MPLS tunnels automatically — no LDP needed.
- **iBGP EVPN Route Reflectors**: Remote IXRs peer only with the two headend RRs ([sr1a](node:sr1a) `10.0.0.1` and [sr1b](node:sr1b) `10.0.0.2`) using their `/32` `system` IPs, avoiding a full iBGP mesh.
- **RFC 8214 EVPN-VPWS (`local/remote-attachment-circuit`)**: Replaces manual Layer 2 VLAN stitching. Each PE advertises a BGP Type-1 route carrying its `eth-tag` and service label; matching `route-target` and reciprocal `eth-tag`s bring up the virtual wire automatically over SR-MPLS.
- **ECMP Aliasing (`ecmp 2`)**: Because both [sr1a](node:sr1a) and [sr1b](node:sr1b) share `ESI-CUSTB-COLO`, both advertise Type-1 EAD routes. Remote IXRs hash traffic across **both** SR-ISIS tunnels (`16101` and `16102`) simultaneously and shift 100% to the survivor if a headend colo link fails.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: Underlay IS-IS/SR-ISIS and iBGP EVPN RRs on [sr1a](node:sr1a) & [sr1b](node:sr1b), **both `lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO`** (`CORE-EVPN` protected), [agg1](node:agg1) (`mtu 9212`, `mac-vrf-ixr-*`), all FRR routers, and **all of Customer A** ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), and Epipes `101`/`102` with `ecmp 2` aliasing).

- **Your hands-on task**: On [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) (where base ports and `/31` interfaces are ready), build IS-IS/SR-ISIS (`SID 121`/`122`), iBGP EVPN (`ibgp-rr`), and EVPN-VPWS Epipes `201`/`202` with `ecmp 2` aliasing; on [sr1a](node:sr1a) and [sr1b](node:sr1b), add Epipes `201`/`202` reusing the already-up `lag-2`; then verify ECMP aliasing and live PE failover.

## 2. Trace SR-MPLS, EVPN-VPWS & ECMP aliasing

Follow how a loopback ping moves from [ce-a1](node:ce-a1) (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and onward to [ce-a2](node:ce-a2) (`10.10.12.1`):

1. [ce-a1](node:ce-a1) **(customer branch router)** sends an **untagged** Ethernet frame out `eth1` (`10.10.1.2/30`) toward its default gateway `10.10.1.1` (which lives on the customer's colo router, [custA-colo](node:custA-colo):`bond0.11`).

2. [ixr-a1](node:ixr-a1) **(provider router on customer's premises)** ingresses the frame on `sap 1/1/c2/1` inside `epipe "CUST-A-SITE1"` (`service-id 101`, `evi 101`). Because both [sr1a](node:sr1a) and [sr1b](node:sr1b) advertised EVPN **Type-1 EAD/ES** and **EAD/EVI** routes for `ESI-CUSTA-COLO` (`eth-tag 11`), [ixr-a1](node:ixr-a1) pushes a **2-label MPLS stack** and hashes over the **provider access circuit** across BOTH SR-ISIS tunnels (`ecmp 2`):
   - **Path A (`sr1a`)**: Outer SR Node-SID `16101` + Inner EVPN-VPWS service label from `sr1a`
   - **Path B (`sr1b`)**: Outer SR Node-SID `16102` + Inner EVPN-VPWS service label from `sr1b`

3. [agg1](node:agg1) **(SP aggregation switch in the POP)** acts as a transparent Layer 2 fiber-aggregation mux (`mtu 9212`), bridging the MPLS-labeled frame across `mac-vrf-ixr-a1` (`e1-3.0` -> `e1-1.101`, VLAN `101`) to [sr1a](node:sr1a).

   > **Why dot1q underlay subinterfaces on `sr1a`/`sr1b`?** Using VLAN `101`/`201` on `sr1a:1/1/c2/1` (`mtu 9004`) and VLAN `102`/`202` on `sr1b:1/1/c2/1` (`mtu 9004`) lets one physical headend trunk port carry multiple isolated point-to-point `/31` IS-IS/SR-MPLS links through `agg1` — with the extra 4 bytes keeping the auto-derived IP MTU (`8986`) identical to `ixr-*` (`mtu 9000` untagged).

4. On the **dual SP headend PEs in the POP**: if the flow carries **SID `16101`**, [sr1a](node:sr1a) pops both MPLS labels, pushes customer VLAN `11`, and delivers out `sap lag-1:11` into [custA-colo](node:custA-colo)'s `bond0.11`. If it carries **SID `16102`**, [sr1a](node:sr1a) acts as an SR-MPLS transit LSR and forwards it across `to-sr1b` (`10.0.11.0/31`) so [sr1b](node:sr1b) pops the labels and delivers out `lag-1:11`.

5. [custA-colo](node:custA-colo) **(customer colocated hub router in the POP)** routes the packet at Layer 3 out `bond0.12` (VLAN `12`), hashing over `eth1` ([sr1a](node:sr1a)) or `eth2` ([sr1b](node:sr1b)). The receiving headend PE encapsulates it into Epipe `102` (outer SR Node-SID `16112` + inner EVPN service label) toward [ixr-a2](node:ixr-a2) and [ce-a2](node:ce-a2).

---

### Addressing, SID, ESI & EVPN-VPWS cheat sheet

| Customer | Pre-Configured ESI & LAG (`sr1a` / `sr1b`) | Epipe / EVI / RT | Headend SAP & Eth-Tag | Remote PE (`System IP` / `SID` / `/31`) | Remote CE IP / Loopback | Status |
|---|---|---|---|---|---|---|
| **Cust-A** | `ESI-CUSTA-COLO` (`:01:00`) · `lag-1` (`:11`, key `100`) | `101` / `101` / `65000:101` | `lag-1:11` (`11` <-> `101`) | [ixr-a1](node:ixr-a1) (`10.0.0.11` / `16111` / `10.0.101.1`) | [ce-a1](node:ce-a1) (`10.10.1.2/30` · `10.10.11.1/32`) | Pre-configured |
| **Cust-A** | `ESI-CUSTA-COLO` (shared `lag-1`) | `102` / `102` / `65000:102` | `lag-1:12` (`12` <-> `102`) | [ixr-a2](node:ixr-a2) (`10.0.0.12` / `16112` / `10.0.102.1`) | [ce-a2](node:ce-a2) (`10.10.2.2/30` · `10.10.12.1/32`) | Pre-configured |
| **Cust-B** | `ESI-CUSTB-COLO` (`:02:00`) · `lag-2` (`:22`, key `200`) **UP** | `201` / `201` / `65000:201` | `lag-2:11` (`11` <-> `201`) | [ixr-b1](node:ixr-b1) (`10.0.0.21` / `16121` / `10.0.201.1`) | [ce-b1](node:ce-b1) (`10.20.1.2/30` · `10.20.11.1/32`) | **You build** |
| **Cust-B** | `ESI-CUSTB-COLO` (shared `lag-2`) **UP** | `202` / `202` / `65000:202` | `lag-2:12` (`12` <-> `202`) | [ixr-b2](node:ixr-b2) (`10.0.0.22` / `16122` / `10.0.202.1`) | [ce-b2](node:ce-b2) (`10.20.2.2/30` · `10.20.12.1/32`) | **You build** |

Headend PEs: [sr1a](node:sr1a) (`10.0.0.1/32`, SID `16101`, RR `cluster-id 10.0.0.1`) & [sr1b](node:sr1b) (`10.0.0.2/32`, SID `16102`, RR `cluster-id 10.0.0.2`). Colo loopbacks: `custA-colo` `10.10.10.1/32`, `custB-colo` `10.20.10.1/32`.

## 3. Verify Customer A as a working reference

Before configuring Customer B, inspect Customer A's working SR-MPLS underlay, iBGP EVPN RR sessions, and dual-PE ECMP aliasing as your live blueprint.

---

### 1. Ping across Customer A

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across [custA-colo](node:custA-colo) to [ce-a2](node:ce-a2) (`10.10.12.1`):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, proving Customer A's end-to-end SR-MPLS + EVPN-VPWS service is working out of the box.

---

### 2. Inspect working remote PE blueprint on ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to inspect IS-IS L2, SR-ISIS Prefix-SIDs, `isis (0)` tunnels, iBGP EVPN RR sessions, and Epipe `101` ECMP aliasing:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
```

> **Expected:** IS-IS L2 is `Up` toward `sr1a`, reference Prefix-SIDs (`16101`, `16102`, `16111`, `16112`) and remote `isis (0)` tunnels are installed, both RR sessions (`10.0.0.1` and `10.0.0.2`) are Established, and Epipe `101` lists BOTH `10.0.0.1` and `10.0.0.2` as `Up` over `isis:` tunnels.

---

### 3. Inspect headend ESIs & RRs on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to confirm BOTH `lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO` (from Lab 3) are already `Up` alongside `CORE-EVPN` and EVPN Type-4 ES routes:

```text
show lag 1
show lag 2
show service oper-group "CORE-EVPN"
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

> **Expected:** Both `lag-1` and `lag-2` are `Up/Up`, `CORE-EVPN` is `up`, `ESI-CUSTB-COLO` is `Oper State: Up` / `allActive`, and Customer A's Type-4 ES route (`01:00:00:00:00:01:00:00:01:00`) is exchanged with `sr1b` (`10.0.0.2`). (SR OS originates `ESI-CUSTB-COLO`'s Type-4 ES route once you bind Epipes `201`/`202` to `lag-2` in Section 7.)

---

### 4. Inspect underlay transport bridges on agg1

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) to confirm all four underlay `mac-vrf-ixr-*` instances and `mtu 9212` ports are operational:

```text
show network-instance summary
info from state interface ethernet-1/* mtu
```

> **Expected:** `mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, and `mac-vrf-ixr-b2` are `up`, and `ethernet-1/1` through `ethernet-1/6` all show `mtu 9212`.

## 4. Confirm Customer B baseline state

Lab 3's dual-homed headend (`lag-2` and `ESI-CUSTB-COLO`) is already live — only the remote PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and Customer B's EVPN-VPWS Epipes (`201`, `202`) remain to be built.

---

### 1. Confirm custB-colo 802.3ad LACP bond0 is already UP

Check Linux bonding state on [custB-colo](node:custB-colo):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

> **Expected:** `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:22` — proving zero backwards step from Lab 3.

---

### 2. Confirm Customer B ping currently fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

> **Expected:** `100% packet loss` because `ixr-b1`/`ixr-b2` do not yet run SR-MPLS, iBGP EVPN, or Epipes `201`/`202`.

---

### 3. Inspect base ports & /31 interfaces on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm base ports (`1/1/c1/1` `mtu 9000`, `1/1/c2/1` access) and interfaces (`system` `10.0.0.21/32`, `to-sr1a` `10.0.201.1/31`) are pre-configured while IS-IS, BGP, and Epipes are empty:

```text
show port 1/1/c1/1
show router interface
show router route-table
show service service-using
```

**What to look for:**
- **`show port 1/1/c1/1`:** In the top summary block, confirm `Oper State : up`, `Configured Mode : network`, and `MTU : 9000` (ready for MPLS transport; ignore the lower transceiver and counter lines).
- **`show router interface`:** Confirm `system` (`10.0.0.21/32`) and `to-sr1a` (`10.0.201.1/31`) are both `Up / Up`.
- **`show router route-table`:** Confirm only the two local routes (`10.0.0.21/32` and `10.0.201.0/31`) appear — zero IS-IS or remote loopback routes yet.
- **`show service service-using`:** Confirm no Customer B Epipes (`201`/`202`) exist yet (ignore any built-in `_tmnx_Internal*` rows).

> **Expected:** `system` and `to-sr1a` are `Up/Up`, `show router route-table` shows only the two local routes (IS-IS is not configured yet), and no Customer B services exist yet.

---

### 4. Optional: run baseline verification from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming headend ESIs and Customer A are healthy while `ixr-b1`/`ixr-b2` and Customer B Epipes are cleanly unconfigured.

## 5. Build SR-MPLS underlay (IS-IS L2 & SR-ISIS) on ixr-b1 & ixr-b2

Configure the shared SRGB (`16000–23999`), IS-IS Level-2 (`area 49.0001`, `wide-metrics-only true`), and Segment Routing Node-SIDs (`121` -> label `16121` on [ixr-b1](node:ixr-b1), `122` -> label `16122` on [ixr-b2](node:ixr-b2)).

---

### 1. Configure SRGB, IS-IS L2 & SR-ISIS on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and enable SR-MPLS over IS-IS:

```text
configure private
router "Base" mpls-labels static-label-range 15968
router "Base" mpls-labels sr-labels start 16000 end 23999
router "Base" isis 0 admin-state enable
router "Base" isis 0 advertise-router-capability area
router "Base" isis 0 area-address [49.0001]
router "Base" isis 0 level-capability 2
router "Base" isis 0 traffic-engineering true
router "Base" isis 0 level 2 wide-metrics-only true
router "Base" isis 0 segment-routing admin-state enable
router "Base" isis 0 segment-routing prefix-sid-range global
router "Base" isis 0 interface "system" passive true
router "Base" isis 0 interface "system" ipv4-node-sid index 121
router "Base" isis 0 interface "to-sr1a" interface-type point-to-point
router "Base" isis 0 interface "to-sr1a" level 2 metric 100
commit
exit all
```

> **Expected:** `ixr-b1` forms an IS-IS L2 adjacency with `sr1a` over VLAN `201` (`10.0.201.0/31`) and advertises `10.0.0.21/32` with Node-SID index `121` (`16121`).

---

### 2. Configure SRGB, IS-IS L2 & SR-ISIS on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin`) and repeat for Site 2 (`to-sr1b`, Node-SID `122` -> `16122`):

```text
configure private
router "Base" mpls-labels static-label-range 15968
router "Base" mpls-labels sr-labels start 16000 end 23999
router "Base" isis 0 admin-state enable
router "Base" isis 0 advertise-router-capability area
router "Base" isis 0 area-address [49.0001]
router "Base" isis 0 level-capability 2
router "Base" isis 0 traffic-engineering true
router "Base" isis 0 level 2 wide-metrics-only true
router "Base" isis 0 segment-routing admin-state enable
router "Base" isis 0 segment-routing prefix-sid-range global
router "Base" isis 0 interface "system" passive true
router "Base" isis 0 interface "system" ipv4-node-sid index 122
router "Base" isis 0 interface "to-sr1b" interface-type point-to-point
router "Base" isis 0 interface "to-sr1b" level 2 metric 100
commit
exit all
```

> **Expected:** `ixr-b2` forms an IS-IS L2 adjacency with `sr1b` over VLAN `202` (`10.0.202.0/31`) and advertises `10.0.0.22/32` with Node-SID index `122` (`16122`).

---

### 3. Verify end-to-end SR-ISIS Node-SIDs & tunnels

On [ixr-b1](node:ixr-b1) (and optionally [ixr-b2](node:ixr-b2)), inspect IS-IS adjacency, Prefix-SIDs, and installed SR-MPLS tunnels:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

> **Expected:** `to-sr1a` is `L2 Up`, all 6 Node-SIDs (`101`, `102`, `111`, `112`, `121`, `122` -> `16101`–`16122`) appear in `prefix-sids`, and `tunnel-table` shows 5 remote `isis (0)` tunnels (including `10.0.0.1/32` and `10.0.0.2/32`).

## 6. Establish iBGP EVPN Route Reflection on ixr-b1 & ixr-b2

With `/32` `system` IPs reachable over IS-IS, bring up the **iBGP EVPN** control plane (`AS 65000`, `family evpn true`) from both remote PEs to both Route Reflectors ([sr1a](node:sr1a) `10.0.0.1` and [sr1b](node:sr1b) `10.0.0.2`).

---

### 1. Configure iBGP EVPN peering on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and create `group "ibgp-rr"` (`local-address 10.0.0.21`) peering with both RRs:

```text
configure private
router "Base" bgp admin-state enable
router "Base" bgp connect-retry 5
router "Base" bgp rapid-withdrawal true
router "Base" bgp rapid-update evpn true
router "Base" bgp group "ibgp-rr" peer-as 65000
router "Base" bgp group "ibgp-rr" type internal
router "Base" bgp group "ibgp-rr" local-address 10.0.0.21
router "Base" bgp group "ibgp-rr" peer-ip-tracking true
router "Base" bgp group "ibgp-rr" keepalive 5
router "Base" bgp group "ibgp-rr" hold-time seconds 15
router "Base" bgp group "ibgp-rr" family evpn true
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend RR & ESI PE-A)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend RR & ESI PE-B)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

> **Expected:** `ixr-b1` opens two `evpn` iBGP sessions using its `system` IP (`10.0.0.21`) toward both headend Route Reflectors.

---

### 2. Configure iBGP EVPN peering on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin`) and apply the matching `ibgp-rr` group (`local-address 10.0.0.22`):

```text
configure private
router "Base" bgp admin-state enable
router "Base" bgp connect-retry 5
router "Base" bgp rapid-withdrawal true
router "Base" bgp rapid-update evpn true
router "Base" bgp group "ibgp-rr" peer-as 65000
router "Base" bgp group "ibgp-rr" type internal
router "Base" bgp group "ibgp-rr" local-address 10.0.0.22
router "Base" bgp group "ibgp-rr" peer-ip-tracking true
router "Base" bgp group "ibgp-rr" keepalive 5
router "Base" bgp group "ibgp-rr" hold-time seconds 15
router "Base" bgp group "ibgp-rr" family evpn true
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend RR & ESI PE-A)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend RR & ESI PE-B)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

> **Expected:** `ixr-b2` establishes dual iBGP EVPN sessions with both `sr1a` and `sr1b`.

---

### 3. Verify Established iBGP EVPN RR sessions

Check `show router bgp summary family evpn` on [ixr-b1](node:ixr-b1) and [sr1a](node:sr1a):

```text
show router bgp summary family evpn
```

> **Expected:** `ixr-b1` (and `ixr-b2`) show 2 Established peers (`10.0.0.1` and `10.0.0.2`); `sr1a` (and `sr1b`) now show all 5 Established peers (`sr1b`/`sr1a` plus all 4 remote IXRs).

## 7. Provision EVPN-VPWS Epipes (201 & 202) with ECMP Aliasing

Now build Customer B's two RFC 8214 EVPN-VPWS services (`CUST-B-SITE1` `201` and `CUST-B-SITE2` `202`). On [sr1a](node:sr1a) and [sr1b](node:sr1b), each Epipe simply reuses the already-up `lag-2` (`ESI-CUSTB-COLO`) SAPs (`lag-2:11` and `lag-2:12`), so SR OS automatically stamps the shared ESI onto its Type-1 EAD routes. On [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2), `ecmp 2` enables simultaneous dual-PE forwarding across both SR-ISIS tunnels (`16101` and `16102`).

---

### 1. Configure Epipes 201 & 202 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and create `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`):

```text
configure private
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

> **Expected:** `sr1a` commits cleanly and advertises Type-1 EAD/ES and EAD/EVI routes for EVI `201` (`eth-tag 11`) and EVI `202` (`eth-tag 12`) stamped with `ESI-CUSTB-COLO`.

---

### 2. Configure Epipes 201 & 202 on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin`) and apply the matching services with `sr1b`'s unique per-PE Route Distinguishers (`65000:20102` and `65000:20202`):

```text
configure private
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

> **Expected:** Both headend PEs now advertise `ESI-CUSTB-COLO` Type-1 EAD routes with unique RDs so Route Reflectors reflect BOTH `sr1a` and `sr1b` paths to the remote IXRs.

---

### 3. Configure Epipe 201 with ecmp 2 on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and create `CUST-B-SITE1` (`service-id 201`, local `eth-tag 201`, remote `eth-tag 11`, `ecmp 2`):

```text
configure private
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

> **Expected:** `ixr-b1` imports `target:65000:201` from both `sr1a` and `sr1b` and resolves `epipe 201` over 2-way SR-ISIS ECMP aliasing.

---

### 4. Configure Epipe 202 with ecmp 2 on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin`) and create `CUST-B-SITE2` (`service-id 202`, local `eth-tag 202`, remote `eth-tag 12`, `ecmp 2`):

```text
configure private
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

> **Expected:** `ixr-b2` brings up `epipe 202` with dual-PE ECMP aliasing toward both `sr1a` and `sr1b`.

## 8. Verify ECMP aliasing, traffic & live PE failover

Verify EVPN Type-1 EAD routes, dual-PE ECMP aliasing, end-to-end Customer B traffic, tenant isolation, and live headend failover with zero packet loss.

---

### 1. Inspect EVPN Type-1 routes & dual-PE ECMP aliasing on ixr-b1

On [ixr-b1](node:ixr-b1) (and repeat with `202` on [ixr-b2](node:ixr-b2)), inspect the EVPN-VPWS service and its Type-1 EAD aliasing next-hops:

```text
show service id 201 base
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
show router bgp routes evpn auto-disc
```

> **Expected:** `epipe 201` is `Admin Up / Oper Up`, `auto-disc` shows Type-1 EAD/ES (`MaxET`) and EAD/EVI (`eth-tag 11`) routes from BOTH `10.0.0.1` and `10.0.0.2`, and `evpn-mpls esi` shows BOTH `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`) as `Up` over `isis:` SR-MPLS tunnels.

---

### 2. Ping across Customer B & confirm tenant isolation

Ping from [ce-b1](node:ce-b1) to [custB-colo](node:custB-colo) (`10.20.10.1`), across to [ce-b2](node:ce-b2) (`10.20.12.1`), and confirm strict isolation from Customer A (`10.10.11.1`):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

> **Expected:** Both Customer B pings succeed with `0% packet loss`, while the ping to Customer A (`10.10.11.1`) fails with `100% packet loss`.

---

### 3. Trigger live headend failover on sr1a & verify 0% loss

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and shut Customer B's colo port `1/1/c4/1`:

```text
configure private
port 1/1/c4/1 admin-state disable
commit
exit all
```

Verify `bond0` stays up on [custB-colo](node:custB-colo) (1 active link via `sr1b`), `ce-b1` -> `ce-b2` passes at 0% loss, and [ixr-b1](node:ixr-b1) shifts 100% to `10.0.0.2` (`sr1b`, transiting `sr1a` as an SR-MPLS LSR via SID `16102`):

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

On [ixr-b1](node:ixr-b1):

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `sr1a` immediately withdraws its Type-1 EAD routes, `ixr-b1` lists ONLY `10.0.0.2` (`isis:`) as `Up`, `custB-colo` `bond0` stays `up` and converges to `Number of ports: 1` (allow ~5–10 seconds for LACP partner timeout), and pings pass with `0% packet loss`.

---

### 4. Restore sr1a port 1/1/c4/1 & verify ECMP recovery

Re-enable `1/1/c4/1` on [sr1a](node:sr1a):

```text
configure private
port 1/1/c4/1 admin-state enable
commit
exit all
```

Confirm dual-PE ECMP aliasing returns on [ixr-b1](node:ixr-b1):

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `ESI-CUSTB-COLO` returns `Oper State: Up`, `custB-colo` `bond0` recovers `Number of ports: 2`, and `ixr-b1` restores BOTH `10.0.0.1` and `10.0.0.2` over `isis:`.

---

### 5. Run the automated verification & failover grading suites

From a host terminal at the repository root, run the custom verification script included with this lab for full completion verification and automated failover testing (protected by an `EXIT` trap so ports are always restored):

```sh
./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh
./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --failover
```

> **Expected:** All verification and failover checks pass with `0 FAILED`. Complete reference configs for [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --cleanup` from the repository root.
