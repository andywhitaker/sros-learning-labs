---
title: "Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs"
duration: 40m
---

In the last lab (Lab 5), we built pure Layer 2 multipoint **EVPN-MPLS E-LAN (`VPLS-100` / `VPLS-200`)** so every site shared one flat `/24` broadcast domain with no service-provider Layer 3 routing yet. In this lab, Customer B's Layer 2 `VPLS-200` carries over pre-built, and we add **Layer 3 Integrated Routing and Bridging (EVPN-IRB)** and isolated **multi-tenant Customer VPRNs (`VPRN-100` & `VPRN-200`)** on the redundant headend PEs ([sr1a](node:sr1a) and [sr1b](node:sr1b)) so hosts route through a distributed Anycast default gateway while all four remote access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) remain simple Layer 2 bridges. **Customer A**'s full L3 stack (`VPLS-100` + `VPRN-100`) runs as a live reference while you enable `routed-vpls`, a distributed Anycast IRB gateway (`10.20.0.1/24`), `EvL[I]` ARP sync, and MP-BGP `vpn-ipv4` routing for **Customer B**.

> **Launching & stopping this lab:** Click **▶ Deploy** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --reconfigure` from the repository root (inspect with `containerlab inspect -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml`). When finished, click **■ Destroy (cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the underlay & Customer A `VPRN-100` reference**: Verify iBGP `evpn` + `vpn-ipv4` sessions, Customer A's working Anycast IRB (`10.10.0.1/24`), and Customer B's pre-staged Layer 2 `VPLS-200` carried over from Lab 5. *(Steps 2–4)*
- **Enable `routed-vpls` & build `VPRN-200` on [sr1a](node:sr1a) and [sr1b](node:sr1b)**: Bridge Layer 2 `VPLS-200` into Layer 3 `VPRN-200` with RD/RT (`target:65000:200`), distributed Anycast IRB (`10.20.0.1/24`, MAC `00:00:5e:00:02:01`) with `evpn-local-es` ARP sync, VPRN loopbacks, and site routes. *(Steps 5–6)*
- **Verify `EvL[I]` ARP sync & MP-BGP `vpn-ipv4` isolation**: Confirm synchronized dual-homed ARP entries, end-to-end Layer 3 routing across Customer B, and zero route leakage with Customer A. *(Step 7)*
- **Test live Anycast IRB failover**: Fail [sr1a](node:sr1a) and confirm Customer B keeps routing seamlessly through [sr1b](node:sr1b) with zero host re-ARP. *(Step 8)*

Every customer router now carries only a single default route (`0.0.0.0/0`) pointing to its tenant's Anycast IRB gateway (`10.10.0.1` for Customer A, `10.20.0.1` for Customer B). Remote access PEs never need L3 VRFs — they simply switch frames destined to the Anycast IRB MAC across EVPN-MPLS to the closest Headend PE.

### Key concepts in this lab

- **What `routed-vpls` + IRB actually does**: In Lab 5, `VPLS-200` was a pure Layer 2 virtual switch. Enabling `routed-vpls` and binding an **IRB (Integrated Routing and Bridging)** interface inside `VPRN-200` connects that Layer 2 EVPN switch directly to a Layer 3 customer router internally inside SR OS—just like a virtual SVI/RVI on a Layer 3 switch.
- **Distributed Anycast Gateway (`anycast-mac`)**: Both [sr1a](node:sr1a) and [sr1b](node:sr1b) share the **exact same gateway IP (`10.20.0.1/24`)** AND the **exact same virtual MAC (`00:00:5e:00:02:01`)**. Remote access PEs automatically forward to whichever headend is closest by IGP metric, and if [sr1a](node:sr1a) fails, [sr1b](node:sr1b) already owns the identical IP and MAC—so customer hosts keep routing without ever needing to re-ARP.
- **`EvL[I]` ARP/ND synchronization**: Because [custB-colo](node:custB-colo) connects Active/Active to both [sr1a](node:sr1a) and [sr1b](node:sr1b) via LACP `bond0` (from Lab 3), an ARP reply may land on [sr1a](node:sr1a) while the next packet hashes to [sr1b](node:sr1b). Enabling `evpn-local-es` ARP sync (`EvL[I]` in `show router 200 arp`) shares ARP entries between both PEs over **EVPN Type-2 MAC+IP routes**, so [sr1b](node:sr1b) already knows the host's MAC immediately.
- **VPRN & MP-BGP `vpn-ipv4` (RD vs. RT in plain English)**: A **VPRN** gives each customer an isolated Layer 3 routing table (VRF). When PEs advertise routes in MP-BGP `vpn-ipv4`:
  - **Route Distinguisher (RD)** (`65000:20011` on `sr1a`, `65000:20012` on `sr1b`) makes overlapping customer prefixes unique inside BGP so two tenants using the same private IPs never collide.
  - **Route Target (RT)** (`target:65000:100` vs. `target:65000:200`) controls which customer VRFs import/export which routes—keeping Customer A and Customer B strictly isolated.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: The full IS-IS + SR-ISIS underlay (`16011`–`16042`), iBGP `evpn` + `vpn-ipv4` Route Reflection, [agg1](node:agg1), all six FRR customer routers, L2 EVPN-MPLS `VPLS-100`/`VPLS-200` on all four IXR-e2n access PEs, dual-homed LACP ESIs (`ESI-CUSTA-COLO` & `ESI-CUSTB-COLO`), Customer A's complete `VPLS-100` (`routed-vpls`) + `VPRN-100` on [sr1a](node:sr1a) & [sr1b](node:sr1b), and Customer B's Layer 2 `VPLS-200` (without `routed-vpls`).

- **Your hands-on task**: On [sr1a](node:sr1a) and [sr1b](node:sr1b), enable `routed-vpls` on `VPLS-200` and build `VPRN-200` (RD/RT, `bgp-ipvpn mpls`, distributed Anycast IRB `10.20.0.1/24` with MAC `00:00:5e:00:02:01`, `EvL[I]` ARP sync, per-PE VPRN loopbacks `10.20.254.1/32` & `10.20.254.2/32`, and Customer B site loopback routes), then verify L3 routing, strict VRF isolation, and live Anycast IRB PE failover.

## 2. Trace the EVPN-IRB packet walk & VPRN map

Follow how a routed ping from [ce-b1](node:ce-b1) (`10.20.11.1`) reaches [sr1b](node:sr1b)'s `VPRN-200` loopback (`10.20.254.2`) across L2 EVPN-MPLS, Anycast IRB, and MP-BGP `vpn-ipv4`:

1. [ce-b1](node:ce-b1) **(customer branch router)** matches default route `0.0.0.0/0 -> 10.20.0.1` (the distributed Anycast IRB default gateway hosted on SP headend PEs [sr1a](node:sr1a) and [sr1b](node:sr1b)) and sends an untagged Ethernet frame with destination MAC `00:00:5e:00:02:01` (Anycast IRB MAC) out `eth1` into [ixr-b1](node:ixr-b1) `1/1/c2/1`.

2. [ixr-b1](node:ixr-b1) **(provider router on customer's premises, pure L2 `VPLS-200`)** looks up `00:00:5e:00:02:01` in its EVPN FDB. Both [sr1a](node:sr1a) and [sr1b](node:sr1b) advertised the Anycast IRB MAC via EVPN Type-2, and [ixr-b1](node:ixr-b1) selects [sr1a](node:sr1a) (closest IGP metric `100` vs `110`) and pushes `[SR Node-SID 16011 | EVPN-MPLS VPLS-200 label]` across the **provider access circuit** to [agg1](node:agg1).

3. [agg1](node:agg1) **(SP aggregation switch in the POP)** bridges the MPLS frame in `mac-vrf-ixr-b1` onto underlay VLAN `201` on `e1-1` toward [sr1a](node:sr1a) `1/1/c2/1:201`.

4. [sr1a](node:sr1a) **(SP headend PE in the POP)** pops the EVPN-MPLS label, sees destination MAC `00:00:5e:00:02:01` matches its local `routed-vpls` IRB interface `irb-custB`, strips the L2 header, and performs a Layer 3 FIB lookup inside `VPRN-200`.

5. `VPRN-200` matches `10.20.254.2/32`, learned from [sr1b](node:sr1b) **(redundant SP headend PE in the POP)** via **MP-BGP `vpn-ipv4`** (`target:65000:200`) and resolved over SR-ISIS. [sr1a](node:sr1a) pushes `[SR Node-SID 16012 | VPRN-200 VPN label]` and forwards across `1/1/c1/1` to [sr1b](node:sr1b).

6. [sr1b](node:sr1b) pops the VPN label, delivers the ICMP request to `lo-vprn200` (`10.20.254.2/32`), and routes the reply back to `10.20.11.1` via `VPRN-200` -> `irb-custB` -> `VPLS-200` -> [ixr-b1](node:ixr-b1) -> [ce-b1](node:ce-b1).

---

### VPRN & EVPN-IRB cheat sheet

| Tenant | VPLS / EVI | VPRN / RT | VPRN RDs (`sr1a` / `sr1b`) | Anycast IRB IP & MAC | VPRN Loopbacks (`sr1a` / `sr1b`) | Customer Sites & Loopbacks | Status |
|---|---|---|---|---|---|---|---|
| **Cust-A** | `VPLS-100` (`10100`, EVI `100`) | `VPRN-100` (`100`) · `target:65000:100` | `65000:10011` / `65000:10012` | `10.10.0.1/24` · `00:00:5e:00:01:01` | `10.10.254.1/32` / `10.10.254.2/32` | [custA-colo](node:custA-colo) `.0.10`/`.10.1`, [ce-a1](node:ce-a1) `.0.11`/`.11.1`, [ce-a2](node:ce-a2) `.0.12`/`.12.1` | Reference |
| **Cust-B** | `VPLS-200` (`10200`, EVI `200`) | `VPRN-200` (`200`) · `target:65000:200` | `65000:20011` / `65000:20012` | `10.20.0.1/24` · `00:00:5e:00:02:01` | `10.20.254.1/32` / `10.20.254.2/32` | [custB-colo](node:custB-colo) `.0.10`/`.10.1`, [ce-b1](node:ce-b1) `.0.11`/`.11.1`, [ce-b2](node:ce-b2) `.0.12`/`.12.1` | **You build** |

## 3. Verify underlay & Customer A VPRN-100 reference

Before building `VPRN-200`, verify the MPLS underlay, iBGP `evpn` + `vpn-ipv4` Route Reflection, and Customer A's working `VPRN-100` blueprint.

---

### 1. Inspect agg1 underlay MAC-VRFs

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) and confirm all four MPLS underlay bridges (`mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, `mac-vrf-ixr-b2`) are operational:

```text
show network-instance summary
```

> **Expected:** All four `mac-vrf-ixr-*` network instances report `oper-state: up`.

---

### 2. Inspect SR-ISIS, iBGP & VPRN-100 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to verify all six SR-ISIS Prefix-SIDs (`16011`–`16042`), five Established peers each for `evpn` and `vpn-ipv4`, both All-Active ESIs, and Customer A's working `VPRN-100`:

```text
show router isis prefix-sids
show router bgp summary family evpn
show router bgp summary family vpn-ipv4
show service system bgp-evpn ethernet-segment
show router 100 route-table
show router 100 arp
```

> **Expected:** `VPRN-100` shows local `10.10.254.1/32`, BGP VPN route `10.10.254.2/32` learned from `10.255.0.12` (`sr1b`), static routes for `.10.1`, `.11.1`, `.12.1`, and `EvL[I]` ARP sync for `10.10.0.10`.

---

### 3. Test Customer A Anycast IRB & VPRN-100 routing

From [ce-a1](node:ce-a1), ping Anycast IRB `10.10.0.1`, remote site loopbacks (`10.10.12.1`, `10.10.10.1`), and both Headend VPRN-100 loopbacks (`10.10.254.1` on [sr1a](node:sr1a) and `10.10.254.2` on [sr1b](node:sr1b)):

```sh exec=ce-a1
ping -c 3 -W 2 10.10.0.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.254.1 && ping -c 3 -W 2 -I 10.10.11.1 10.10.254.2
```

> **Expected:** Every ping succeeds with `0% packet loss`. Reaching `10.10.254.2` from `ce-a1` proves EVPN-MPLS -> `sr1a` Anycast IRB -> MP-BGP `vpn-ipv4` over SR-ISIS -> `sr1b`.

---

### 4. Inspect reference VPRN-100 configuration on sr1a

On [sr1a](node:sr1a), inspect the reference `VPLS-100` (`routed-vpls`) and `VPRN-100` configuration blocks you will mirror for Customer B:

```text
configure read-only
info service vpls "VPLS-100"
info service vprn "VPRN-100"
exit all
```

> **Expected:** `VPLS-100` contains `routed-vpls { }`, and `VPRN-100` binds `irb-custA` (`10.10.0.1/24`, `mac 00:00:5e:00:01:01`) to `vpls "VPLS-100"` with `evpn-local-es` ARP sync.

## 4. Confirm Customer B baseline (L2 up, L3 unconfigured)

Customer B's Layer 2 EVPN-MPLS E-LAN (`VPLS-200`) is already running across [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) from Lab 5, but `VPLS-200` has no `routed-vpls` and `VPRN-200` has not been created yet.

---

### 1. Confirm Customer B flat /24 Layer 2 switching works

Ping directly from [ce-b1](node:ce-b1) (`10.20.0.11`) to [ce-b2](node:ce-b2) (`10.20.0.12`) and [custB-colo](node:custB-colo) (`10.20.0.10`) on the flat `/24` L2 domain:

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.12 && ping -c 3 -W 2 10.20.0.10
```

> **Expected:** Both L2 pings succeed with `0% packet loss`, proving `VPLS-200` and `ESI-CUSTB-COLO` are already healthy.

---

### 2. Confirm Customer B Layer 3 IRB & loopbacks fail

Try pinging Anycast IRB `10.20.0.1` and [ce-b2](node:ce-b2)'s loopback `10.20.12.1` from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 10.20.0.1 || echo "Anycast IRB unreachable as expected"
```

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.20.12.1 || echo "VPRN-200 loopback routing down as expected"
```

> **Expected:** Both pings fail with `100% packet loss` because no `VPRN-200` or IRB gateway exists yet.

---

### 3. Inspect baseline services on sr1a

On [sr1a](node:sr1a), confirm `VPLS-200` is L2-only and `VPRN-200` is absent:

```text
show service service-using
configure read-only
info service vpls "VPLS-200"
exit all
```

> **Expected:** Services `10100`, `10200`, and `100` are `Up/Up`; `VPRN` `200` is absent and `VPLS-200` does not have `routed-vpls`.

---

### 4. Optional: run baseline verification from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab06-evpn-irb-vprn/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, verifying Customer A L3 works while Customer B is cleanly L2-only.

## 5. Enable routed-vpls & build VPRN-200 on sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`). You will mark `VPLS-200` as `routed-vpls`—connecting the Layer 2 EVPN virtual switch internally to a Layer 3 VPRN router (like a virtual SVI/RVI)—and build `VPRN-200` with:

1. **MP-BGP VPN-IPv4 (`bgp-ipvpn mpls`)**: Unique **Route Distinguisher** `65000:20011` (keeps `sr1a`'s BGP prefixes unique even if tenants overlap), tenant **Route Target** `target:65000:200` (controls which VRFs import/export Customer B routes, keeping Customer A isolated), and `auto-bind-tunnel` filtered to `sr-isis`.

2. **Distributed Anycast IRB (`irb-custB`)**: Shared gateway IP `10.20.0.1/24` and virtual Anycast MAC `00:00:5e:00:02:01`, bound to `vpls "VPLS-200"` with `evpn arp evpn-local-es` so `sr1a` and `sr1b` synchronize dual-homed LACP ARP entries (`EvL[I]`) via EVPN Type-2 MAC+IP routes.

3. **VPRN Loopback (`lo-vprn200`) & Static Site Routes**: Loopback `10.20.254.1/32` (exported via MP-BGP `vpn-ipv4` to [sr1b](node:sr1b)) and static routes for Customer B's three site loopbacks (`10.20.10.1/32`, `10.20.11.1/32`, `10.20.12.1/32`).

---

### 1. Apply VPLS-200 routed-vpls & VPRN-200 on sr1a

Paste the following MD-CLI block into [sr1a](node:sr1a):

```text
configure private
service vpls "VPLS-200" description "Customer B Routed EVPN-MPLS VPLS (VPRN-200 IRB)"
service vpls "VPLS-200" routed-vpls
top
service vprn "VPRN-200" customer "1"
service vprn "VPRN-200" service-id 200
service vprn "VPRN-200" description "Customer B L3 VPRN (Distributed Anycast IRB + MP-BGP VPN-IPv4)"
service vprn "VPRN-200" autonomous-system 65000
service vprn "VPRN-200" ecmp 4
service vprn "VPRN-200" bgp-ipvpn mpls route-distinguisher "65000:20011"
service vprn "VPRN-200" bgp-ipvpn mpls vrf-target community "target:65000:200"
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution filter
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution-filter sr-isis true
service vprn "VPRN-200" bgp-ipvpn mpls admin-state enable
service vprn "VPRN-200" interface "irb-custB" mac 00:00:5e:00:02:01
service vprn "VPRN-200" interface "irb-custB" ipv4 primary address 10.20.0.1 prefix-length 24
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp learn-dynamic false
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp advertise dynamic
top
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp evpn-local-es entry-type evpn-local-es
service vprn "VPRN-200" interface "irb-custB" admin-state enable
service vprn "VPRN-200" interface "lo-vprn200" description "sr1a VPRN-200 Loopback (advertised via MP-BGP vpn-ipv4)"
service vprn "VPRN-200" interface "lo-vprn200" loopback true
service vprn "VPRN-200" interface "lo-vprn200" ipv4 primary address 10.20.254.1 prefix-length 32
service vprn "VPRN-200" interface "lo-vprn200" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.10.1/32 route-type unicast next-hop "10.20.0.10" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.11.1/32 route-type unicast next-hop "10.20.0.11" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.12.1/32 route-type unicast next-hop "10.20.0.12" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

---

### 2. Verify VPRN-200 on sr1a

Check service status, interfaces, and route table on [sr1a](node:sr1a):

```text
show service id 200 base
show router 200 interface
show router 200 route-table
```

> **Expected:** `VPRN-200` is `Up/Up`, both `irb-custB` (`10.20.0.1/24`) and `lo-vprn200` (`10.20.254.1/32`) are `Up/Up`, and the route table shows `10.20.0.0/24`, `10.20.254.1/32`, and the three static `/32` site routes.

## 6. Enable routed-vpls & build VPRN-200 on sr1b

Now configure the redundant Headend PE [sr1b](node:sr1b) (`admin` / `admin`) so Customer B has active-active Anycast IRB redundancy, `EvL[I]` ARP sync, and MP-BGP `vpn-ipv4` route exchange with [sr1a](node:sr1a).

Notice what stays identical (`10.20.0.1/24` and `mac 00:00:5e:00:02:01` so hosts never need to re-ARP during a PE failover, plus `target:65000:200` so both PEs share Customer B's VPRN routes) versus what is unique per PE (`RD 65000:20012` so BGP tracks each PE's advertisements separately, and `lo-vprn200` `10.20.254.2/32`).

---

### 1. Apply VPLS-200 routed-vpls & VPRN-200 on sr1b

Paste the following MD-CLI block into [sr1b](node:sr1b):

```text
configure private
service vpls "VPLS-200" description "Customer B Routed EVPN-MPLS VPLS (VPRN-200 IRB)"
service vpls "VPLS-200" routed-vpls
top
service vprn "VPRN-200" customer "1"
service vprn "VPRN-200" service-id 200
service vprn "VPRN-200" description "Customer B L3 VPRN (Distributed Anycast IRB + MP-BGP VPN-IPv4)"
service vprn "VPRN-200" autonomous-system 65000
service vprn "VPRN-200" ecmp 4
service vprn "VPRN-200" bgp-ipvpn mpls route-distinguisher "65000:20012"
service vprn "VPRN-200" bgp-ipvpn mpls vrf-target community "target:65000:200"
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution filter
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution-filter sr-isis true
service vprn "VPRN-200" bgp-ipvpn mpls admin-state enable
service vprn "VPRN-200" interface "irb-custB" mac 00:00:5e:00:02:01
service vprn "VPRN-200" interface "irb-custB" ipv4 primary address 10.20.0.1 prefix-length 24
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp learn-dynamic false
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp advertise dynamic
top
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp evpn-local-es entry-type evpn-local-es
service vprn "VPRN-200" interface "irb-custB" admin-state enable
service vprn "VPRN-200" interface "lo-vprn200" description "sr1b VPRN-200 Loopback (advertised via MP-BGP vpn-ipv4)"
service vprn "VPRN-200" interface "lo-vprn200" loopback true
service vprn "VPRN-200" interface "lo-vprn200" ipv4 primary address 10.20.254.2 prefix-length 32
service vprn "VPRN-200" interface "lo-vprn200" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.10.1/32 route-type unicast next-hop "10.20.0.10" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.11.1/32 route-type unicast next-hop "10.20.0.11" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.12.1/32 route-type unicast next-hop "10.20.0.12" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

---

### 2. Verify MP-BGP VPN-IPv4 route exchange on sr1b

Inspect `VPRN-200` and the BGP `vpn-ipv4` table on [sr1b](node:sr1b):

```text
show service id 200 base
show router 200 route-table
show router bgp routes vpn-ipv4
```

> **Expected:** `VPRN-200` is `Up/Up` and `show router 200 route-table` displays `10.20.254.1/32` learned via `BGP VPN` over SR-ISIS from `10.255.0.11` ([sr1a](node:sr1a)).

## 7. Verify Customer B L3 routing, EvL[I] sync & isolation

Validate end-to-end Layer 3 routing across `VPRN-200`, `EvL[I]` ARP synchronization on `ESI-CUSTB-COLO`, and strict tenant isolation against `VPRN-100`.

---

### 1. Ping Anycast IRB, site loopbacks & VPRN loopbacks from ce-b1

Test from [ce-b1](node:ce-b1) to Anycast IRB `10.20.0.1`, [ce-b2](node:ce-b2) (`10.20.12.1`), [custB-colo](node:custB-colo) (`10.20.10.1`), and both Headend VPRN-200 loopbacks (`10.20.254.1` and `10.20.254.2`):

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2
```

> **Expected:** Every ping succeeds with `0% packet loss`.

---

### 2. Test from custB-colo & verify EvL[I] ARP sync

Send traffic from [custB-colo](node:custB-colo) across its dual-homed 802.3ad LACP `bond0` toward [ce-b1](node:ce-b1) and both Headend VPRN loopbacks:

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.254.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.254.2
```

Now inspect `show router 200 arp` on both [sr1a](node:sr1a) and [sr1b](node:sr1b). Because LACP can hash [custB-colo](node:custB-colo)'s ARP reply to one PE while the next packet hashes to the other, `EvL[I]` (EVPN Type-2 MAC+IP sync) ensures both headends already hold `10.20.0.10`'s MAC address:

```text
show router 200 arp
```

> **Expected:** `10.20.0.10` (`custB-colo`) appears in `VPRN-200`'s ARP table on BOTH [sr1a](node:sr1a) and [sr1b](node:sr1b) — dynamically learned (`Dyn[I]`) on the PE that received the ARP reply, and synchronized via `EvL[I]` EVPN local-ES synchronization on its peer.

---

### 3. Confirm strict VPRN-100 <-> VPRN-200 isolation

Verify Customer B cannot reach any Customer A site loopback or VPRN loopback:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1 || echo "VPRN-100 loopback isolated as expected"
```

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.254.1 || echo "VPRN-100 PE loopback isolated as expected"
```

> **Expected:** `100% packet loss` — separate Route Targets (`target:65000:100` vs `target:65000:200`) enforce strict L3 VRF isolation.

---

### 4. Run the automated completion check

From a host terminal at the repository root, run the custom verification script included with this lab:

```sh
./labs/lab06-evpn-irb-vprn/scripts/verify.sh
```

> **Expected:** All verification checks pass. Complete reference configs for [sr1a](node:sr1a) and [sr1b](node:sr1b) are saved in `solutions/`.

## 8. Test Anycast IRB PE failover & recovery

Because [sr1a](node:sr1a) and [sr1b](node:sr1b) share the **exact same Anycast IRB IP (`10.20.0.1/24`) and virtual MAC (`00:00:5e:00:02:01`)**, customer hosts never have to re-ARP or wait for gateway timers if [sr1a](node:sr1a) goes down—remote access PE [ixr-b1](node:ixr-b1) simply withdraws [sr1a](node:sr1a)'s EVPN Type-2 MAC route and forwards the same destination MAC straight to [sr1b](node:sr1b).

---

### 1. Simulate VPRN-200 failure on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and simulate a Customer B Headend PE outage by disabling `VPRN-200`, `VPLS-200`, and colo port `1/1/c4/1`:

```text
configure private
service vprn "VPRN-200" admin-state disable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state disable
service vpls "VPLS-200" admin-state disable
port 1/1/c4/1 admin-state disable
commit
exit all
```

> **Expected:** [sr1a](node:sr1a) immediately withdraws its EVPN Type-2 route for `00:00:5e:00:02:01`, its `ESI-CUSTB-COLO` LACP leg (`custB-colo` shifts cleanly to `sr1b`), and its MP-BGP `vpn-ipv4` route for `10.20.254.1/32`.

---

### 2. Verify EVPN FDB reconvergence on ixr-b1 & live pings

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and inspect `VPLS-200`'s FDB:

```text
show service id 10200 fdb detail
```

Now confirm [ce-b1](node:ce-b1) and [custB-colo](node:custB-colo) continue routing at `0% packet loss` through surviving Headend PE [sr1b](node:sr1b):

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2
```

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1
```

> **Expected:** On [ixr-b1](node:ixr-b1), `00:00:5e:00:02:01` now points to `10.255.0.12` ([sr1b](node:sr1b)), and all Customer B pings succeed with `0% packet loss`.

---

### 3. Restore VPRN-200 on sr1a & run automated failover check

Re-enable `port 1/1/c4/1`, `VPLS-200`, and `VPRN-200` on [sr1a](node:sr1a):

```text
configure private
port 1/1/c4/1 admin-state enable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

Confirm [ce-b1](node:ce-b1) reaches [sr1a](node:sr1a)'s VPRN loopback `10.20.254.1` again, or run the custom verification script included with this lab (`--failover`) from a host terminal at the repository root:

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.1
```

```sh
./labs/lab06-evpn-irb-vprn/scripts/verify.sh --failover
```

> **Expected:** `10.20.254.1` returns cleanly and all automated failover and recovery checks pass.

> **Cleaning up:** When finished, click **■ Destroy (cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --cleanup` from the repository root.
