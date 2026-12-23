---
title: "Lab 3 — Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)"
duration: 45m
---

In the last two labs (Labs 1 and 2), we built single-tag and QinQ `epipe` circuits through a single headend router ([sr1a](node:sr1a)), leaving every customer site exposed to a single point of failure. In this lab, we return to single-tag VLANs (`11` / `12`), keep all four remote Nokia 7250 IXR-e2n access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) **100% pure Layer 2** with zero MPLS or BGP, and add a **second Nokia 7750 SR-1 headend ([sr1b](node:sr1b))** paired with [sr1a](node:sr1a) in an **Active/Active EVPN-MPLS multihoming** cluster. **Customer A** runs out of the box as a live reference while you build **Customer B**'s dual-homed LACP LAG, Ethernet Segment, and 2-SAP EVPN-MPLS VPLS services, then prove 0% packet loss during an asymmetric single-link failover.

> **Launching & stopping this lab:** Click **▶ Play (Deploy)** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml --reconfigure` from the repository root (inspect with `containerlab inspect -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml`). When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([ce-a1](node:ce-a1), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)) can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the dual-headend fabric & Customer A reference**: Verify the new 2-node [sr1a](node:sr1a) ↔ [sr1b](node:sr1b) SR-ISIS/iBGP EVPN core, `CORE-EVPN` oper-group, and Customer A's working `lag-1` + `vpls 101`/`102`. *(Steps 2–4)*
- **Build Customer B's dual-homed LACP LAG & ESI ([sr1a](node:sr1a), [sr1b](node:sr1b))**: Replace Lab 1's single colo port with `lag-2` using matching LACP parameters and bind `ethernet-segment "ESI-CUSTB-COLO"` across both headends. *(Step 5)*
- **Provision 2-SAP EVPN-MPLS services (`vpls 201`, `202`)**: Replace single-headend Epipes with 2-SAP `vpls` services terminating both `lag-10` (toward [agg1](node:agg1)) and `lag-2` (toward [custB-colo](node:custB-colo)) locally on each headend while remote IXRs stay pure Layer 2. *(Steps 6–7)*
- **Prove zero-loss asymmetric failover**: Confirm normal local switching, verify tenant isolation, and shut a single colo link to watch EVPN-MPLS hairpinning deliver 0% packet loss. *(Step 8)*

In Labs 1 and 2, a single headend PE (`sr1a`) was a single point of failure. In real Service Provider networks, you often want **two Active/Active headend routers** protecting the aggregation switch and colocated customer hubs — **without** having to upgrade every remote access ring to MPLS and BGP.

### Plain-English primer: how dual-headend EVPN multihoming works

- **Active/Active multihoming**: Both [sr1a](node:sr1a) and [sr1b](node:sr1b) forward traffic at the same time. Downstream devices ([agg1](node:agg1), [custA-colo](node:custA-colo), and [custB-colo](node:custB-colo)) plug one cable into `sr1a` and one into `sr1b`, bundling them with standard 802.3ad LACP.
- **6-byte LACP `system-id` vs. 10-byte ESI**: Standard LACP only bundles cables plugged into one switch. Setting the same 6-byte `system-id` (`00:00:00:00:00:22`), `system-priority`, and `administrative-key` makes `sr1a` and `sr1b` look like **one switch** to the customer router. The matching 10-byte **Ethernet Segment Identifier (ESI)** (`01:00:00:00:00:00:22:00:00:22`) is the shared ID BGP-EVPN uses so `sr1a` and `sr1b` know they are attached to the same customer bundle.
- **Why 2-SAP EVPN-MPLS `vpls` on the headends instead of `epipe`?**: In Labs 1–2, an `epipe` was a 2-port virtual cable with no MAC learning. A **VPLS (Virtual Private LAN Service)** is a multipoint Layer 2 virtual switch with a MAC table. Here, each customer site spans **4 attachment points across two headends** (`lag-10` toward `agg1` and `lag-1`/`lag-2` toward the colo hub on both `sr1a` and `sr1b`). Using a 2-SAP `vpls` lets each headend learn MACs, switch traffic **directly** between its two local SAPs during normal operation, and seamlessly **hairpin (detour)** frames over the pre-built 2-node `sr1a <-> sr1b` MPLS link if one cable fails asymmetrically — with **0% packet loss**.
- **Designated Forwarder (DF) & Split-Horizon**: For broadcasts and ARPs (**BUM** traffic) heading down a 2-cable bundle, EVPN elects **one** router per service (EVI) to flood frames out that LAG (preventing duplicates). An **ESI Split-Horizon MPLS label** tags broadcasts sent sideways to the partner PE so they are never echoed back down the same LAG — preventing Layer 2 loops without Spanning Tree (STP).
- **The 3 EVPN Route Types you will see in BGP (the "phonebook")**:
  - **Type-4 (Ethernet Segment / ES)**: Used by routers sharing the same multi-chassis LAG to discover each other and coordinate DF election (deciding which single router sends broadcasts down that LAG).
  - **Type-1 (Auto-Discovery / EAD)**: Used by all EVPN routers to know which LAG member routers are up and can accept traffic — also carries the Split-Horizon MPLS label (preventing broadcast loops) and triggers instant failover when withdrawn.
  - **Type-2 (MAC)**: Used by all EVPN routers to share learned customer MAC addresses (and the EVPN MPLS label to reach them), keeping both headends' MAC tables synced so failover needs zero flooding.
- **MPLS Segment Routing (SR-ISIS) in plain English (the "shipping labels")**: Between `sr1a` and `sr1b`, IS-IS already assigns each router a permanent MPLS address called a **Node-SID** from a shared label block starting at **`16000`** (**SRGB**): `sr1a` has index `101` -> MPLS label **`16101`**, and `sr1b` has index `102` -> MPLS label **`16102`**. Setting `auto-bind-tunnel ... sr-isis true` tells each VPLS to automatically wrap detour frames in the partner's Node-SID (`16102` = *"deliver to `sr1b`"*) plus the BGP EVPN label (*"put inside VPLS 201"*).

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: All four pure-L2 7250 IXR-e2n access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)), the entire SR Linux aggregation switch ([agg1](node:agg1) with LACP `lag1` and `mac-vrf-101/102/201/202`), the 2-node `sr1a <-> sr1b` IS-IS/SR-ISIS/iBGP EVPN fabric, `oper-group "CORE-EVPN"`, `ESI-AGG1` (`lag-10`), all of **Customer A** (`customer "10"`, `lag-1`, `ESI-CUSTA-COLO`, VPLS `101` & `102`), all Customer B FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), and physical port `1/1/c4/1` on both `sr1a` and `sr1b`.

- **Your hands-on task**: Provision **Customer B** Active/Active multihoming on [sr1a](node:sr1a) and [sr1b](node:sr1b) — create `lag-2`, create `ethernet-segment "ESI-CUSTB-COLO"`, create `customer "20"` with the 2-SAP EVPN-MPLS services `vpls 201` (`CUST-B-SITE1`) and `vpls 202` (`CUST-B-SITE2`), and prove asymmetric single-link failover.

## 2. Trace the packet walk & VLAN/ESI map

Follow how a packet travels from [ce-b1](node:ce-b1) (`10.20.11.1`) to [custB-colo](node:custB-colo) (`10.20.10.1`) in both **normal Active/Active** operation and **asymmetric failover**:

1. [ce-b1](node:ce-b1) **(customer branch router)** sends an **untagged** Ethernet frame out `eth1` (`10.20.1.2/30`) toward its default gateway `10.20.1.1` (which lives on the customer's colo router, [custB-colo](node:custB-colo):`bond0.11`).

2. [ixr-b1](node:ixr-b1) **(provider router on customer's premises — 100% pure L2, zero MPLS or BGP)** matches `sap 1/1/c2/1` in local `epipe "CUST-B-SITE1"` (`201`), **pushes SP VLAN 201**, and transmits out `sap 1/1/c1/1:201` across the **provider access circuit** to [agg1](node:agg1).

3. [agg1](node:agg1) **(SP aggregation switch in the POP)** receives VLAN `201` on `ethernet-1/5.201`, bridges it inside `mac-vrf-201` to `lag1.201`, and **LACP-hashes** the flow onto either `ethernet-1/1` (toward [sr1a](node:sr1a)) or `ethernet-1/2` (toward [sr1b](node:sr1b)).

4. **Normal path (local switching)**: Suppose `agg1` hashes the flow to [sr1a](node:sr1a) **(dual SP headend PEs in the POP)**. `sr1a` receives VLAN `201` on `sap lag-10:201` inside `vpls "CUST-B-SITE1"` (`201`), sees that `custB-colo`'s MAC is reachable on its **local** `sap lag-2:11`, **strips VLAN 201, pushes VLAN 11**, and sends it straight out `1/1/c4/1` to [custB-colo](node:custB-colo):`bond0.11`.

5. **Asymmetric failover path (EVPN-MPLS hairpin)**: Now suppose `sr1a`'s colo port `1/1/c4/1` fails while `sr1a <-> agg1` stays up. When `agg1` hashes a frame to `sr1a:lag-10:201`, `sr1a` sees its local `lag-2:11` is down, looks up `custB-colo`'s MAC learned via BGP-EVPN from `sr1b`, encapsulates the frame in **SR-ISIS Node-SID `16102` + EVPN service label**, and hairpins it over `1/1/c1/1` (`10.255.0.0/31`) to [sr1b](node:sr1b). `sr1b` pops MPLS, pushes VLAN `11`, and delivers the frame out `lag-2:11` to [custB-colo](node:custB-colo) with **0% packet loss**.

6. [custB-colo](node:custB-colo) **(customer colocated hub router in the POP)** routes hub-and-spoke packets at Layer 3 from `bond0.11` out `bond0.12` (VLAN `12`), hashing across its surviving LACP link(s) into `vpls 202` (`CUST-B-SITE2`) -> `agg1` -> `ixr-b2` -> [ce-b2](node:ce-b2).

---

### Addressing, VLAN & ESI cheat sheet

| Customer | Remote CE | CE Transit / Loopback | Pure-L2 Access PE | `agg1` MAC-VRF | Headend VPLS & EVI | Access SAP <-> Colo SAP | ESI (`agg1` / Colo) | Status |
|---|---|---|---|---|---|---|---|---|
| **Cust-A** (`cust 10`) | [ce-a1](node:ce-a1) | `10.10.1.2/30` · `10.10.11.1/32` | [ixr-a1](node:ixr-a1) (`101`) | `mac-vrf-101` (`e1-3.101 <-> lag1.101`) | `101` (`CUST-A-SITE1`) | `lag-10:101` <-> `lag-1:11` | `...:10` / `...:11` | Pre-configured |
| **Cust-A** (`cust 10`) | [ce-a2](node:ce-a2) | `10.10.2.2/30` · `10.10.12.1/32` | [ixr-a2](node:ixr-a2) (`102`) | `mac-vrf-102` (`e1-4.102 <-> lag1.102`) | `102` (`CUST-A-SITE2`) | `lag-10:102` <-> `lag-1:12` | `...:10` / `...:11` | Pre-configured |
| **Cust-B** (`cust 20`) | [ce-b1](node:ce-b1) | `10.20.1.2/30` · `10.20.11.1/32` | [ixr-b1](node:ixr-b1) (`201`) | `mac-vrf-201` (`e1-5.201 <-> lag1.201`) | `201` (`CUST-B-SITE1`) | `lag-10:201` <-> `lag-2:11` | `...:10` / `...:22` | **You build** |
| **Cust-B** (`cust 20`) | [ce-b2](node:ce-b2) | `10.20.2.2/30` · `10.20.12.1/32` | [ixr-b2](node:ixr-b2) (`202`) | `mac-vrf-202` (`e1-6.202 <-> lag1.202`) | `202` (`CUST-B-SITE2`) | `lag-10:202` <-> `lag-2:12` | `...:10` / `...:22` | **You build** |

Inter-headend 2-node fabric: [sr1a](node:sr1a) (`10.0.0.1/32`, SID `16101`, `10.255.0.0/31`) <-> [sr1b](node:sr1b) (`10.0.0.2/32`, SID `16102`, `10.255.0.1/31`).

## 3. Inspect the L2 access ring & Customer A reference

Before configuring Customer B, verify that Customer A is working end-to-end and inspect each layer of the topology to see how pure Layer 2 access meets the Active/Active headend pair.

---

### 1. Ping across Customer A

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across [custA-colo](node:custA-colo) to [ce-a2](node:ce-a2) (`10.10.12.1`) *(Linux `ping` flags: `-c 3` = 3 packets, `-W 2` = 2s timeout, `-I 10.10.11.1` = source from loopback instead of `eth1`)*:

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, proving Customer A's dual-homed Active/Active path is live.

---

### 2. Inspect pure-L2 access PE ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) and confirm it runs **only** a local Layer 2 `epipe` (`101`: untagged `1/1/c2/1` <-> dot1q `1/1/c1/1:101`) with zero MPLS, IS-IS, or BGP:

```text
admin show configuration /configure service
show service sap-using
```

**What to look for:**
- **`admin show configuration /configure service`:** Running `admin show configuration` by itself displays the router's full configuration. Adding `/configure service` scopes the output to just that section of the configuration tree — showing only the compact `epipe "CUST-A-SITE1"` (`service-id 101`) block bridging `sap 1/1/c2/1` (untagged `ce-a1`) to `sap 1/1/c1/1:101` (dot1q VLAN `101` to `agg1`).
- **`show service sap-using`:** Confirm both SAPs (`1/1/c1/1:101` and `1/1/c2/1`) in service `101` show `Up / Up`.
- *(Optional: Run `show router status` to verify that `ISIS`, `MPLS`, and `BGP` all show `Not configured`.)*

> **Expected:** Local `epipe "CUST-A-SITE1"` (ID `101`) is `Up/Up` with SAPs `1/1/c2/1` and `1/1/c1/1:101`, and no routing protocol configuration exists.

---

### 3. Inspect agg1 LACP lag1 & MAC-VRFs

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) to verify that `lag1` sees both `sr1a` (`ethernet-1/1`) and `sr1b` (`ethernet-1/2`) as a single LACP partner (`00:00:00:00:00:10`), and that all four `mac-vrf-*` instances are `up`:

```text
show lag lag1 lacp-state
show network-instance summary
```

**What to look for:**
- **`show lag lag1 lacp-state`:** Confirm both `ethernet-1/1` (to `sr1a`) and `ethernet-1/2` (to `sr1b`) are `up` / `ACTIVE` / `IN_SYNC` under the same `Partner Id` (`00:00:00:00:00:10`) and `Partner Key` (`10`) — proving `agg1` sees both headends as one logical LACP peer. *(The SR Linux table is wide, so values may wrap across two lines in narrow terminals.)*
- **`show network-instance summary`:** Confirm `mac-vrf-101`, `mac-vrf-102`, `mac-vrf-201`, and `mac-vrf-202` are all `enable / up` (ignore the built-in `mgmt` `ip-vrf` row).

> **Expected:** `lag1` is `up` with both `ethernet-1/1` and `ethernet-1/2` `IN_SYNC` under `partner-id 00:00:00:00:00:10`, and `mac-vrf-101`, `mac-vrf-102`, `mac-vrf-201`, and `mac-vrf-202` are all `up`.

---

### 4. Inspect sr1a 2-node fabric, ESIs & Customer A VPLS

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to inspect the compact 2-node IS-IS/SR-ISIS/iBGP EVPN peering to [sr1b](node:sr1b), the two pre-configured Ethernet Segments (`ESI-AGG1` and `ESI-CUSTA-COLO`), and Customer A's working 2-SAP VPLS services (`101` and `102`).

> [!NOTE]
> **What is an Ethernet Segment / ESI?** Remember that an **Ethernet Segment** in EVPN represents a link bundle shared across multiple routers (here, a multi-chassis LACP LAG spanning `sr1a` and `sr1b`). The **ESI (Ethernet Segment Identifier)** is the unique 10-byte ID for that multi-chassis LAG — it lets the member routers recognize each other as sharing the same bundle, and tells EVPN routers which PEs can forward traffic to that attached device.

**Why we run `environment more false` first:** By default, SR OS pauses long outputs with `Press any key to continue` (pagination), which interrupts multi-line copy-pastes. Running `environment more false` turns pagination off for your current SSH session only.

```text
environment more false
show router isis adjacency
show router isis prefix-sids
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment
show service oper-group "CORE-EVPN"
show service service-using
```

**What to look for:**
- **`show router isis adjacency` & `show router isis prefix-sids`:** Confirm `sr1b` is `L2 Up` on `to-sr1b` (`Adjacencies : 1` — here `L2` means **IS-IS Level 2** backbone routing, not Layer 2 Ethernet). In `prefix-sids`, you will see SID indexes `101` (`sr1a`) and `102` (`sr1b`) — SR OS adds these to the pre-configured SRGB MPLS label base (`16000`), producing the MPLS Node-SID labels **`16101`** and **`16102`** shown on the diagram.
- **`show router bgp summary family evpn`:** Skip the long block of zero-counter stats at the top and look at the **`BGP EVPN Summary`** table at the bottom — confirm neighbor `10.0.0.2` (`AS 65000`) shows live `Recv/Actv/Sent` route counts (e.g., `16/16/16`; exact numbers vary slightly) rather than `Connect`/`Active`.
- **`show service system bgp-evpn ethernet-segment`:** Confirm both pre-configured ESIs (`ESI-AGG1` ending `:10` and `ESI-CUSTA-COLO` ending `:11`) show `Enabled / Up`.
- **`show service oper-group "CORE-EVPN"`:** An SR OS **oper-group** is a fault-tracking group that watches uplink ports (here the inter-headend core link `1/1/c1/1`) and propagates a failure down to any access LAG monitoring it, preventing an isolated headend from blackholing customer traffic. Confirm `Oper Status: up` (`Members : 1`, `Monitoring : 2`).
- **`show service service-using`:** Confirm Customer A's two `VPLS` services (`101` `CUST-A-SITE1` and `102` `CUST-A-SITE2`, under `CustomerId 10`) are `Up / Up` (ignore the two built-in `_tmnx_Internal*` rows).

> **Expected:** Exactly `1` IS-IS Level-2 (`L2`) adjacency and `1` Established iBGP EVPN peer (`10.0.0.2`), Node-SID indexes `101` (MPLS label `16101`) and `102` (MPLS label `16102`), both `ESI-AGG1` and `ESI-CUSTA-COLO` `Enabled / Up`, and VPLS `101` & `102` `Up/Up`.

## 4. Confirm Customer B is cleanly unconfigured

Customer B's remote access PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)), [agg1](node:agg1) (`mac-vrf-201`/`202`), customer routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), and physical ports `1/1/c4/1` on `sr1a` & `sr1b` are already ready. Confirm the clean starting baseline before building.

> [!NOTE]
> **Customer routers run as Linux containers:** To keep lab CPU and RAM usage low, the customer CE and colo routers (`ce-*`, `cust*-colo`) run as lightweight **FRR Linux containers** rather than full router VMs. That is why you inspect them with standard Linux commands (`ip -br addr show` = brief interface IP list; `/proc/net/bonding/bond0` = Linux's live LACP status file, like `show lag` on a router) instead of a vendor router CLI.

---

### 1. Check custB-colo bond0 & VLAN subinterfaces

Inspect [custB-colo](node:custB-colo)'s addresses and the top 24 summary lines (`head -n 24`) of its LACP bond state:

```sh exec=custB-colo
ip -br addr show
```

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** `lo` (`10.20.10.1/32` — `UNKNOWN` is normal on Linux), `bond0.11` (VLAN 11, `10.20.1.1/30`), and `bond0.12` (VLAN 12, `10.20.2.1/30`) exist (ignore management `eth0` and IPv6 `fe80::` entries; `eth1`/`eth2` have no IPs because they are L2 bond members). Under `Active Aggregator Info:` at the bottom of the 24 lines, even though `MII Status: up` appears, **`Partner Mac Address: 00:00:00:00:00:00`** proves no LACP partner has answered yet.

---

### 2. Confirm Customer B ping fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

> **Expected:** `100% packet loss` — `lag-2`, `ESI-CUSTB-COLO`, and VPLS `201`/`202` do not exist yet on `sr1a` and `sr1b`.

---

### 3. Confirm sr1a port 1/1/c4/1 is ready & lag-2 is absent

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and confirm port `1/1/c4/1` is up in `access / 802.1q` mode while `lag-2` and VPLS `201`/`202` are absent *(we include `environment more false` first so if this is a fresh SSH session, the ~95-line `show port` output won't pause and cut off the next two commands)*:

```text
environment more false
show port 1/1/c4/1
show lag 2
show service service-using
```

> **Expected:** Port `1/1/c4/1` is `up` (`access` / `802.1q`, near the top of the ~95-line output), `show lag 2` prints `No Entries Found` (normal), and only Customer A's VPLS `101` & `102` (`CustomerId 10`) appear in `show service service-using`.

---

### 4. Optional: run baseline verification from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab03-headend-evpn-mh/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming the 2-node fabric, pure-L2 IXRs, `agg1` LACP `lag1`, and Customer A are healthy while Customer B is cleanly unconfigured.

## 5. Configure Customer B LAG & ESI on sr1a and sr1b

Now bring up Customer B's dual-homed LACP bundle (`lag-2`) and Ethernet Segment (`ESI-CUSTB-COLO`) on both headend routers.

Why these exact settings matter:
- **`lacp system-id 00:00:00:00:00:22`**, **`system-priority 100`**, and **`administrative-key 200`** must match identically on `sr1a` and `sr1b` so [custB-colo](node:custB-colo) sees both routers as one LACP actor and bundles `eth1` + `eth2` into `bond0`.
- **`monitor-oper-group "CORE-EVPN"`** ensures that if a headend loses its inter-headend core link (`1/1/c1/1`), it signals LACP standby instead of silently blackholing traffic.
- **`ethernet-segment "ESI-CUSTB-COLO"`** with 10-byte ESI **`01:00:00:00:00:00:22:00:00:22`** and **`multi-homing-mode all-active`** triggers EVPN Type-4 Ethernet Segment routes between `sr1a` and `sr1b` so they discover each other as peers on the same segment and run DF election.

---

### 1. Configure lag-2 and ESI-CUSTB-COLO on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm your prompt says `A:admin@sr1a#`) and apply `lag-2` (`priority 100` on `1/1/c4/1`) and `ESI-CUSTB-COLO` *(optional: run `admin show configuration /configure lag "lag-1"` first to see Customer A's live reference LAG)*:

```text
configure private
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LACP LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 100
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 100
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:00:22:00:00:22
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

> **Expected:** Commit succeeds cleanly.
>
> **MD-CLI note (`top` vs. `exit all` / `/`):** Because `association lag "lag-2"` is a sub-context (not a leaf), MD-CLI moves your prompt inside it. `top` returns to the top of `/configure` **without exiting configuration mode** (keeping your uncommitted candidate changes) — unlike `exit all` or `/` by itself, which exit configuration mode all the way back to operational root `[/]`.

---

### 2. Configure matching lag-2 and ESI-CUSTB-COLO on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin` — confirm your prompt says `A:admin@sr1b#`) and apply the matching `lag-2` (`priority 200` on `1/1/c4/1` as a deterministic LACP tie-breaker — both links still forward in All-Active mode) and identical 10-byte ESI:

```text
configure private
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LACP LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 100
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 200
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:00:22:00:00:22
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

> **Expected:** Both headend PEs now advertise identical LACP partner identity (`00:00:00:00:00:22`, priority `100`, key `200`) to `custB-colo`.

---

### 3. Verify LACP bond0 & ESI-CUSTB-COLO state

First verify `bond0`'s top 24 summary lines on [custB-colo](node:custB-colo):

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

Then on [sr1a](node:sr1a), inspect `lag-2` and `ESI-CUSTB-COLO` *(SR OS note: you configure `lag "lag-2"`, while classic `show` commands take just the number: `show lag 2`)*:

```text
show lag 2
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
```

> **Expected:** `custB-colo` reports `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:22` (`Partner Key: 200`). On `sr1a`, `lag-2` is `up/up` (`Up-Count: 1` is normal because each headend owns 1 physical cable of the 2-chassis bundle, and `MC Act/Stdby: N/A` is normal because EVPN multihoming is used here, similar to the vendor-proprietary SR OS MC-LAG feature) and `ESI-CUSTB-COLO` is `Oper State: Up`, `Oper Multi-homing: allActive`, `Lag: lag-2` (`Oper Group : (Not Specified)` on the ES is normal because `monitor-oper-group "CORE-EVPN"` is on `lag-2`). We'll verify EVPN Type-4 and Type-1 routes in Section 7 once VPLS `201`/`202` SAPs are bound to `lag-2`.

## 6. Configure Customer B EVPN-MPLS VPLS on sr1a

Now create Customer B's dedicated SR OS customer object (`customer "20"`, `customer-id 20`, matching `10.20.x.x` — separate from Customer A's `customer "10"`) and two 2-SAP EVPN-MPLS VPLS services on [sr1a](node:sr1a):
- **`CUST-B-SITE1` (`service-id 201`, `evi 201`)**: Bridges `sap lag-10:201` (from `agg1` / `ixr-b1` / `ce-b1`) <-> `sap lag-2:11` (to `custB-colo:bond0.11`), automatically swapping SP VLAN `201` <-> Customer VLAN `11` just from the SAP tags.
- **`CUST-B-SITE2` (`service-id 202`, `evi 202`)**: Bridges `sap lag-10:202` (from `agg1` / `ixr-b2` / `ce-b2`) <-> `sap lag-2:12` (to `custB-colo:bond0.12`), automatically swapping SP VLAN `202` <-> Customer VLAN `12`.

Each VPLS has three parts — `bgp 1` (route tags RD/RT), `bgp-evpn` (EVPN forwarding & SR-ISIS tunnel binding), and `sap` (the two local VLAN ports). Notice you never type an ESI name inside the VPLS: because `ESI-AGG1` is bound to `lag-10` and `ESI-CUSTB-COLO` is bound to `lag-2` (Step 5), adding `sap lag-10:201` and `sap lag-2:11` inside an EVPN-enabled VPLS automatically ties this service to both Ethernet Segments. *(Optional: run `admin show configuration /configure service vpls "CUST-A-SITE1"` on `sr1a` first to compare against Customer A.)*

- **`route-distinguisher` vs. `route-target`**: The **RD** (`65000:20101` on `sr1a`, `65000:20102` on `sr1b`) stamps each router's BGP routes uniquely so they don't overwrite each other, while the matching **RT** (`target:65000:201` / `:202`) acts as the group badge that pulls both headends into the same VPLS.
- **`bgp 1`, `evi 201`, `mpls 1` & `ecmp 2`**: `1` is the SR OS instance ID; **EVI** (EVPN Instance ID) identifies the service across BGP-EVPN; `ecmp 2` allows up to 2 equal-cost remote paths (carried into Lab 4).
- **`ingress-replication-bum-label true` & `auto-bind-tunnel`**: Activates ESI Split-Horizon MPLS labels so replicated broadcasts never loop back onto `lag-10` or `lag-2`. Setting `resolution filter` + `resolution-filter sr-isis true` tells SR OS to send EVPN detours only over the pre-built SR-ISIS MPLS tunnel to `sr1b` (Node-SID `16102`) rather than any other tunnel type.
- **`stp admin-state disable`**: Turns off Spanning Tree since EVPN DF election and split-horizon handle loop prevention natively.

---

### 1. Apply Customer 20 & VPLS 201/202 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) and commit `customer "20"`, `CUST-B-SITE1` (`201`, RD `65000:20101`), and `CUST-B-SITE2` (`202`, RD `65000:20201`):

```text
configure private
service customer "20" customer-id 20
service customer "20" description "Customer B"
service vpls "CUST-B-SITE1" customer "20"
service vpls "CUST-B-SITE1" service-id 201
service vpls "CUST-B-SITE1" description "Cust-B Site 1 Active/Active EVPN-MPLS (ESI-AGG1:201 <-> ESI-CUSTB-COLO:11)"
service vpls "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20101"
service vpls "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service vpls "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service vpls "CUST-B-SITE1" bgp-evpn evi 201
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE1" sap lag-10:201 description "Access agg1 LACP LAG VLAN 201 (ESI-AGG1 -> ixr-b1 -> ce-b1)"
service vpls "CUST-B-SITE1" sap lag-10:201 admin-state enable
service vpls "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo LACP LAG VLAN 11 (ESI-CUSTB-COLO -> custB-colo:bond0.11)"
service vpls "CUST-B-SITE1" sap lag-2:11 admin-state enable
service vpls "CUST-B-SITE1" stp admin-state disable
service vpls "CUST-B-SITE1" admin-state enable
service vpls "CUST-B-SITE2" customer "20"
service vpls "CUST-B-SITE2" service-id 202
service vpls "CUST-B-SITE2" description "Cust-B Site 2 Active/Active EVPN-MPLS (ESI-AGG1:202 <-> ESI-CUSTB-COLO:12)"
service vpls "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20201"
service vpls "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service vpls "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service vpls "CUST-B-SITE2" bgp-evpn evi 202
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE2" sap lag-10:202 description "Access agg1 LACP LAG VLAN 202 (ESI-AGG1 -> ixr-b2 -> ce-b2)"
service vpls "CUST-B-SITE2" sap lag-10:202 admin-state enable
service vpls "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo LACP LAG VLAN 12 (ESI-CUSTB-COLO -> custB-colo:bond0.12)"
service vpls "CUST-B-SITE2" sap lag-2:12 admin-state enable
service vpls "CUST-B-SITE2" stp admin-state disable
service vpls "CUST-B-SITE2" admin-state enable
commit
exit all
```

---

### 2. Verify VPLS 201 & 202 on sr1a

Check all four VPLS services and their SAPs on [sr1a](node:sr1a):

```text
show service service-using
show service sap-using
```

> **Expected:** VPLS `101`, `102` (`CustomerId 10`) and `201`, `202` (`CustomerId 20`) — `Matching Services : 6` including the two `_tmnx_Internal*` rows — and all eight LAG SAPs (`lag-10:101/102/201/202`, `lag-1:11/12`, `lag-2:11/12`) are `Up/Up` on `sr1a`.

## 7. Configure Customer B EVPN-MPLS VPLS on sr1b

Now complete Active/Active multihoming by configuring matching `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`) on [sr1b](node:sr1b) using `sr1b`'s unique Route Distinguishers (`65000:20102` and `65000:20202`).

As soon as `sr1b` commits, `sr1a` and `sr1b` synchronize via iBGP EVPN:
- **EVPN Type-1 EAD routes** confirm both headends are active for `ESI-AGG1` and `ESI-CUSTB-COLO`.
- **DF election (`service-carving-mode auto`)** automatically assigns EVI `201` and EVI `202` so only **one** headend floods BUM frames down each dual-homed LAG.
- **EVPN Type-2 MAC routes** keep MAC tables synchronized across both headends — during normal operation both switch locally, and during an asymmetric failure the affected headend immediately forwards across SR-ISIS to its peer.

---

### 1. Apply Customer 20 & VPLS 201/202 on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin` — confirm prompt `A:admin@sr1b#`) and commit `customer "20"`, `CUST-B-SITE1` (`201`), and `CUST-B-SITE2` (`202`) *(only the two Route Distinguisher lines differ from `sr1a`: `65000:20102` and `65000:20202`)*:

```text
configure private
service customer "20" customer-id 20
service customer "20" description "Customer B"
service vpls "CUST-B-SITE1" customer "20"
service vpls "CUST-B-SITE1" service-id 201
service vpls "CUST-B-SITE1" description "Cust-B Site 1 Active/Active EVPN-MPLS (ESI-AGG1:201 <-> ESI-CUSTB-COLO:11)"
service vpls "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service vpls "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service vpls "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service vpls "CUST-B-SITE1" bgp-evpn evi 201
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE1" sap lag-10:201 description "Access agg1 LACP LAG VLAN 201 (ESI-AGG1 -> ixr-b1 -> ce-b1)"
service vpls "CUST-B-SITE1" sap lag-10:201 admin-state enable
service vpls "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo LACP LAG VLAN 11 (ESI-CUSTB-COLO -> custB-colo:bond0.11)"
service vpls "CUST-B-SITE1" sap lag-2:11 admin-state enable
service vpls "CUST-B-SITE1" stp admin-state disable
service vpls "CUST-B-SITE1" admin-state enable
service vpls "CUST-B-SITE2" customer "20"
service vpls "CUST-B-SITE2" service-id 202
service vpls "CUST-B-SITE2" description "Cust-B Site 2 Active/Active EVPN-MPLS (ESI-AGG1:202 <-> ESI-CUSTB-COLO:12)"
service vpls "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service vpls "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service vpls "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service vpls "CUST-B-SITE2" bgp-evpn evi 202
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE2" sap lag-10:202 description "Access agg1 LACP LAG VLAN 202 (ESI-AGG1 -> ixr-b2 -> ce-b2)"
service vpls "CUST-B-SITE2" sap lag-10:202 admin-state enable
service vpls "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo LACP LAG VLAN 12 (ESI-CUSTB-COLO -> custB-colo:bond0.12)"
service vpls "CUST-B-SITE2" sap lag-2:12 admin-state enable
service vpls "CUST-B-SITE2" stp admin-state disable
service vpls "CUST-B-SITE2" admin-state enable
commit
exit all
```

---

### 2. Verify EVPN Type-4, Type-1 & DF election on sr1b

Inspect services, EVPN Type-4 Ethernet Segment routes, EVPN Type-1 Auto-Discovery routes, and DF election for EVI `201` and EVI `202` on [sr1b](node:sr1b) *(we include `environment more false` first to disable pagination on `sr1b` so these multi-line outputs print cleanly without pausing)*:

```text
environment more false
show service service-using
show router bgp routes evpn eth-seg
show router bgp routes evpn auto-disc
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 201
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 202
```

**How to read the EVPN outputs (in plain English):**
- **`eth-seg` (Type-4 — Ethernet Segment):** *Used by routers sharing the same multi-chassis LAG to discover each other and coordinate DF election* (who sends broadcasts down the shared LAG). Confirm `sr1b` received all **3** ESIs from `sr1a` (`10.0.0.1`) — ending in `:10`, `:11`, and your new `:22`.
- **`auto-disc` (Type-1 — Auto-Discovery):** *Used by all EVPN routers to know which LAG member routers are up and can accept traffic* (and carries the Split-Horizon label that prevents broadcast loops). Prints **16** routes (`4 services × 2 ESIs × 2 Type-1 routes`: `Tag 0` carries the service MPLS label, and `MAX-ET` signals ESI-wide reachability). Confirm `u*>i` (used, valid, best) entries exist for `65000:20101` and `65000:20201` with ESI `...:22:00:00:22`.
- **`evi 201` / `evi 202` (DF carving):** *Used by the shared-LAG routers to pick one single router per service to flood broadcasts/ARPs down the LAG* (preventing duplicate frames). With `service-carving-mode auto`, EVPN splits broadcast duty cleanly by `EVI mod 2` — odd EVIs go to `sr1b` (`DF: yes` for EVI `201`) and even EVIs go to `sr1a` (`DF: no` on `sr1b` for EVI `202`), with both `10.0.0.1` and `10.0.0.2` under `DF Candidates`. *(If `Actv Timer Rem` is non-zero right after committing Step 7.1, wait ~3 seconds and re-run.)*

> **Expected:** All four VPLS services (`101`/`102` under `CustomerId 10`, `201`/`202` under `CustomerId 20`) are `Up/Up`, `eth-seg` shows all `3` ESIs (`:10`, `:11`, `:22`) from `10.0.0.1`, `auto-disc` shows `16` `u*>i` routes (`4 services × 2 ESIs × 2 Type-1 routes`) including `65000:20101`/`65000:20201` for `ESI-CUSTB-COLO`, and DF carving splits broadcast duty by `EVI mod 2` — printing `DF: yes` on `sr1b` for odd EVI `201` and `DF: no` for even EVI `202` (meaning `sr1a` is DF for EVI `202`), with both `10.0.0.1` and `10.0.0.2` under `DF Candidates`. *(If `Actv Timer Rem` is non-zero right after committing, wait ~3 seconds and re-run.)*
>
> **Quick fixes if something looks off:** Pasted on the wrong router? Run `discard` before `commit`, or `rollback 1` + `commit` after. `ESI-CUSTB-COLO` shows `Disabled`? Re-run `service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable` and `commit`. Only `1` port on `custB-colo` or `1` DF Candidate? Verify `system-id`, `administrative-key`, and the 10-byte ESI match identically on both `sr1a` and `sr1b`.

## 8. Verify Customer B end-to-end & test asymmetric failover

First check that Customer B can ping across its network (and cannot reach Customer A), and capture a quick "before" view of `sr1a`'s MAC table and BGP EVPN Type-2 MAC routes. Then shut down **just one cable** between `sr1a` and `custB-colo` to watch the backup router automatically keep traffic moving with `0%` loss.

| Phase | What happens | What you'll see in CLI | Traffic path & result |
| --- | --- | --- | --- |
| **1. Before — Healthy (2/2)** | Both cables into `custB-colo` are up | `sr1a`: `ESI-AGG1: Up`, `ESI-CUSTB-COLO: Up`, FDB points to local `sap:lag-2:11`<br>`custB-colo`: `bond0` has **2 of 2** ports | Straight up one router to `custB-colo`, then down to `ce-b2` (`0%` loss). Customer A stays blocked (`100%` loss). |
| **2. During — One cable shut** | Task 8.2 shuts only `sr1a 1/1/c4/1`; Task 8.3 tests live detour | `sr1a`: `ESI-CUSTB-COLO: Down`, **`ESI-AGG1: Up`**, FDB shifts to `eES: ...:22` (`Evpn`)<br>`custB-colo`: `bond0` has **1 of 2** (`eth2`) | `agg1` keeps sending traffic to `sr1a`, which **automatically detours sideways to `sr1b`** and up the surviving cable (`0%` loss). |
| **3. After — Restored (2/2)** | Task 8.4 turns `sr1a 1/1/c4/1` back on | `sr1a`: `ESI-CUSTB-COLO: Up`<br>`custB-colo`: `bond0` back to **2 of 2** | Normal straight-up forwarding resumes with no detour needed. |

---

### 1. Ping across Customer B & check "before" MACs

From [ce-b1](node:ce-b1), test Site 1 -> [custB-colo](node:custB-colo), Site 1 -> [ce-b2](node:ce-b2) via `custB-colo`, and confirm Customer B cannot reach Customer A:

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

Then on [sr1a](node:sr1a), capture the healthy "before" MAC table and BGP EVPN Type-2 MAC routes:

```text
show service id 201 fdb detail
show router bgp routes evpn mac
```

> **Expected:** Customer B pings succeed with `0% packet loss`, while the ping to Customer A (`10.10.11.1`) fails with `100% packet loss`. On `sr1a`, `show service id 201 fdb detail` shows `custB-colo`'s MAC on local `sap:lag-2:11`, and `show router bgp routes evpn mac` shows Type-2 MAC routes synced from `sr1b` (`10.0.0.2`, RD `65000:20102` / `:20202`) for whichever flows LACP-hashed onto `sr1b` (you may see `ce-b1`, `custB-colo`, or both — either way, both headends' MAC tables stay synced).

---

### 2. Shut one colo cable on sr1a (asymmetric failure)

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and shut **only** port `1/1/c4/1` (Customer B's colo link) while leaving `1/1/c2/1` (`agg1` LACP link) and `1/1/c1/1` (inter-headend EVPN-MPLS link) UP:

```text
configure private
port 1/1/c4/1 admin-state disable
commit
exit all
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show service system bgp-evpn ethernet-segment name "ESI-AGG1"
```

> **Expected:** `ESI-CUSTB-COLO` transitions to `Oper State: Down` on `sr1a` (and `sr1a` withdraws its Type-1/Type-4 routes), while `ESI-AGG1` stays `Oper State: Up` — creating a true asymmetric topology where `agg1` still hashes frames to `sr1a`.

---

### 3. Prove 0% loss & EVPN-MPLS hairpin during the outage

**Wait ~5–10 seconds** after shutting `1/1/c4/1` so Linux's fast LACP timer drops `eth1` cleanly (pinging mid-timeout can drop 1–2 packets). Then verify [custB-colo](node:custB-colo)'s `bond0` stayed up on `eth2` (1 active link to `sr1b`), ping from [ce-b1](node:ce-b1) to [ce-b2](node:ce-b2), and re-check `sr1a`'s FDB to visibly prove EVPN-MPLS hairpinning:

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

On [sr1a](node:sr1a), inspect VPLS `201`'s MAC table during the outage:

```text
show service id 201 fdb detail
```

> **Expected:** During the outage, `custB-colo` stays up with `Number of ports: 1` (`eth2` retains partner `00:00:00:00:00:22` while `eth1` drops to `00:00:00:00:00:00`), pings pass with `0% packet loss`, and in `show service id 201 fdb detail`, `custB-colo`'s MAC has shifted from local `sap:lag-2:11` (Task 8.1) to `eES: 01:00:00:00:00:00:22:00:00:22` (`eES` = *EVPN Ethernet Segment*, Type `Evpn`), proving `sr1a` now detours frames over MPLS (`16102`) to `sr1b`.

---

### 4. Restore port 1/1/c4/1 & confirm recovery

Re-enable port `1/1/c4/1` on [sr1a](node:sr1a) and confirm [custB-colo](node:custB-colo) returns to 2 of 2 active LACP ports:

```text
configure private
port 1/1/c4/1 admin-state enable
commit
exit all
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
```

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** `ESI-CUSTB-COLO` returns to `Up` / `allActive` on `sr1a` and `custB-colo` restores to `Number of ports: 2`.

---

### 5. Run the automated completion & failover checks

From a **host** terminal at the repository root (not inside a container shell), run the custom verification script included with this lab. Passing `--failover` runs all 61 completion checks *plus* the automated asymmetric failover & recovery test in one pass (omit `--failover` to skip the outage test):

```sh
./labs/lab03-headend-evpn-mh/scripts/verify.sh --failover
```

> **Expected:** Every check passes! Reference solution configs for [sr1a](node:sr1a) and [sr1b](node:sr1b) are saved in `solutions/` for comparison.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml --cleanup` from the repository root.
