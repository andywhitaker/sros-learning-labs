---
title: "Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs"
duration: 40m
---

In the last lab (Lab 5), we built pure Layer 2 multipoint **EVPN-MPLS E-LAN (`VPLS-100` / `VPLS-200`)** so every site shared one flat `/24` broadcast domain with no service-provider Layer 3 routing yet. In this lab, Customer B's Layer 2 `VPLS-200` carries over pre-built, and we add **Layer 3 Integrated Routing and Bridging (EVPN-IRB)** and isolated **multi-tenant Customer VPRNs (`VPRN-100` & `VPRN-200`)** — where **VPRN** (*Virtual Private Routed Network*) is Nokia SR OS's name for a Layer 3 **VRF** (an isolated routing table per tenant) — on the redundant headend PEs ([sr1a](node:sr1a) and [sr1b](node:sr1b)) so hosts route through a distributed Anycast default gateway while all four remote access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) remain simple Layer 2 bridges. **Customer A**'s full L3 stack (`VPLS-100` + `VPRN-100`) runs as a live reference while you enable `routed-vpls`, a distributed Anycast IRB gateway (`10.20.0.1/24`), `EvL[I]` ARP sync, and MP-BGP `vpn-ipv4` routing for **Customer B**.

> **Launching & stopping this lab:** Click **▶ Deploy** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --reconfigure` from the repository root (inspect with `containerlab inspect -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml`). When finished, click **■ Destroy (cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the underlay & Customer A `VPRN-100` reference**: Verify iBGP `evpn` + `vpn-ipv4` sessions, Customer A's working Anycast IRB (`10.10.0.1/24`), and Customer B's pre-staged Layer 2 `VPLS-200` carried over from Lab 5. *(Steps 2–4)*
- **Enable `routed-vpls` & build `VPRN-200` on [sr1a](node:sr1a) and [sr1b](node:sr1b)**: Bridge Layer 2 `VPLS-200` into Layer 3 `VPRN-200` with RD/RT (`target:65000:200`), distributed Anycast IRB (`10.20.0.1/24`, MAC `00:00:5e:00:02:01`) with `evpn-local-es` ARP sync, VPRN loopbacks, and site routes. *(Steps 5–6)*
- **Verify `EvL[I]` ARP sync & MP-BGP `vpn-ipv4` isolation**: Confirm synchronized dual-homed ARP entries, end-to-end Layer 3 routing across Customer B, and zero route leakage with Customer A. *(Step 7)*
- **Test live Anycast IRB failover**: Capture a healthy "before" snapshot, fail [sr1a](node:sr1a), confirm Customer B keeps routing seamlessly through [sr1b](node:sr1b) with zero host re-ARP, then restore and run automated verification. *(Step 8)*

Every customer router now carries only a single default route (`0.0.0.0/0`) pointing to its tenant's Anycast IRB gateway (`10.10.0.1` for Customer A, `10.20.0.1` for Customer B). Remote access PEs never need L3 VRFs — they simply switch frames destined to the Anycast IRB MAC across EVPN-MPLS to the closest Headend PE.

### Plain-English primer: how EVPN-IRB & multi-tenant VPRNs work

- **`routed-vpls` + IRB (Integrated Routing & Bridging)**: In Lab 5, `VPLS-200` was a pure Layer 2 virtual switch. Enabling `routed-vpls` and binding an **IRB** interface inside `VPRN-200` connects that Layer 2 `VPLS-200` switch directly into a Layer 3 `VPRN-200` routing table inside SR OS — just like a virtual SVI gateway on a Layer 3 switch — while all four remote IXR access PEs stay simple Layer 2 bridges.
- **Distributed Anycast IRB Gateway**: Both [sr1a](node:sr1a) and [sr1b](node:sr1b) share the **exact same gateway IP (`10.20.0.1/24`)** and the **exact same virtual MAC (`00:00:5e:00:02:01`)**. Remote access PEs automatically forward frames to whichever headend is closest by IS-IS metric, and if [sr1a](node:sr1a) fails, [sr1b](node:sr1b) already owns the identical IP and MAC — so customer hosts never need to re-ARP or wait for gateway timers.
- **`EvL[I]` (`evpn-local-es`) ARP sync**: Because [custB-colo](node:custB-colo) plugs two cables into [sr1a](node:sr1a) and [sr1b](node:sr1b) via 802.3ad LACP `bond0`, an ARP reply may land on one headend while the next packet hashes to the other. Enabling `evpn-local-es` syncs `custB-colo`'s ARP entry (`10.20.0.10`) between both headends over **EVPN Type-2 MAC+IP routes** (shown as `EvL[I]` in `show router 200 arp`), so failover or LACP hashing drops zero packets waiting for ARP.
- **MP-BGP `vpn-ipv4` (RD vs. RT for L3 VRF isolation)**: A **VPRN** gives each customer an isolated Layer 3 routing table (VRF). When headends advertise per-PE VPRN loopbacks (`10.20.254.1/32` on `sr1a`, `10.20.254.2/32` on `sr1b`) over SR-ISIS MPLS tunnels (`auto-bind-tunnel ... sr-isis true`):
  - **Route Distinguisher (RD)** (`65000:20011` on `sr1a`, `65000:20012` on `sr1b`) stamps each PE's routes uniquely inside BGP so routers or tenants using overlapping private IPs never overwrite each other.
  - **Route Target (RT)** (`target:65000:100` vs. `target:65000:200`) acts as the tenant badge controlling which VPRNs import which routes — keeping `VPRN-100` and `VPRN-200` strictly isolated.
- **Quick refresh — the two BGP families in play**:
  - **`evpn` (Type-2 MAC + IP)**: Carries Layer 2 MAC addresses (including Anycast IRB MAC `00:00:5e:00:02:01`) and dual-homed ARP sync (`EvL[I]` for `10.20.0.10`) inside `VPLS-200`.
  - **`vpn-ipv4`**: Carries Layer 3 VPRN IPv4 prefixes (like `10.20.254.1/32` and `10.20.254.2/32`) between `VPRN-200` tables over SR-ISIS MPLS Node-SID tunnels (`16011` = `sr1a`, `16012` = `sr1b`).

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: The full IS-IS + SR-ISIS underlay (`16011`–`16042`), iBGP `evpn` + `vpn-ipv4` Route Reflection, [agg1](node:agg1), all six FRR customer routers, L2 EVPN-MPLS `VPLS-100`/`VPLS-200` on all four IXR-e2n access PEs, dual-homed LACP ESIs (`ESI-CUSTA-COLO` & `ESI-CUSTB-COLO`, with `layer-3-neighbor-synchronization true`), Customer A's complete `VPLS-100` (`routed-vpls`) + `VPRN-100` on [sr1a](node:sr1a) & [sr1b](node:sr1b), and Customer B's Layer 2 `VPLS-200` (without `routed-vpls`).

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

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) and confirm all four MPLS underlay bridges (`mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, `mac-vrf-ixr-b2`) are operational (ignore the built-in `mgmt` `ip-vrf` row):

```text
show network-instance summary
```

> **Expected:** All four `mac-vrf-ixr-*` network instances report `enable / up`.

---

### 2. Test Customer A Anycast IRB & VPRN-100 routing

From [ce-a1](node:ce-a1), ping Anycast IRB `10.10.0.1`, remote site loopbacks (`10.10.12.1`, `10.10.10.1`), and both Headend VPRN-100 loopbacks (`10.10.254.1` on [sr1a](node:sr1a) and `10.10.254.2` on [sr1b](node:sr1b)). Running these pings first populates Customer A's IRB ARP table so you can inspect `EvL[I]` and `Evp[I]` entries on [sr1a](node:sr1a) next *(Linux `ping` flags: `-c 3` = 3 packets, `-W 2` = 2s timeout, `-I 10.10.11.1` = source from loopback instead of `eth1`)*:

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

### 3. Inspect SR-ISIS, iBGP & VPRN-100 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) to verify all six SR-ISIS Prefix-SIDs (`16011`–`16042`), five Established peers each for `evpn` and `vpn-ipv4`, both All-Active ESIs, and Customer A's working `VPRN-100` (now populated with ARP entries from the pings above).

**Why we run `environment more false` first:** By default, SR OS pauses long outputs with `Press any key to continue` (pagination), which breaks multi-line copy-pastes. Running `environment more false` turns pagination off for this SSH session only.

```text
environment more false
show router isis prefix-sids
show router bgp summary family evpn
show router bgp summary family vpn-ipv4
show service system bgp-evpn ethernet-segment
show router 100 route-table
show router 100 arp
```

**What to look for (SR OS basics):**
- **`show router isis prefix-sids`:** Shows SID indexes `11`, `12`, `31`, `32`, `41`, `42` — SR OS adds these to the SRGB base (`16000`), producing MPLS Node-SID labels `16011`–`16042`.
- **`show router bgp summary family evpn` & `vpn-ipv4`:** Skip the zero-counter stats block at the top and read the summary table at the bottom — all 5 peers (`10.255.0.12`, `.31`, `.32`, `.41`, `.42`) should show live `Recv/Actv/Sent` counts rather than `Connect`/`Active`.
- **`show router 100 route-table` & `show router 100 arp`:** Notice SR OS classic `show router <service-id>` commands use the numeric `service-id` (`100` for `VPRN-100`, `200` for `VPRN-200`) even though you configure services by name.
- **Reading SR OS IRB ARP flags (`[I]` = IRB interface):** `Oth[I]` = this PE's own Anycast IRB IP (`.0.1`); `Dyn[I]` = locally ARP'd host on this PE; `EvL[I]` = dual-homed host (`.0.10`) synced from the peer headend sharing the same ESI; `Evp[I]` = remote branch router (`.0.11`/`.0.12`) advertised over BGP EVPN by the remote IXRs' pre-configured `proxy-arp`.

> **Expected:** `VPRN-100` shows local `10.10.254.1/32`, BGP VPN route `10.10.254.2/32` learned from `10.255.0.12` (`sr1b`), static routes for `.10.1`, `.11.1`, `.12.1`, and `EvL[I]` (or `Dyn[I]` depending on LACP hash) ARP entry for `10.10.0.10` plus `Evp[I]` entries for `.11`/`.12`.

---

### 4. Inspect reference VPRN-100 configuration on sr1a

On [sr1a](node:sr1a), inspect Customer A's working `VPLS-100` (`routed-vpls`) and `VPRN-100` blocks without entering configure mode. Running `admin show configuration` by itself displays the router's full configuration; adding a tree path scopes the output to just that section:

```text
admin show configuration /configure service vpls "VPLS-100"
admin show configuration /configure service vprn "VPRN-100"
```

> **Expected:** `VPLS-100` contains `routed-vpls { }`, and `VPRN-100` binds `irb-custA` (`10.10.0.1/24`, `mac 00:00:5e:00:01:01`) to `vpls "VPLS-100"` with `evpn-local-es` ARP sync.

## 4. Confirm Customer B baseline (L2 up, L3 unconfigured)

Customer B's Layer 2 EVPN-MPLS E-LAN (`VPLS-200`) is already running across [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) from Lab 5, but `VPLS-200` has no `routed-vpls` and `VPRN-200` has not been created yet.

> [!NOTE]
> **Customer routers run as Linux containers:** To keep lab CPU and RAM usage low, the customer CE and colo routers (`ce-*`, `cust*-colo`) run as lightweight **FRR Linux containers** rather than full router VMs. That is why you inspect them with standard Linux commands (`ip -br addr show` = brief interface IP list; `ip route` = routing table; `ip neigh` = ARP table; `/proc/net/bonding/bond0` = live LACP bond status) instead of a vendor router CLI.

---

### 1. Confirm Customer B flat /24 Layer 2 switching & default route

On [ce-b1](node:ce-b1), check its interface IPs (`ip -br addr show`) and routing table (`ip route`), then ping directly across the flat `/24` L2 domain to [ce-b2](node:ce-b2) (`10.20.0.12`) and [custB-colo](node:custB-colo) (`10.20.0.10`):

```sh exec=ce-b1
ip -br addr show && ip route
```

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.12 && ping -c 3 -W 2 10.20.0.10
```

> **Expected:** `lo` (`10.20.11.1/32` — `UNKNOWN` is normal on Linux) and `eth1` (`10.20.0.11/24`) exist (ignore management `eth0` and IPv6 `fe80::`), `ip route` shows a single `default via 10.20.0.1 dev eth1`, and both flat `/24` L2 pings succeed with `0% packet loss` — proving `VPLS-200` and `ESI-CUSTB-COLO` are already healthy.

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

On [sr1a](node:sr1a), confirm `VPLS-200` is L2-only and `VPRN-200` is absent *(we include `environment more false` first in case this is a fresh SSH session)*:

```text
environment more false
show service service-using
admin show configuration /configure service vpls "VPLS-200"
```

> **Expected:** Services `10100` (`VPLS-100`), `10200` (`VPLS-200`), and `100` (`VPRN-100`) are `Up/Up` (ignore the two built-in `_tmnx_Internal*` rows); `VPRN` `200` is absent and `VPLS-200` does not have `routed-vpls`.

---

### 4. Optional: run baseline verification from host

From a **host** terminal at the repository root (not inside a container shell — type `exit` if you are still inside `ce-b1`), you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab06-evpn-irb-vprn/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, verifying Customer A L3 works while Customer B is cleanly L2-only.

## 5. Enable routed-vpls & build VPRN-200 on sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin` — confirm your prompt says `A:admin@sr1a#`). The config below has four simple building blocks:

1. **Link L2 into L3 (`service vpls "VPLS-200" routed-vpls`)**: Turns Customer B's Layer 2 EVPN virtual switch into a routed domain so `VPRN-200` can attach an IRB interface to it.
2. **VPRN container & MP-BGP VPN-IPv4 (`bgp-ipvpn mpls`)**: Creates service `200` under mandatory SR OS subscriber `customer "1"` with `autonomous-system 65000` (required for VPRN BGP) and `ecmp 4` (up to 4 equal-cost paths), then sets `sr1a`'s unique **Route Distinguisher** (`65000:20011`), Customer B's tenant **Route Target** (`target:65000:200`, isolated from Customer A's `:100`), and `auto-bind-tunnel` filtered to `sr-isis`.
3. **Distributed Anycast IRB (`interface "irb-custB"`)**: Sets the shared gateway IP (`10.20.0.1/24`) and virtual Anycast MAC (`00:00:5e:00:02:01`), linked to `vpls "VPLS-200"` with three EVPN ARP sync lines: `learn-dynamic false` (learn remote branches from BGP EVPN instead of broadcast ARP, shown as `Evp[I]`), `advertise dynamic` (share local `custB-colo` into BGP EVPN so the partner headend knows it), and `evpn-local-es entry-type evpn-local-es` (accept the partner headend's shared `custB-colo` entry as `EvL[I]` so failover needs zero re-ARP).
4. **VPRN Loopback & Static Site Routes (`lo-vprn200` + `static-routes`)**: Creates a virtual VPRN loopback (`loopback true`, `10.20.254.1/32` — automatically exported via MP-BGP `vpn-ipv4` because `vrf-target` is set) and adds static `/32` routes for Customer B's three CE loopbacks (`10.20.10.1/32`, `.11.1/32`, `.12.1/32`) because the CEs use a simple static default route to `10.20.0.1` rather than running PE-CE BGP or OSPF.

---

### 1. Apply VPLS-200 routed-vpls & VPRN-200 on sr1a

Confirm your prompt says `A:admin@sr1a#` *(optional: run `admin show configuration /configure service vprn "VPRN-100"` first to peek at Customer A's live VPRN)*, then paste:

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

> **MD-CLI note (`top` vs. `exit all`):** `routed-vpls` and `advertise dynamic` are sub-contexts (not leaves), so MD-CLI moves your prompt inside them. `top` jumps back to `/configure` **without exiting configuration mode** (keeping uncommitted candidate changes), unlike `exit all` which returns to operational root `[/]`.

---

### 2. Verify VPRN-200 on sr1a

Check service status, interfaces, and route table on [sr1a](node:sr1a) *(remember SR OS classic `show` commands use numeric `service-id` `200` for `VPRN-200`)*:

```text
show service id 200 base
show router 200 interface
show router 200 route-table
```

> **Expected:** `VPRN-200` is `Up/Up`, both `irb-custB` (`10.20.0.1/24`) and `lo-vprn200` (`10.20.254.1/32`) are `Up/Up`, and the route table shows `10.20.0.0/24`, `10.20.254.1/32`, and the three static `/32` site routes.

## 6. Enable routed-vpls & build VPRN-200 on sr1b

Now configure the redundant Headend PE [sr1b](node:sr1b) (`admin` / `admin` — confirm prompt `A:admin@sr1b#`) so Customer B has Active/Active Anycast IRB redundancy, `EvL[I]` ARP sync, and MP-BGP `vpn-ipv4` route exchange with [sr1a](node:sr1a).

Out of all 31 lines, **only 3 lines change** from `sr1a`: `route-distinguisher "65000:20012"`, the `lo-vprn200` description, and `lo-vprn200` address `10.20.254.2`. Everything else — especially Anycast IP `10.20.0.1/24`, Anycast MAC `00:00:5e:00:02:01`, and RT `target:65000:200` — stays **identical**.

---

### 1. Apply VPLS-200 routed-vpls & VPRN-200 on sr1b

Confirm your prompt says `A:admin@sr1b#`, then paste:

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

Inspect `VPRN-200` and the BGP `vpn-ipv4` table on [sr1b](node:sr1b) *(we include `environment more false` first to disable pagination on `sr1b` so these multi-line outputs print cleanly without pausing)*:

```text
environment more false
show service id 200 base
show router 200 route-table
show router bgp routes vpn-ipv4
```

> **Expected:** `VPRN-200` is `Up/Up` and `show router 200 route-table` displays `10.20.254.1/32` learned via `BGP VPN` over SR-ISIS from `10.255.0.11` ([sr1a](node:sr1a)), with zero `10.10.x.x` routes imported. *(If `10.20.254.1/32` has not appeared right after committing, wait ~5 seconds for BGP VPN import and re-run `show router 200 route-table`.)*
>
> **Made a mistake or pasted on the wrong router? Quick fixes:** Before committing, run `discard` to clear candidate edits. After committing, run `rollback 1` + `commit` (or just fix RD `:20011`/`:20012` and loopback `.254.1`/`.254.2`). Commit fails binding `irb-custB` to `VPLS-200`? Make sure `service vpls "VPLS-200" routed-vpls` was committed (and `top` was run after it). Missing `10.20.254.1/32`? Check `vrf-target community "target:65000:200"` matches on both PEs, `bgp-ipvpn mpls admin-state enable` is set, and the two RDs differ.

## 7. Verify Customer B L3 routing, EvL[I] sync & isolation

Validate end-to-end Layer 3 routing across `VPRN-200`, `EvL[I]` ARP synchronization on `ESI-CUSTB-COLO`, and strict tenant isolation against `VPRN-100`.

---

### 1. Ping Anycast IRB, Site 2 & VPRN loopbacks from ce-b1

Test from [ce-b1](node:ce-b1) to Anycast IRB `10.20.0.1`, run `ip neigh` (Linux's ARP table) to confirm `10.20.0.1` resolved to the Anycast virtual MAC `00:00:5e:00:02:01`, and ping [ce-b2](node:ce-b2) (`10.20.12.1`) plus both Headend VPRN-200 loopbacks (`10.20.254.1` and `10.20.254.2`) *(we test dual-homed `custB-colo` `10.20.10.1` next in Task 7.2 right as we trigger and inspect its `EvL[I]` ARP sync)*:

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.1 && ip neigh
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2
```

> **Expected:** Every ping succeeds with `0% packet loss`, and `ip neigh` shows `10.20.0.1 dev eth1 lladdr 00:00:5e:00:02:01 REACHABLE`.

---

### 2. Test from custB-colo & verify EvL[I] ARP sync

Send traffic from [custB-colo](node:custB-colo) across its dual-homed 802.3ad LACP `bond0` toward Anycast IRB `10.20.0.1`, [ce-b1](node:ce-b1), and both Headend VPRN loopbacks:

```sh exec=custB-colo
ping -c 3 -W 2 10.20.0.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.254.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.254.2
```

Now inspect `show router 200 arp` on both [sr1a](node:sr1a) and [sr1b](node:sr1b). Because LACP can hash [custB-colo](node:custB-colo)'s ARP reply to one PE (`Dyn[I]`) while the next packet hashes to the other, `EvL[I]` (EVPN Type-2 MAC+IP sync) ensures the peer PE already holds `10.20.0.10`'s MAC address (while remote branch hosts `.11` and `.12` appear as `Evp[I]`):

```text
show router 200 arp
```

> **Expected:** All `custB-colo` pings succeed with `0% packet loss`, and `10.20.0.10` (`custB-colo`) appears in `VPRN-200`'s ARP table on BOTH [sr1a](node:sr1a) and [sr1b](node:sr1b) — dynamically learned (`Dyn[I]`) on the PE that received the ARP reply, and synchronized via `EvL[I]` EVPN local-ES synchronization on its peer (exact PE depends on LACP hashing).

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

## 8. Test Anycast IRB PE failover & recovery

Because [sr1a](node:sr1a) and [sr1b](node:sr1b) share the **exact same Anycast IRB IP (`10.20.0.1/24`) and virtual MAC (`00:00:5e:00:02:01`)**, customer hosts never have to re-ARP or wait for gateway timers if [sr1a](node:sr1a) goes down — remote access PE [ixr-b1](node:ixr-b1) simply withdraws [sr1a](node:sr1a)'s EVPN Type-2 MAC route and forwards the same destination MAC straight to [sr1b](node:sr1b).

| Phase | What happens | What you'll see in CLI | Traffic path & result |
| --- | --- | --- | --- |
| **1. Before — Healthy** | Both headends advertise Anycast IRB `00:00:5e:00:02:01` | `ixr-b1`: `00:00:5e:00:02:01` -> `sr1a` (`10.255.0.11`)<br>`sr1b`: `10.20.254.1/32` via `BGP VPN`<br>`custB-colo`: `bond0` has **2 of 2** ports | `ce-b1` routes via closest PE `sr1a`; `custB-colo` uses both headends (`0%` loss). |
| **2. During — `sr1a` outage** | Task 8.2 shuts `VPRN-200`, `VPLS-200` & `1/1/c4/1` on `sr1a`; Task 8.3 tests live failover | `ixr-b1`: `00:00:5e:00:02:01` shifts -> `sr1b` (`10.255.0.12`)<br>`custB-colo`: `bond0` drops to **1 of 2** (`eth2` -> `sr1b`)<br>`ce-b1`: `ip neigh` still shows `00:00:5e:00:02:01` | `ixr-b1` & `custB-colo` shift cleanly to `sr1b`; zero host re-ARP and `0%` loss. |
| **3. After — Restored** | Task 8.4 re-enables `sr1a` services & port `1/1/c4/1` | `sr1b`: re-learns `10.20.254.1/32`<br>`custB-colo`: `bond0` returns to **2 of 2** ports | Full Active/Active redundancy and `10.20.254.1` reachability resume. |

---

### 1. Capture healthy "before" snapshot

Before triggering the outage, capture the healthy "before" state on [ixr-b1](node:ixr-b1), [sr1b](node:sr1b), and [custB-colo](node:custB-colo) *(we include `environment more false` on `ixr-b1` since this is your first SSH command on it)*:

On [ixr-b1](node:ixr-b1):

```text
environment more false
show service id 10200 fdb detail
```

On [sr1b](node:sr1b):

```text
show router 200 route-table
```

On [custB-colo](node:custB-colo) *(Linux `head -n 24` prints just the top 24 summary lines of the LACP bond state)*:

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** On `ixr-b1`, `00:00:5e:00:02:01` points to `10.255.0.11` (`sr1a`, closest IGP metric `100` vs `110`); `sr1b` holds `10.20.254.1/32` via `BGP VPN`; `custB-colo` shows `MII Status: up` and `Number of ports: 2`.

---

### 2. Simulate Customer B Headend PE outage on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) and disable Customer B's L3 `VPRN-200`, L2 `VPLS-200` (explicitly disabling `bgp-evpn mpls 1` first for clean EVPN Type-2 withdrawal), and colo LACP port `1/1/c4/1` (we leave `sr1a`'s MPLS underlay ports up so Customer A stays unaffected and `ixr-b1` can still reach `sr1b` across the underlay):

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

### 3. Wait for convergence, test data plane & inspect live failover proof

**Wait ~5–10 seconds** after committing on `sr1a` so Linux's fast LACP timer drops `eth1` and BGP finishes withdrawing `sr1a`'s routes cleanly (pinging mid-timeout can drop 1–2 packets). Then inspect [ixr-b1](node:ixr-b1), [custB-colo](node:custB-colo), and [ce-b1](node:ce-b1) while `sr1a` is still down:

On [ixr-b1](node:ixr-b1):

```text
show service id 10200 fdb detail
```

On [custB-colo](node:custB-colo):

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0 && ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1
```

On [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2 && ip neigh
```

> **Expected:** On [ixr-b1](node:ixr-b1), `00:00:5e:00:02:01` now points to `10.255.0.12` ([sr1b](node:sr1b)); `custB-colo` `bond0` stays up with `Number of ports: 1` (`eth2` -> `sr1b`); all Customer B pings succeed with `0% packet loss`; and `ce-b1`'s `ip neigh` confirms `10.20.0.1` still uses the exact same MAC `00:00:5e:00:02:01` with zero re-ARP.

---

### 4. Restore sr1a & confirm full recovery

Re-enable `port 1/1/c4/1`, `VPLS-200`, and `VPRN-200` on [sr1a](node:sr1a), wait ~5–10 seconds for LACP and MP-BGP to reconverge, and confirm recovery:

On [sr1a](node:sr1a):

```text
configure private
port 1/1/c4/1 admin-state enable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

On [sr1b](node:sr1b):

```text
show router 200 route-table
```

On [custB-colo](node:custB-colo) and [ce-b1](node:ce-b1):

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.1
```

> **Expected:** `sr1b` re-learns `10.20.254.1/32` via `BGP VPN`, `custB-colo` `bond0` returns to `Number of ports: 2`, and `ce-b1` reaches `10.20.254.1` with `0% packet loss`.

---

### 5. Run automated completion + failover suite & tear down

From a **host** terminal at the repository root (not inside a container shell — type `exit` if you are still inside a container), run the custom verification script included with this lab. Passing `--failover` runs **all** completion checks *plus* the automated Anycast IRB failover & recovery test in one pass (omit `--failover` if you want to skip the outage test). Reference solution configs for [sr1a](node:sr1a) and [sr1b](node:sr1b) are saved in `solutions/`.

```sh
./labs/lab06-evpn-irb-vprn/scripts/verify.sh --failover
```

> **Expected:** All 6 verification sections pass (**104 PASSED, 0 FAILED**), and `sr1a` is restored cleanly at the end.

> **Cleaning up:** When finished, click **■ Destroy (cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --cleanup` from the repository root.
