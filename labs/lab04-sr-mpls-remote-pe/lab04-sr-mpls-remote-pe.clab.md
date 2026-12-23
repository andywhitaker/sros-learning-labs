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

In Lab 3 you built dual-homed Active/Active LACP multihoming (`lag-2` and `ESI-CUSTB-COLO`) on [sr1a](node:sr1a) and [sr1b](node:sr1b), while the remote IXR access PEs remained pure Layer 2 devices. In Lab 4, **both headend Ethernet Segments (`lag-1`/`ESI-CUSTA-COLO` and `lag-2`/`ESI-CUSTB-COLO`) start UP from the beginning** — zero repetition and zero backwards steps. Instead, we retire `agg1`'s Layer 2 LAG and extend **SR-MPLS + EVPN-VPWS** all the way out to every remote `7250 IXR-e2n`.

**Why `epipe` (EVPN-VPWS) here instead of Lab 3's `vpls`?** Lab 3 needed a 2-SAP `vpls` on `sr1a`/`sr1b` only because each headend bridged two local access LAGs (`lag-10` and `lag-2`). Once `agg1`'s LACP `lag1` is retired in favor of four transparent point-to-point underlay bridges (`mac-vrf-ixr-*`, `mtu 9212`), each remote IXR runs a routed `/31` IS-IS/SR-MPLS link to its headend and each headend holds just **one** local customer SAP (`lag-2:11`) paired 1-to-1 with `ixr-b1`. That lets us use lightweight point-to-point **RFC 8214 EVPN-VPWS (`epipe`)** with zero MAC learning or flooding (multipoint `vpls` returns in Lab 5 when branches switch directly without a hub).

### Plain-English primer: Underlay, Overlay, EVPN-VPWS & ECMP Aliasing

Think of this network in two simple halves: an **Underlay** (the MPLS shipping tunnel / street address that delivers packets between routers) and an **Overlay** (the BGP phonebook / apartment label that tells the destination router which customer circuit a frame belongs to).

- **SR-ISIS & SRGB (the "shipping tunnel" / street address — LDP-free MPLS)**: Instead of running a separate MPLS label protocol like LDP, IS-IS assigns every router a permanent **Node-SID** index from a shared label block starting at **`16000`** (**SRGB `16000–23999`**): `sr1a` (`101` -> **`16101`**), `sr1b` (`102` -> **`16102`**), `ixr-a1` (`111` -> **`16111`**), `ixr-a2` (`112` -> **`16112`**), `ixr-b1` (`121` -> **`16121`**), and `ixr-b2` (`122` -> **`16122`**). Every router automatically installs shortest-path **`isis (0)`** MPLS tunnels to every other router.
- **iBGP Route Reflection (the "phonebook hub")**: Standard iBGP requires every router to peer with every other router (a full mesh). Making [sr1a](node:sr1a) (`10.0.0.1`) and [sr1b](node:sr1b) (`10.0.0.2`) **Route Reflectors (RRs)** means each remote IXR only configures **2** redundant BGP sessions to `sr1a` and `sr1b` — no full mesh needed as you add sites.
- **RFC 8214 EVPN-VPWS (the "apartment label" / virtual wire)**: Replaces manual hop-by-hop VLAN stitching. Each end declares its own `local-attachment-circuit` tag and the far end's `remote-attachment-circuit` tag inside a matching `route-target` (e.g., `ixr-b1` uses local `201` <-> remote `11`; `sr1a`/`sr1b` use local `11` <-> remote `201` under `target:65000:201`). BGP automatically signals the inner EVPN service label and brings up the virtual wire over SR-MPLS.
- **EVPN Type-1 EAD (`AD-per-EVI` & `AD-per-ES`), `ecmp 2` Aliasing & BGP Mass-Withdrawal**: Because both `sr1a` and `sr1b` share `ESI-CUSTB-COLO`, each advertises two flavors of **Type-1 Auto-Discovery (EAD)** routes:
  - **EAD-per-EVI (`eth-tag 11`)**: *"Here is my inner EVPN service label for Epipe 201 on this bundle."*
  - **EAD-per-ES (`MAX-ET`)**: *"My cable into this customer bundle is healthy overall."*
  - **`ecmp 2` Aliasing**: Seeing both routes from **both** `sr1a` and `sr1b` lets `ixr-b1` and `ixr-b2` load-balance flows across **both** headends at once (wrapping frames in `16101` for `sr1a` or `16102` for `sr1b`).
  - **BGP Mass-Withdrawal Failover**: If `sr1a`'s colo cable fails, `sr1a` withdraws its single **EAD-per-ES (`MAX-ET`)** route — instantly shifting every service on that ESI 100% onto `sr1b` (transiting `sr1a` via Node-SID `16102`) with **0% packet loss**.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: Underlay IS-IS/SR-ISIS and iBGP EVPN RRs on [sr1a](node:sr1a) & [sr1b](node:sr1b), **both `lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO`** (`CORE-EVPN` protected), [agg1](node:agg1) (`mtu 9212`, `mac-vrf-ixr-*`), all FRR routers, and **all of Customer A** ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), and Epipes `101`/`102` with `ecmp 2` aliasing).

- **Your hands-on task**: On [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) (where base ports and `/31` interfaces are ready), build IS-IS/SR-ISIS (`SID 121`/`122`), iBGP EVPN (`ibgp-rr`), and EVPN-VPWS Epipes `201`/`202` with `ecmp 2` aliasing; on [sr1a](node:sr1a) and [sr1b](node:sr1b), add Epipes `201`/`202` reusing the already-up `lag-2`; then verify ECMP aliasing and live PE failover.

## 2. Trace SR-MPLS, EVPN-VPWS & ECMP aliasing

Follow how a loopback ping moves from [ce-a1](node:ce-a1) (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and onward to [ce-a2](node:ce-a2) (`10.10.12.1`):

1. [ce-a1](node:ce-a1) **(customer branch router)** sends an **untagged** Ethernet frame out `eth1` (`10.10.1.2/30`) toward its default gateway `10.10.1.1` (which lives on the customer's colo router, [custA-colo](node:custA-colo):`bond0.11`).

2. [ixr-a1](node:ixr-a1) **(provider router on customer's premises)** ingresses the frame on `sap 1/1/c2/1` inside `epipe "CUST-A-SITE1"` (`service-id 101`, `evi 101`). Because both [sr1a](node:sr1a) and [sr1b](node:sr1b) advertised EVPN **Type-1 EAD/ES** and **EAD/EVI** routes for `ESI-CUSTA-COLO` (`eth-tag 11`), [ixr-a1](node:ixr-a1) pushes a **2-label MPLS stack** and hashes over the **provider access circuit** across BOTH SR-ISIS tunnels (`ecmp 2`):
   - **Path A (`sr1a`)**: Outer SR Node-SID `16101` (*street address: `sr1a`*) + Inner EVPN-VPWS service label from `sr1a` (*apartment: Epipe 101*)
   - **Path B (`sr1b`)**: Outer SR Node-SID `16102` (*street address: `sr1b`*) + Inner EVPN-VPWS service label from `sr1b` (*apartment: Epipe 101*)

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

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across [custA-colo](node:custA-colo) to [ce-a2](node:ce-a2) (`10.10.12.1`) *(Linux `ping` flags: `-c 3` = 3 packets, `-W 2` = 2s timeout, `-I 10.10.11.1` = source from loopback instead of `eth1`)*:

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, proving Customer A's end-to-end SR-MPLS + EVPN-VPWS service is working out of the box.

---

### 2. Inspect working remote PE blueprint on ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to inspect IS-IS L2, SR-ISIS Prefix-SIDs, `isis (0)` tunnels, iBGP EVPN RR sessions, and Epipe `101` ECMP aliasing.

**Why we run `environment more false` first:** By default, SR OS pauses long outputs with `Press any key to continue` (pagination), which interrupts multi-line copy-pastes. Running `environment more false` turns paging off for this SSH session only.

```text
environment more false
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
```

**What to look for:**
- **`show router isis prefix-sids`:** SR OS displays the short **SID index** (`101`, `102`, `111`, `112`) rather than the final MPLS label — SR OS automatically adds the shared SRGB base (`16000`) to produce labels **`16101`**, **`16102`**, **`16111`**, and **`16112`**.
- **`show router tunnel-table protocol isis`:** Confirm 3 remote `isis (0)` MPLS tunnels (`10.0.0.1/32`, `10.0.0.2/32`, `10.0.0.12/32`) were installed automatically with no LDP.
- **`show router bgp summary family evpn`:** Skip the block of zero-counter stats at the top and check the **`BGP EVPN Summary`** table at the bottom — confirm both Route Reflectors (`10.0.0.1` and `10.0.0.2`) show live `Recv/Actv/Sent` route counts rather than `Connect`/`Active`.
- **`show service id 101 evpn-mpls esi ...`:** Confirm **both** `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`) appear as `Up` over `isis:` tunnels — that is live `ecmp 2` aliasing!

> **Expected:** IS-IS L2 is `Up` toward `sr1a`, reference Prefix-SIDs (`101`/`102`/`111`/`112` -> `16101`–`16112`) and remote `isis (0)` tunnels are installed, both RR sessions (`10.0.0.1` and `10.0.0.2`) are Established, and Epipe `101` lists BOTH `10.0.0.1` and `10.0.0.2` as `Up` over `isis:` tunnels.

---

### 3. Inspect headend ESIs & RRs on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to confirm BOTH `lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO` (carried forward from Lab 3) are already `Up` alongside `CORE-EVPN` and EVPN Type-4 ES routes *(we include `environment more false` first to disable paging for this SSH session; SR OS note: you configure `lag "lag-2"`, while operational `show` commands take just the number: `show lag 2`)*:

```text
environment more false
show lag 1
show lag 2
show service oper-group "CORE-EVPN"
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

> **Expected:** Both `lag-1` and `lag-2` are `Up/Up`, `CORE-EVPN` is `up`, `ESI-CUSTB-COLO` is `Oper State: Up` / `allActive`, and Customer A's Type-4 ES route (`01:00:00:00:00:01:00:00:01:00`) is exchanged with `sr1b` (`10.0.0.2`). *(SR OS originates `ESI-CUSTB-COLO`'s Type-4 ES route once at least one EVPN service SAP — Epipes `201`/`202` in Section 7 — is bound to `lag-2`.)*

---

### 4. Inspect underlay transport bridges on agg1

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) to confirm all four underlay `mac-vrf-ixr-*` instances and `mtu 9212` ports are operational:

```text
show network-instance summary
info from state interface ethernet-1/* mtu
```

> **Expected:** `mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, and `mac-vrf-ixr-b2` are `enable / up` (ignore the built-in `mgmt` `ip-vrf` row), and `ethernet-1/1` through `ethernet-1/6` all show `mtu 9212`.

## 4. Confirm Customer B baseline state

Lab 3's dual-homed headend (`lag-2` and `ESI-CUSTB-COLO`) is already live — only the remote PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) and Customer B's EVPN-VPWS Epipes (`201`, `202`) remain to be built.

> [!NOTE]
> **Customer routers run as Linux containers:** To keep lab CPU and RAM usage low, the customer CE and colo routers (`ce-*`, `cust*-colo`) run as lightweight **FRR Linux containers** rather than full router VMs. That is why you inspect them with standard Linux commands (`ping`, `/proc/net/bonding/bond0` = Linux's live LACP status file, like `show lag` on a router) instead of a vendor router CLI.

---

### 1. Confirm custB-colo 802.3ad LACP bond0 is already UP

Check the top 24 summary lines (`head -n 24`) of Linux's LACP bonding file on [custB-colo](node:custB-colo):

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:22` (`Partner Key: 200`) — proving zero backwards step from Lab 3.

---

### 2. Confirm Customer B ping currently fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

> **Expected:** `100% packet loss` because `ixr-b1`/`ixr-b2` do not yet run SR-MPLS, iBGP EVPN, or Epipes `201`/`202`.

---

### 3. Inspect base ports & /31 interfaces on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm base ports (`1/1/c1/1` `mtu 9000`, `1/1/c2/1` access) and interfaces (`system` `10.0.0.21/32`, `to-sr1a` `10.0.201.1/31`) are pre-configured while IS-IS, BGP, and Epipes are empty *(we include `environment more false` first so the ~95-line `show port` output won't pause and cut off the next three commands)*:

```text
environment more false
show port 1/1/c1/1
show router interface
show router route-table
show service service-using
```

**What to look for:**
- **`show port 1/1/c1/1`:** In the top summary block, confirm `Oper State : up`, `Configured Mode : network`, and `MTU : 9000` (ready for MPLS transport; ignore the lower transceiver and counter lines).
- **`show router interface`:** Confirm `system` (`10.0.0.21/32`) and `to-sr1a` (`10.0.201.1/31`) are both `Up / Up`.
- **`show router route-table`:** Confirm only the two local routes (`10.0.0.21/32` and `10.0.201.0/31`) appear — zero IS-IS or remote loopback routes yet.
- **`show service service-using`:** Confirm no Customer B Epipes (`201`/`202`) exist yet — on `ixr-b1` this prints `No Matching Entries` (on SR-1 headends, ignore any built-in `_tmnx_Internal*` rows).

> **Expected:** `system` and `to-sr1a` are `Up/Up`, `show router route-table` shows only the two local routes (IS-IS is not configured yet), and no Customer B services exist yet.

---

### 4. Optional: run baseline verification from host

From a **host** terminal at the repository root (not inside a container shell or router SSH session), you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming headend ESIs and Customer A are healthy while `ixr-b1`/`ixr-b2` and Customer B Epipes are cleanly unconfigured.

## 5. Build SR-MPLS underlay (IS-IS L2 & SR-ISIS) on ixr-b1 & ixr-b2

Configure the shared SRGB (`16000–23999`), IS-IS Level-2 (`area 49.0001`, `wide-metrics-only true`), and Segment Routing Node-SIDs (`121` -> MPLS label `16121` on [ixr-b1](node:ixr-b1), `122` -> label `16122` on [ixr-b2](node:ixr-b2)).

Each router's underlay block has three simple parts:
1. **MPLS label block (`mpls-labels`)**: Reserves the exact same SRGB (`16000–23999`) used by `sr1a`, `sr1b`, `ixr-a1`, and `ixr-a2` (in SR OS, labels `0–31` are reserved and static labels begin at `32`, so `static-label-range 15968` aligns the SRGB cleanly at `32 + 15968 = 16000`).
2. **IS-IS Level-2 + Segment Routing engine (`isis 0`)**: Enables `area-address [49.0001]`, `wide-metrics-only`, and `segment-routing` (`prefix-sid-range global` picks Node-SIDs from the shared `16000–23999` range) so IS-IS advertises MPLS Node-SIDs without LDP.
3. **Interfaces**: Marks `system` passive with this router's Node-SID index (`121` or `122`), and adds the uplink (`to-sr1a` or `to-sr1b`) as `point-to-point` with `metric 100`.

*(Optional: Run `admin show configuration /configure router "Base" isis` on `ixr-a1` first to compare against Customer A's live reference — `admin show configuration` by itself displays the full configuration, while adding `/configure router "Base" isis` scopes the output to just that section of the tree.)*

---

### 1. Configure SRGB, IS-IS L2 & SR-ISIS on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin` — confirm your prompt says `A:admin@ixr-b1#`) and enable SR-MPLS over IS-IS:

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

> **Expected:** `ixr-b1` forms an IS-IS L2 adjacency with `sr1a` over VLAN `201` (`10.0.201.0/31`) and advertises `10.0.0.21/32` with Node-SID index `121` (MPLS label `16121`).

---

### 2. Configure SRGB, IS-IS L2 & SR-ISIS on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin` — confirm your prompt says `A:admin@ixr-b2#`) and repeat for Site 2 *(only 2 values change from `ixr-b1`: Node-SID `index 122` and uplink interface `"to-sr1b"`)*:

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

> **Expected:** `ixr-b2` forms an IS-IS L2 adjacency with `sr1b` over VLAN `202` (`10.0.202.0/31`) and advertises `10.0.0.22/32` with Node-SID index `122` (MPLS label `16122`).

---

### 3. Verify end-to-end SR-ISIS Node-SIDs & tunnels

On [ixr-b1](node:ixr-b1) (and optionally [ixr-b2](node:ixr-b2)), inspect IS-IS adjacency, Prefix-SIDs, and installed `isis (0)` SR-MPLS tunnels:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

> **Expected:** `to-sr1a` is `L2 Up`, all 6 Node-SID indexes (`101`, `102`, `111`, `112`, `121`, `122` -> MPLS labels `16101`–`16122` using SRGB base `16000`) appear in `prefix-sids`, and `tunnel-table` shows all 5 remote `isis (0)` loopback tunnels (`10.0.0.1/32`, `.2`, `.11`, `.12`, `.22`) plus a metric-`0` local neighbor interface entry (`10.0.201.0/32`).

## 6. Establish iBGP EVPN Route Reflection on ixr-b1 & ixr-b2

With `/32` `system` IPs reachable over IS-IS, bring up the **iBGP EVPN** control plane (`AS 65000`, `family evpn true`) from both remote PEs to both Route Reflectors ([sr1a](node:sr1a) `10.0.0.1` and [sr1b](node:sr1b) `10.0.0.2`).

Each router's BGP block has three parts:
1. **Global failover-speed knobs**: `rapid-withdrawal` and `rapid-update evpn` flush EVPN changes immediately instead of waiting for batching timers.
2. **Peer group (`group "ibgp-rr"`)**: Defines `peer-as 65000`, `type internal`, this router's loopback `local-address`, fast `keepalive 5` / `hold-time 15`, and `family evpn true`.
3. **Two Route Reflector neighbors**: Points to `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`), which already configure `cluster-id` in their `ibgp-clients` group — in BGP, RR clients need zero special RR knobs, just plain `type internal` iBGP peering to both RRs.

*(Optional: Run `admin show configuration /configure router "Base" bgp` on `ixr-a1` first to compare against Customer A's live reference.)*

---

### 1. Configure iBGP EVPN peering on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin` — confirm prompt `A:admin@ixr-b1#`) and create `group "ibgp-rr"` (`local-address 10.0.0.21`) peering with both RRs:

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

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin` — confirm prompt `A:admin@ixr-b2#`) and apply the matching `ibgp-rr` group *(only 1 line changes from `ixr-b1`: `local-address 10.0.0.22`)*:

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

Check `show router bgp summary family evpn` on [ixr-b1](node:ixr-b1) and [sr1a](node:sr1a) *(skip the zero-counter stats at the top and check the **`BGP EVPN Summary`** table at the bottom)*:

```text
show router bgp summary family evpn
```

> **Expected:** `ixr-b1` (and `ixr-b2`) show 2 Established peers (`10.0.0.1` and `10.0.0.2` — seeing `0/0/0` route counts is normal until we create Epipes `201`/`202` in Section 7); `sr1a` (and `sr1b`) now show all 5 Established peers (`sr1b`/`sr1a` plus all 4 remote IXRs).

## 7. Provision EVPN-VPWS Epipes (201 & 202) with ECMP Aliasing

Now build Customer B's two RFC 8214 EVPN-VPWS services (`CUST-B-SITE1` `201` and `CUST-B-SITE2` `202`). Each Epipe has three simple parts:
1. **`bgp 1`**: Sets a unique per-router **Route Distinguisher (RD)** (so the RRs keep both `sr1a` and `sr1b` paths distinct) and matching **Route Targets (RT)** (`target:65000:201` / `:202`) controlling which PEs import each other's routes into this wire.
2. **`bgp-evpn`**: Sets `evi` (the shared EVPN service number), reciprocal `local-attachment-circuit` / `remote-attachment-circuit` `eth-tag`s (the quoted names `"colo-b1"`/`"site-b1"` are just local labels — the **`eth-tag` numbers** `11 <-> 201` and `12 <-> 202` are what BGP actually checks to wire both ends together), `ecmp 2` (use both headends at once), and the 2-line `auto-bind-tunnel` (`resolution filter` + `sr-isis true`) restricting this wire to SR-ISIS MPLS tunnels.
3. **Local `sap`**: Attaches the local customer port — `lag-2:11` / `lag-2:12` on [sr1a](node:sr1a) & [sr1b](node:sr1b) (reusing the already-up `ESI-CUSTB-COLO` LAG from Lab 3), and untagged `1/1/c2/1` on [ixr-b1](node:ixr-b1) & [ixr-b2](node:ixr-b2).

*(Optional: Run `admin show configuration /configure service epipe "CUST-A-SITE1"` on `sr1a` or `ixr-a1` first to compare against Customer A's live reference.)*

---

### 1. Configure Epipes 201 & 202 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) and create `CUST-B-SITE1` (`201`, RD `65000:20101`) and `CUST-B-SITE2` (`202`, RD `65000:20201`):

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

SSH into [sr1b](node:sr1b) (`admin` / `admin` — confirm prompt `A:admin@sr1b#`) and apply the matching services *(only 2 lines change from `sr1a`: the unique Route Distinguishers `65000:20102` and `65000:20202`)*:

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

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin` — confirm prompt `A:admin@ixr-b1#`) and create `CUST-B-SITE1` (`service-id 201`, local `eth-tag 201` <-> remote `eth-tag 11`, `ecmp 2`):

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

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin` — confirm prompt `A:admin@ixr-b2#`) and create `CUST-B-SITE2` (`service-id 202`, RD `65000:20222`, local `eth-tag 202` <-> remote `eth-tag 12`, `ecmp 2`):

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
>
> **Quick fixes if something looks off:** Pasted on the wrong router? Run `discard` before `commit`, or `rollback 1` + `commit` after. Missing IS-IS adjacency? Check `to-sr1a` (`ixr-b1`) vs `to-sr1b` (`ixr-b2`) and SRGB `16000–23999`. BGP stuck in `Active`? Verify `local-address` (`10.0.0.21` vs `10.0.0.22`). Only 1 headend in `evpn-mpls esi`? Check that `sr1a` and `sr1b` use unique RDs (`:20101` vs `:20102`), `ecmp 2` is enabled, and `local`/`remote-attachment-circuit` tags are swapped reciprocally (`11 <-> 201`, `12 <-> 202`).

## 8. Verify ECMP aliasing, traffic & live PE failover

First confirm Customer B passes traffic (while staying isolated from Customer A) and capture a healthy "before" snapshot of `ixr-b1`'s dual-PE ECMP aliasing. Then shut down `sr1a`'s Customer B colo port (`1/1/c4/1`) to watch BGP mass-withdrawal shift traffic 100% onto `sr1b` with `0%` packet loss.

| Phase | What happens | What you'll see in CLI | Traffic path & result |
| --- | --- | --- | --- |
| **1. Before — Healthy (2/2 ECMP)** | Both headend cables into `custB-colo` are up | `ixr-b1`: `evpn-mpls esi` shows **both** `10.0.0.1` & `10.0.0.2` (`isis: Up`)<br>`custB-colo`: `bond0` has **2 of 2** ports | `ixr-b1` load-balances across `sr1a` (`16101`) and `sr1b` (`16102`) (`0%` loss). Customer A stays blocked (`100%` loss). |
| **2. During — `sr1a` colo port shut** | Task 8.2 shuts `sr1a 1/1/c4/1`; Task 8.3 tests live failover | `sr1a`: `ESI-CUSTB-COLO: Down`<br>`ixr-b1`: **only** `10.0.0.2` (`isis: Up`)<br>`custB-colo`: `bond0` has **1 of 2** (`eth2`) | `sr1a` withdraws Type-1 EAD; `ixr-b1` shifts 100% to `sr1b` (transiting `sr1a` via Node-SID `16102`) at **`0%` loss**. |
| **3. After — Restored (2/2 ECMP)** | Task 8.4 turns `sr1a 1/1/c4/1` back on | `sr1a`: `ESI-CUSTB-COLO: Up`<br>`ixr-b1`: **both** `10.0.0.1` & `10.0.0.2` (`isis: Up`)<br>`custB-colo`: `bond0` back to **2 of 2** | Dual-PE ECMP aliasing automatically resumes across both headends. |

---

### 1. Ping across Customer B & capture "before" ECMP aliasing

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

Then on [ixr-b1](node:ixr-b1) (and optionally repeat with `202` on [ixr-b2](node:ixr-b2)), capture the healthy "before" EVPN-VPWS state and Type-1 EAD routes *(we include `environment more false` first so paging stays off if this is a fresh SSH session)*:

```text
environment more false
show service id 201 base
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
show router bgp routes evpn auto-disc
```

> **Expected:** Both Customer B pings succeed with `0% packet loss`, while the ping to Customer A (`10.10.11.1`) fails with `100% packet loss`. On `ixr-b1`, `epipe 201` is `Admin Up / Oper Up`, `evpn-mpls esi` shows BOTH `10.0.0.1` (`sr1a`) and `10.0.0.2` (`sr1b`) as `Up` over `isis:` SR-MPLS tunnels, and `auto-disc` shows Type-1 EAD/ES (`MAX-ET`) and EAD/EVI (`Tag 11`) routes from BOTH headends.

---

### 2. Trigger live headend failover on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and shut Customer B's colo port `1/1/c4/1`, then confirm `ESI-CUSTB-COLO` drops to `Down`:

```text
configure private
port 1/1/c4/1 admin-state disable
commit
exit all
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
```

> **Expected:** `ESI-CUSTB-COLO` transitions to `Oper State: Down` on `sr1a`, triggering an immediate BGP EVPN Type-1 EAD mass-withdrawal to the remote IXRs.

---

### 3. Wait for convergence, test 0% loss & inspect live withdrawal

**Wait ~5–10 seconds** after shutting `1/1/c4/1` so Linux's fast LACP timer drops `eth1` cleanly (pinging mid-timeout can drop 1–2 packets). Then verify all three sides of failover while the port is still down:

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

On [ixr-b1](node:ixr-b1), re-check `evpn-mpls esi`:

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `custB-colo` `bond0` stays `up` with `Number of ports: 1` (`eth2` keeps partner `00:00:00:00:00:22` while `eth1` drops to `00:00:00:00:00:00`), `ce-b1` -> `ce-b2` passes with `0% packet loss`, and `ixr-b1` lists **ONLY** `10.0.0.2` (`sr1b`, over `isis:`) as `Up` — transiting `sr1a` as an SR-MPLS LSR via Node-SID `16102`!

---

### 4. Restore sr1a port 1/1/c4/1 & verify ECMP recovery

Re-enable `1/1/c4/1` on [sr1a](node:sr1a):

```text
configure private
port 1/1/c4/1 admin-state enable
commit
exit all
```

**Wait ~3–5 seconds** for LACP to re-sync, then confirm `ESI-CUSTB-COLO` returns `Up` on [sr1a](node:sr1a), `bond0` returns to `2` active ports on [custB-colo](node:custB-colo), and dual-PE ECMP aliasing returns on [ixr-b1](node:ixr-b1):

```text
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
```

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
```

> **Expected:** `ESI-CUSTB-COLO` returns `Oper State: Up`, `custB-colo` `bond0` recovers `Number of ports: 2`, and `ixr-b1` restores BOTH `10.0.0.1` and `10.0.0.2` over `isis:` (`Number of entries: 2`).

---

### 5. Run the automated completion & failover checks

From a **host** terminal at the repository root (not inside a container shell), run the custom verification script included with this lab. Passing `--failover` runs all 68 completion checks *plus* all 9 automated headend failover & recovery checks (77 total) in one pass (protected by an `EXIT` trap so ports are always restored; omit `--failover` if you want to skip the outage test):

```sh
./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --failover
```

> **Expected:** All verification and failover checks pass with `Failed: 0`. Complete reference configs for [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --cleanup` from the repository root.
