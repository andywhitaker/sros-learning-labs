---
title: "Lab 3 — SR-MPLS Underlay & Basic EVPN-VPWS (RFC 8214)"
duration: 40m
---

This lab introduces a full **Segment Routing MPLS (SR-MPLS)** underlay and **RFC 8214 EVPN-VPWS** overlay across six Nokia SR OS routers — two Nokia 7750 SR-1 headend PEs & iBGP Route Reflectors ([sr1a](node:sr1a), [sr1b](node:sr1b)) and four remote Nokia 7250 IXR-e2n access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)).

Instead of terminating every virtual wire on one chassis via static VLANs (as in Labs 1–2), each remote access PE now participates directly in **IS-IS Level-2**, **SR-ISIS**, and **iBGP EVPN** to signal point-to-point Layer 2 wires dynamically across the SR-MPLS fabric. Both colocated customer hubs ([custA-colo](node:custA-colo) on [sr1a](node:sr1a) and [custB-colo](node:custB-colo) on [sr1b](node:sr1b)) stay **single-homed** over standard 802.1Q trunks — keeping this lab focused cleanly on SR-MPLS and EVPN-VPWS before Lab 4 adds dual-homed LACP ESI multihoming.

> **Launching & stopping this lab:** Click the **▶ Play (Deploy)** button on the VS Code Containerlab TopoViewer toolbar to deploy the topology (see [`../../getting-started.html`](../../getting-started.html)), or run `sudo containerlab deploy -t lab03-sr-mpls-evpn-vpws.clab.yml` from `labs/lab03-sr-mpls-evpn-vpws` (inspect management IPs with `sudo containerlab inspect -t lab03-sr-mpls-evpn-vpws.clab.yml`). When finished, click **■ Stop / Destroy (with cleanup)** in TopoViewer or run `sudo containerlab destroy -t lab03-sr-mpls-evpn-vpws.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([ce-a1](node:ce-a1), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)) can be run directly from this guide.

---

## 1. Lab scope & overview

The aggregation switch ([agg1](node:agg1)) no longer carries customer VLANs. Instead, it acts as a pure Layer 2 transport mux (`mtu 9212`) with four point-to-point MAC-VRFs (`mac-vrf-ixr-a1` through `mac-vrf-ixr-b2`) that carry each remote IXR's `/31` IP/MPLS underlay link onto a dedicated dot1q VLAN (`101`, `102`, `201`, `202`) up to [sr1a](node:sr1a) or [sr1b](node:sr1b).

All six SP routers run **IS-IS Level-2** (`49.0001`) with **SR-ISIS** (SRGB `16000–23999`), installing MPLS transport tunnels automatically with zero LDP. [sr1a](node:sr1a) and [sr1b](node:sr1b) serve as redundant **iBGP EVPN Route Reflectors** (AS `65000`), reflecting **EVPN Type-1 Auto-Discovery (AD) per-EVI** routes between the remote access PEs and headend PEs.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: All of Customer A ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [sr1a](node:sr1a) underlay/RR + Epipes `101` & `102`, [custA-colo](node:custA-colo)), the entire L2 transport mux [agg1](node:agg1), all Customer B FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), [sr1b](node:sr1b)'s IS-IS/SR-ISIS underlay + iBGP RR + colo port `1/1/c3/1`, and the base ports & router interfaces on [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2).

- **Your hands-on task**: Bring Customer B onto the SR-MPLS + EVPN-VPWS fabric — configure SRGB (`mpls-labels`), IS-IS + SR-ISIS, iBGP EVPN (`ibgp-rr`), and RFC 8214 EVPN-VPWS Epipes (`201` and `202`) on [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2), then add the headend EVPN-VPWS Epipes (`201` and `202`) on [sr1b](node:sr1b).

## 2. Trace the SR-MPLS & EVPN-VPWS packet flow

Because [ixr-b1](node:ixr-b1) attaches to [sr1a](node:sr1a) while [custB-colo](node:custB-colo) terminates on [sr1b](node:sr1b), a ping from [ce-b1](node:ce-b1) (`10.20.11.1`) to [ce-b2](node:ce-b2) (`10.20.12.1`) via [custB-colo](node:custB-colo) exercises **multi-hop SR-MPLS label switching** across the core:

1. [ce-b1](node:ce-b1) sends an **untagged** Ethernet frame out `eth1` (`10.20.1.2/30`) toward its default gateway `10.20.1.1`.

2. [ixr-b1](node:ixr-b1) receives the frame on `sap 1/1/c2/1` in EVPN-VPWS `epipe "CUST-B-SITE1"` (EVI `201`). It pushes a **two-label MPLS stack**: inner **EVPN-VPWS service label** (learned via BGP Type-1 AD from `sr1b` for `eth-tag 11`) and outer **SR-MPLS Node-SID `16102`** (`sr1b`), and forwards out `1/1/c1/1` (`10.255.3.1/31`).

3. [agg1](node:agg1) switches the MPLS-labeled frame purely at Layer 2 across `mac-vrf-ixr-b1` (`e1-5.0 -> e1-1.201`, `mtu 9212`) onto underlay VLAN `201` toward [sr1a](node:sr1a).

4. [sr1a](node:sr1a) receives the frame on underlay interface `to-ixr-b1` (`1/1/c2/1:201`). It does **not** hold Epipe `201` — it acts as a pure **SR-MPLS LSR**, inspecting outer label `16102`, popping/forwarding it over the intra-headend core link (`1/1/c1/1`, `10.255.0.0/31`) to [sr1b](node:sr1b).

5. [sr1b](node:sr1b) pops the inner EVPN-VPWS service label to identify `epipe "CUST-B-SITE1"` (`201`), **pushes 802.1Q VLAN 11**, and delivers the frame out single-homed colo SAP `1/1/c3/1:11` to [custB-colo](node:custB-colo).

6. [custB-colo](node:custB-colo) routes the packet at Layer 3 from `eth1.11` out `eth1.12` tagged **VLAN 12**. [sr1b](node:sr1b) matches `sap 1/1/c3/1:12` in Epipe `202`, strips VLAN `12`, pushes the EVPN-VPWS label + **SR Node-SID `16122`** (`ixr-b2`), and sends it via [agg1](node:agg1) (VLAN `202`) to [ixr-b2](node:ixr-b2) and untagged to [ce-b2](node:ce-b2).

Customer A runs the exact mirror image with [custA-colo](node:custA-colo) on [sr1a](node:sr1a), where [ixr-a2](node:ixr-a2) transits [sr1b](node:sr1b) -> [sr1a](node:sr1a) using **SR Node-SID `16101`**.

---

### Underlay, SID & EVPN-VPWS cheat sheet

| Customer | Remote CE | CE Transit / Loopback | Access PE (System IP / SID) | Underlay VLAN & `/31` | Epipe / EVI / Eth-Tags | Headend PE (SID) & Colo SAP | Status |
|---|---|---|---|---|---|---|---|
| **Cust-A** | [ce-a1](node:ce-a1) | `10.10.1.2/30` · `10.10.11.1/32` | [ixr-a1](node:ixr-a1) (`10.0.0.11` / `16111`) | V`101` · `10.255.1.0/31` (-> `sr1a`) | `101` (`101 <-> 11`) | [sr1a](node:sr1a) (`16101`) · `c3/1:11` | Reference |
| **Cust-A** | [ce-a2](node:ce-a2) | `10.10.2.2/30` · `10.10.12.1/32` | [ixr-a2](node:ixr-a2) (`10.0.0.12` / `16112`) | V`102` · `10.255.2.0/31` (-> `sr1b`) | `102` (`102 <-> 12`) | [sr1a](node:sr1a) (`16101`) · `c3/1:12` | Reference |
| **Cust-B** | [ce-b1](node:ce-b1) | `10.20.1.2/30` · `10.20.11.1/32` | [ixr-b1](node:ixr-b1) (`10.0.0.21` / `16121`) | V`201` · `10.255.3.0/31` (-> `sr1a`) | `201` (`201 <-> 11`) | [sr1b](node:sr1b) (`16102`) · `c3/1:11` | **You build** |
| **Cust-B** | [ce-b2](node:ce-b2) | `10.20.2.2/30` · `10.20.12.1/32` | [ixr-b2](node:ixr-b2) (`10.0.0.22` / `16122`) | V`202` · `10.255.4.0/31` (-> `sr1b`) | `202` (`202 <-> 12`) | [sr1b](node:sr1b) (`16102`) · `c3/1:12` | **You build** |

## 3. Verify Customer A as a working reference

Before configuring Customer B, verify Customer A end-to-end and inspect the live SR-MPLS and EVPN-VPWS reference configuration on [agg1](node:agg1), [ixr-a1](node:ixr-a1), and [sr1a](node:sr1a).

---

### 1. Ping across Customer A

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and hub-and-spoke across to [ce-a2](node:ce-a2) (`10.10.12.1`):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, proving single-hop (`ixr-a1 -> sr1a`) and multi-hop (`sr1a -> sr1b -> ixr-a2`) SR-MPLS EVPN-VPWS forwarding are live.

---

### 2. Inspect agg1 L2 transport mux

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) and confirm all four underlay `mac-vrf-ixr-*` instances and `mtu 9212` ports are operational:

```text
show network-instance summary
info from state interface ethernet-1/* mtu
```

> **Expected:** All four `mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, and `mac-vrf-ixr-b2` instances are `up`, and `ethernet-1/1` through `ethernet-1/6` all report `mtu 9212`.

---

### 3. Inspect reference access PE ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to see the complete remote PE template — SRGB `16000–23999`, IS-IS L2 + SR-ISIS Node-SID `111`, iBGP EVPN `ibgp-rr`, and EVPN-VPWS `epipe "CUST-A-SITE1"`:

```text
admin show configuration
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 101 evpn-mpls
```

> **Expected:** 1 IS-IS L2 adjacency (`to-sr1a`), 4 Prefix-SIDs (`10.0.0.1`, `.2`, `.11`, `.12`), 3 remote `isis (0)` tunnels, 2 Established iBGP EVPN peers (`10.0.0.1` & `10.0.0.2`), and Epipe `101` bound to `10.0.0.1` over an `isis:` tunnel.

---

### 4. Inspect reference headend PE & RR sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to inspect the iBGP EVPN Route Reflector sessions, EVPN Type-1 AD routes, and Customer A Epipes `101` and `102`:

```text
show router bgp summary family evpn
show router bgp routes evpn auto-disc
show service service-using
show service sap-using
```

> **Expected:** 3 Established iBGP EVPN sessions (`sr1b`, `ixr-a1`, `ixr-a2`), EVPN Type-1 AD routes for EVIs `101` and `102`, and Epipes `101` (`1/1/c3/1:11`) & `102` (`1/1/c3/1:12`) `Up/Up`.

## 4. Confirm Customer B is currently unconfigured

Customer B's FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)) and base SP interfaces are already up, so traffic will come alive once you configure IS-IS/SR-ISIS, iBGP EVPN, and EVPN-VPWS.

---

### 1. Check custB-colo single-homed trunk

Verify [custB-colo](node:custB-colo) already has `eth1.11` (`10.20.1.1/30`), `eth1.12` (`10.20.2.1/30`), and loopback `10.20.10.1/32` with no LACP bond:

```sh exec=custB-colo
ip -br addr show
```

> **Expected:** `lo`, `eth1.11`, and `eth1.12` are up with the Customer B IP addresses above.

---

### 2. Confirm Customer B ping fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 10.20.1.1
```

> **Expected:** `100% packet loss` — [ixr-b1](node:ixr-b1) has no SR-MPLS underlay, iBGP EVPN, or Epipe `201` yet.

---

### 3. Inspect baseline ixr-b1 and sr1b

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) to confirm base ports (`1/1/c1/1` network `mtu 9000`, `1/1/c2/1` access) and interfaces (`system` `10.0.0.21/32`, `to-sr1a` `10.255.3.1/31`) are ready while IS-IS, BGP, and Epipes are unconfigured:

```text
admin show configuration
show router interface
show router isis adjacency
show service service-using
```

Then SSH into [sr1b](node:sr1b) (`admin` / `admin`) and confirm its underlay/RR and colo trunk port `1/1/c3/1` are up with no Customer B Epipes yet:

```text
show port 1/1/c3/1
show router isis adjacency
show service service-using
```

> **Expected:** [ixr-b1](node:ixr-b1) shows `system` and `to-sr1a` UP with zero IS-IS adjacencies and no services; [sr1b](node:sr1b) shows `1/1/c3/1` up (`access`/`802.1q`), 2 IS-IS adjacencies (`sr1a`, `ixr-a2`), and `No Matching Entries` in `show service service-using`.

---

### 4. Optional: run baseline check from host

From a host terminal in `labs/lab03-sr-mpls-evpn-vpws`, verify the clean baseline starting state:

```sh
./scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A is healthy and Customer B is clean.

## 5. Configure SR-MPLS & EVPN-VPWS on ixr-b1

Open an SSH session to [ixr-b1](node:ixr-b1) (`admin` / `admin`). You will bring [ixr-b1](node:ixr-b1) onto the SR-MPLS fabric in three clean layers:

1. **Underlay SRGB + IS-IS L2 + SR-ISIS** (Node-SID index `121` -> MPLS label `16121`). Notice `static-label-range 15968` frees label block `16000–23999` for the SRGB.

2. **Overlay Control Plane** (`group "ibgp-rr"` peering to both Route Reflectors `10.0.0.1` and `10.0.0.2` with `family evpn true`).

3. **Customer B Site 1 EVPN-VPWS** (`epipe "CUST-B-SITE1"`, `service-id 201`, `evi 201`, local `eth-tag 201` <-> remote `eth-tag 11`, auto-bound to `sr-isis`).

---

### 1. Configure SRGB, IS-IS Level-2 & SR-ISIS

Paste into [ixr-b1](node:ixr-b1):

```text
configure global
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

Verify the IS-IS adjacency, Prefix-SIDs, and SR-ISIS tunnel table on [ixr-b1](node:ixr-b1):

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

> **Expected:** `to-sr1a` reaches `L2 Up`, `10.0.0.21/32` advertises Node-SID index `121` (label `16121`), and `show router tunnel-table protocol isis` installs `isis (0)` tunnels to `10.0.0.1` (`sr1a`), `10.0.0.2` (`sr1b`), `10.0.0.11`, and `10.0.0.12`.

---

### 2. Configure iBGP EVPN to both Route Reflectors

Paste into [ixr-b1](node:ixr-b1):

```text
configure global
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
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

Verify both iBGP EVPN sessions on [ixr-b1](node:ixr-b1):

```text
show router bgp summary family evpn
```

> **Expected:** Both `10.0.0.1` ([sr1a](node:sr1a)) and `10.0.0.2` ([sr1b](node:sr1b)) transition to `Established` (showing `0/0/0` or received/active/sent counters under `PktRcvd` / `State|Rcv/Act/Sent`).

---

### 3. Configure EVPN-VPWS Epipe 201

Paste into [ixr-b1](node:ixr-b1):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ixr-b1 <-> sr1b via sr1a)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20121"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c2/1 description "Cust-B Site 1 CE untagged access (ce-b1:eth1)"
service epipe "CUST-B-SITE1" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
commit
exit all
```

Check Epipe `201` on [ixr-b1](node:ixr-b1):

```text
show service id 201 base
show service sap-using
```

> **Expected:** `epipe "CUST-B-SITE1"` (ID `201`) and `sap 1/1/c2/1` are `Up/Up` — waiting for [sr1b](node:sr1b) to advertise remote `eth-tag 11` in Step 7.

## 6. Configure SR-MPLS & EVPN-VPWS on ixr-b2

Open an SSH session to [ixr-b2](node:ixr-b2) (`admin` / `admin`) and repeat the same three layers for Customer B Site 2 — using interface `to-sr1b`, Node-SID index `122` (`16122`), `local-address 10.0.0.22`, and `epipe "CUST-B-SITE2"` (`service-id 202`, `evi 202`, local `202` <-> remote `12`).

---

### 1. Configure SRGB, IS-IS Level-2 & SR-ISIS

Paste into [ixr-b2](node:ixr-b2):

```text
configure global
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

Verify the full 6-router SR-MPLS fabric from [ixr-b2](node:ixr-b2):

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

> **Expected:** `to-sr1b` is `L2 Up`, all **6 Prefix-SIDs** (`10.0.0.1`, `.2`, `.11`, `.12`, `.21`, `.22` -> `16101`..`16122`) appear in `prefix-sids`, and all **5 remote `isis (0)` tunnels** are installed.

---

### 2. Configure iBGP EVPN to both Route Reflectors

Paste into [ixr-b2](node:ixr-b2):

```text
configure global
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
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

Verify on [ixr-b2](node:ixr-b2):

```text
show router bgp summary family evpn
```

> **Expected:** Both `10.0.0.1` ([sr1a](node:sr1a)) and `10.0.0.2` ([sr1b](node:sr1b)) are `Established`.

---

### 3. Configure EVPN-VPWS Epipe 202

Paste into [ixr-b2](node:ixr-b2):

```text
configure global
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ixr-b2 <-> sr1b)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20222"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c2/1 description "Cust-B Site 2 CE untagged access (ce-b2:eth1)"
service epipe "CUST-B-SITE2" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

Verify on [ixr-b2](node:ixr-b2):

```text
show service id 202 base
show service sap-using
```

> **Expected:** `epipe "CUST-B-SITE2"` (ID `202`) and `sap 1/1/c2/1` are `Up/Up`.

## 7. Configure Customer B EVPN-VPWS Epipes on sr1b

Open an SSH session to [sr1b](node:sr1b) (`admin` / `admin`). Underlay IS-IS/SR-ISIS, iBGP RR, and single-homed colo trunk port `1/1/c3/1` (`dot1q` to [custB-colo](node:custB-colo)) are already up.

Add both headend EVPN-VPWS Epipes with reciprocal local/remote Ethernet-Tag IDs:

- **`CUST-B-SITE1` (`201`, EVI `201`)**: local `eth-tag 11` <-> remote `eth-tag 201` ([ixr-b1](node:ixr-b1)), `sap 1/1/c3/1:11`.

- **`CUST-B-SITE2` (`202`, EVI `202`)**: local `eth-tag 12` <-> remote `eth-tag 202` ([ixr-b2](node:ixr-b2)), `sap 1/1/c3/1:12`.

---

### 1. Apply Customer B Epipes on sr1b

Paste into [sr1b](node:sr1b):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (sr1b <-> ixr-b1 via sr1a)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 description "Cust-B Colo VLAN 11 (custB-colo:eth1.11 -> ixr-b1)"
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (sr1b <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 description "Cust-B Colo VLAN 12 (custB-colo:eth1.12 -> ixr-b2)"
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

---

### 2. Verify EVPN-VPWS signaling and SR-ISIS bindings

Check service status, EVPN-MPLS destinations, and BGP EVPN Type-1 AD routes on [sr1b](node:sr1b):

```text
show service service-using
show service sap-using
show service id 201 evpn-mpls
show service id 202 evpn-mpls
show router bgp routes evpn auto-disc
```

Also inspect the remote side on [ixr-b1](node:ixr-b1) (`admin` / `admin`) to confirm Epipe `201` resolved [sr1b](node:sr1b) (`10.0.0.2`) across [sr1a](node:sr1a) via SR-ISIS:

```text
show service id 201 evpn-mpls
```

> **Expected:** On [sr1b](node:sr1b), Epipes `201` and `202` are `Up/Up` with EVPN-MPLS bindings to `10.0.0.21` (`ixr-b1`) and `10.0.0.22` (`ixr-b2`) over `isis:` tunnels. On [ixr-b1](node:ixr-b1), Epipe `201` shows destination `10.0.0.2` (`sr1b`) over an `isis:` tunnel.

## 8. Verify Customer B end-to-end

Verify hub-and-spoke reachability across multi-hop SR-MPLS, symmetric return paths, strict tenant isolation, and the automated grading suite.

---

### 1. Ping from ce-b1 to custB-colo and ce-b2

Test reachability from [ce-b1](node:ce-b1) (`10.20.11.1`) across `ixr-b1 -> sr1a (LSR SID 16102) -> sr1b -> custB-colo` (`10.20.10.1`) and onward to [ce-b2](node:ce-b2) (`10.20.12.1`):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`.

---

### 2. Test the reverse path from ce-b2

Ping from [ce-b2](node:ce-b2) back to [ce-b1](node:ce-b1):

```sh exec=ce-b2
ping -c 3 -W 2 -I 10.20.12.1 10.20.11.1
```

> **Expected:** `0% packet loss`, confirming symmetric hub-and-spoke L3 routing over both EVPN-VPWS wires.

---

### 3. Confirm strict tenant isolation

Verify Customer B cannot reach Customer A:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

> **Expected:** `100% packet loss` — Customer A and Customer B remain strictly isolated in separate EVPN-VPWS instances (`EVI 101/102` vs. `EVI 201/202`).

---

### 4. Run the automated completion check

From a host terminal in `labs/lab03-sr-mpls-evpn-vpws`, run the full verification suite:

```sh
./scripts/verify.sh
```

> **Expected:** All verification checks pass across all 13 nodes (IS-IS L2, SR-ISIS Prefix-SIDs & tunnels, iBGP EVPN RR sessions, EVPN-VPWS services, Customer A & Customer B pings, and tenant isolation). Complete reference configs for [sr1b](node:sr1b), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab TopoViewer toolbar, or run `sudo containerlab destroy -t lab03-sr-mpls-evpn-vpws.clab.yml --cleanup` from `labs/lab03-sr-mpls-evpn-vpws`.
