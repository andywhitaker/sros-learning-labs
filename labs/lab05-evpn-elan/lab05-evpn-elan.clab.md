---
title: "Lab 5 — Pure L2 EVPN-MPLS E-LAN (Cust-A Reference / Cust-B Build)"
duration: 45m
---

In the last lab (Lab 4), we extended SR-MPLS and point-to-point **EVPN-VPWS (`epipe`)** wires to the remote access PEs, so branch-to-branch traffic ([ce-a1](node:ce-a1)/[ce-a2](node:ce-a2) and [ce-b1](node:ce-b1)/[ce-b2](node:ce-b2)) still had to hairpin through the colo hub ([custA-colo](node:custA-colo) and [custB-colo](node:custB-colo)). In this lab, the SR-ISIS underlay, iBGP EVPN Route Reflectors, and dual-homed LACP ESIs carry over pre-built, and we replace those point-to-point wires with a multipoint **Layer 2 EVPN-MPLS E-LAN (`vpls`)** service so remote branches switch directly PE-to-PE over SR-ISIS on one flat `/24` broadcast domain. **Customer A**'s `VPLS-100` (`10.10.0.0/24`) runs out of the box as a live reference while you build **Customer B**'s `VPLS-200` (`10.20.0.0/24`) across all four PEs and verify All-Active ESI failover.

> **Launching & stopping this lab:** Click **▶ Deploy** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --reconfigure` from the repository root (inspect with `containerlab inspect -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml`). When finished, click **■ Destroy (cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the six FRR customer routers can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the underlay & Customer A `VPLS-100` reference**: Verify the pre-built SR-ISIS tunnels, iBGP EVPN sessions, and Customer A's working multipoint `10.10.0.0/24` broadcast domain. *(Steps 2–4)*
- **Configure `VPLS-200` on remote access PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2))**: Replace Lab 4's per-site `epipe` wires with multipoint `vpls "VPLS-200"` (`service-id 10200`, `evi 200`), untagged customer SAPs, and `bgp-evpn mpls` signaling. *(Step 5)*
- **Configure `VPLS-200` on dual-homed headends ([sr1a](node:sr1a), [sr1b](node:sr1b))**: Bind `sap lag-2` (`ESI-CUSTB-COLO`) into `VPLS-200` with `ingress-replication-bum-label` for All-Active split-horizon. *(Steps 6–7)*
- **Verify EVPN signaling, direct switching & failover**: Inspect Type-2 MAC routes, Type-3 IMET flood lists, and DF election, confirm direct [ce-b1](node:ce-b1) ↔ [ce-b2](node:ce-b2) switching without hub hairpinning, and test live headend failover. *(Step 8)*

In **Lab 3**, you built dual-headend Active/Active multihoming at the colo site (`sr1a`/`sr1b`), and in **Lab 4** you extended SR-MPLS and point-to-point **EVPN-VPWS (`epipe`)** with ECMP aliasing to the remote access PEs. Because an E-Line (`epipe`) works like a private two-ended wire, branch-to-branch traffic (`ce-b1` <-> `ce-b2`) still had to hairpin through the colo hub.

In **Lab 5**, multipoint **EVPN-MPLS E-LAN (`vpls`)** turns the four customer PEs into one distributed virtual Ethernet switch sharing a single `/24` subnet, so any site can talk directly to any other site without hub hairpinning.

### Key concepts in this lab

- **E-Line (`epipe`, Lab 4) vs. E-LAN (`vpls`, Lab 5)**: An E-Line connects exactly two ports like a point-to-point cable. An E-LAN behaves like a virtual Layer 2 switch spanning the whole MPLS fabric—remote sites (`ixr-b1` <-> `ixr-b2`) forward directly PE-to-PE while the colo hub stays dual-homed Active/Active on [sr1a](node:sr1a) and [sr1b](node:sr1b).
- **EVPN Type-2 (MAC/IP) routes**: Instead of blindly flooding unknown unicast frames across the fabric to find hosts, each PE learns local MAC addresses on its customer SAP and advertises them into BGP as **Type-2 routes**. Remote PEs install those MACs directly in their forwarding table (FDB) so unicast frames go straight to the right PE over SR-ISIS.
- **EVPN Type-3 (IMET) routes**: Broadcast, Unknown unicast, and Multicast (**BUM**) traffic—like ARP requests—still has to reach every PE in the broadcast domain. Each PE advertises a **Type-3 Inclusive Multicast Ethernet Tag (IMET)** route so peers automatically discover who belongs to `VPLS-200` and replicate BUM frames cleanly (Ingress Replication).
- **DF election & Split-Horizon**: Because [custB-colo](node:custB-colo) connects Active/Active to both [sr1a](node:sr1a) and [sr1b](node:sr1b) over one LACP `bond0`:
  - **Designated Forwarder (DF) election** picks exactly **one** headend PE (`sr1a` *or* `sr1b`) to flood BUM traffic onto `bond0`, preventing duplicate broadcasts.
  - **Split-Horizon (`ingress-replication-bum-label true`)** tags flooded BUM frames with an ESI label so if [custB-colo](node:custB-colo) sends a broadcast to [sr1a](node:sr1a), [sr1b](node:sr1b) recognizes its own ESI label and never loops that frame back down `lag-2`.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: The entire end-to-end IS-IS + SR-ISIS underlay (`SIDs 16011/12/31/32/41/42`), iBGP EVPN Route Reflection (`AS 65000`), [agg1](node:agg1) jumbo `MTU 9212` underlay switch, `oper-group "CORE-EVPN"`, dual-homed All-Active LACP ESIs (`ESI-CUSTA-COLO` on `lag-1` and `ESI-CUSTB-COLO` on `lag-2`), all six FRR customer routers, and **Customer A's `VPLS-100` (`evi 100`)** on [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), and [ixr-a2](node:ixr-a2).

- **Your hands-on task**: Build **Customer B's `VPLS-200` (`service-id 10200`, `evi 200`, RT `target:65000:200`)** across all four Customer B PEs — [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) — then verify EVPN Type-2 MAC learning, Type-3 IMET BUM replication, Designated Forwarder (DF) election on `ESI-CUSTB-COLO`, direct `ce-b1 <-> ce-b2` switching, strict tenant isolation, and live Headend ESI failover.

## 2. Trace the E-LAN packet walk & EVPN map

Follow what happens when [ce-a1](node:ce-a1) (`10.10.0.11`) pings [custA-colo](node:custA-colo) (`10.10.0.10`) or [ce-a2](node:ce-a2) (`10.10.0.12`) across `VPLS-100`:

1. **ARP broadcast (BUM via Type-3 IMET)**: [ce-a1](node:ce-a1) **(customer branch router)** sends an untagged ARP Who-Has broadcast out `eth1` into [ixr-a1](node:ixr-a1) **(provider router on customer's premises)** `sap 1/1/c2/1`. Because the destination is `ff:ff:ff:ff:ff:ff`, [ixr-a1](node:ixr-a1) replicates the frame over the **provider access circuit** (via [agg1](node:agg1), **SP aggregation switch in the POP**) using its **EVPN Type-3 IMET** list toward [ixr-a2](node:ixr-a2), [sr1a](node:sr1a), and [sr1b](node:sr1b) — pushing an inner EVPN BUM label and an outer SR-ISIS Node-SID label (`16032`, `16011`, `16012`).

2. **All-Active DF election & split-horizon**: Both [sr1a](node:sr1a) and [sr1b](node:sr1b) **(dual SP headend PEs in the POP)** belong to `ESI-CUSTA-COLO`, but **only the elected Designated Forwarder (DF)** for `evi 100` forwards the BUM ARP out `sap lag-1` to [custA-colo](node:custA-colo) **(customer colocated hub router in the POP)**. The non-DF drops BUM copies destined to the ESI so [custA-colo](node:custA-colo) never sees duplicate broadcasts.

3. **EVPN Type-2 MAC advertisement**: When [custA-colo](node:custA-colo) replies over `bond0`, whichever SR-1 receives the frame learns its MAC on `lag-1`, binds it to `ESI-CUSTA-COLO`, and advertises a **BGP EVPN Type-2 MAC route** through the Route Reflectors. Because both [sr1a](node:sr1a) and [sr1b](node:sr1b) advertise Type-1 AD-per-ES/AD-per-EVI routes for `ESI-CUSTA-COLO`, [ixr-a1](node:ixr-a1) installs **ECMP 2** aliasing paths to both Headend PEs!

4. **Known unicast & direct PE-to-PE switching**: Subsequent unicast frames from [ce-a1](node:ce-a1) to [ce-a2](node:ce-a2) hit the remote Type-2 MAC entry in [ixr-a1](node:ixr-a1)'s `VPLS-100` FDB, push the EVPN unicast label + SR Node-SID `16032`, and switch directly across `ixr-a1 -> sr1a -> sr1b -> ixr-a2` without ever touching [custA-colo](node:custA-colo).

5. **Split-horizon on ESI BUM origination**: If [custA-colo](node:custA-colo) originates a broadcast frame toward [sr1a](node:sr1a), [sr1a](node:sr1a) floods it to [sr1b](node:sr1b) with the **ESI Split-Horizon MPLS label** (enabled by `ingress-replication-bum-label true`). [sr1b](node:sr1b) recognizes its own local ESI label and blocks the frame from looping back out `lag-1`.

---

### Addressing, SID & EVPN cheat sheet

| Customer | Node | System IP / Node-SID | Underlay / Access Interface | EVPN Service / RD / RT | Status |
|---|---|---|---|---|---|
| **Headend** | [sr1a](node:sr1a) | `10.255.0.11` · `16011` | `c2/1:101,201` · `lag-1` (ESI-A) · `lag-2` (ESI-B) | `VPLS-100` (`65000:1011`, Ref) · `VPLS-200` (`65000:2011`, **Build**) | **You build (`VPLS-200`)** |
| **Headend** | [sr1b](node:sr1b) | `10.255.0.12` · `16012` | `c2/1:102,202` · `lag-1` (ESI-A) · `lag-2` (ESI-B) | `VPLS-100` (`65000:1012`, Ref) · `VPLS-200` (`65000:2012`, **Build**) | **You build (`VPLS-200`)** |
| **Cust-A** | [ixr-a1](node:ixr-a1) | `10.255.0.31` · `16031` | `c1/1` (`10.0.101.1/31`) · `c2/1` -> [ce-a1](node:ce-a1) `10.10.0.11/24` | `VPLS-100` (`10100`, EVI `100`, RD `65000:1031`, RT `65000:100`) | Pre-configured (Ref) |
| **Cust-A** | [ixr-a2](node:ixr-a2) | `10.255.0.32` · `16032` | `c1/1` (`10.0.102.1/31`) · `c2/1` -> [ce-a2](node:ce-a2) `10.10.0.12/24` | `VPLS-100` (`10100`, EVI `100`, RD `65000:1032`, RT `65000:100`) | Pre-configured (Ref) |
| **Cust-B** | [ixr-b1](node:ixr-b1) | `10.255.0.41` · `16041` | `c1/1` (`10.0.201.1/31`) · `c2/1` -> [ce-b1](node:ce-b1) `10.20.0.11/24` | `VPLS-200` (`10200`, EVI `200`, RD `65000:2041`, RT `65000:200`) | **You build (`VPLS-200`)** |
| **Cust-B** | [ixr-b2](node:ixr-b2) | `10.255.0.42` · `16042` | `c1/1` (`10.0.202.1/31`) · `c2/1` -> [ce-b2](node:ce-b2) `10.20.0.12/24` | `VPLS-200` (`10200`, EVI `200`, RD `65000:2042`, RT `65000:200`) | **You build (`VPLS-200`)** |

Colo hubs: [custA-colo](node:custA-colo) (`bond0` `10.10.0.10/24`, Lo `10.10.10.1/32`) and [custB-colo](node:custB-colo) (`bond0` `10.20.0.10/24`, Lo `10.20.10.1/32`). Remote loopbacks: `10.10.11/12.1` (Cust-A) and `10.20.11/12.1` (Cust-B).

## 3. Inspect the SR-ISIS underlay & Customer A reference

Before building Customer B's `VPLS-200`, verify that the shared SR-ISIS underlay, iBGP EVPN sessions, and Customer A's live `VPLS-100` reference are healthy.

---

### 1. Inspect agg1 underlay switch

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) and confirm all four point-to-point MPLS underlay `mac-vrf` bridges are operational with jumbo `mtu 9212`:

```text
show network-instance summary
info from state interface ethernet-1/1 mtu
```

> **Expected:** `mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, and `mac-vrf-ixr-b2` are all `up` and `ethernet-1/1` reports `mtu 9212`.

---

### 2. Inspect SR-ISIS, iBGP EVPN & ESIs on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to verify IS-IS Level-2 adjacencies, all six Prefix-SIDs (`16011/12/31/32/41/42`), SR-ISIS tunnels, all five iBGP EVPN sessions, and both All-Active colo ESIs:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment
show service oper-group "CORE-EVPN"
```

> **Expected:** 3 IS-IS L2 adjacencies `Up`, all 6 Prefix-SIDs present, 5 SR-ISIS remote tunnels, 5 iBGP EVPN sessions Established, `CORE-EVPN` `up`, and both `ESI-CUSTA-COLO` & `ESI-CUSTB-COLO` `Enabled / Up`.

---

### 3. Inspect the working VPLS-100 reference on ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to view the exact `vpls` syntax you will replicate for Customer B, along with live EVPN Type-3 IMET and Type-2 MAC routes:

```text
admin show configuration /configure service
show service id 10100 fdb detail
show router bgp routes evpn incl-mcast
show router bgp routes evpn mac
```

> **Expected:** `VPLS-100` (`service-id 10100`, `evi 100`) is active with `sr-isis` auto-bind-tunnel, Type-3 IMET entries for `sr1a`/`sr1b`/`ixr-a2`, and learned MACs in the FDB.

---

### 4. Test Customer A direct E-LAN reachability

Ping directly from [ce-a1](node:ce-a1) to [ce-a2](node:ce-a2) (`10.10.0.12`), [custA-colo](node:custA-colo) (`10.10.0.10`), and loopback-to-loopback (`10.10.11.1` -> `10.10.12.1`):

```sh exec=ce-a1
ping -c 3 10.10.0.12 && ping -c 3 10.10.0.10 && ping -c 3 -I 10.10.11.1 10.10.12.1
```

> **Expected:** All three pings succeed with `0% packet loss`, proving Customer A's flat `10.10.0.0/24` L2 broadcast domain is live.

## 4. Confirm Customer B baseline is ready

Customer B's FRR endpoints ([custB-colo](node:custB-colo), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)), dual-homed LACP `bond0`, `lag-2`, `ESI-CUSTB-COLO`, and underlay/iBGP sessions are already running — only `VPLS-200` is missing.

---

### 1. Verify custB-colo LACP bond0 is already active

Check that `bond0` on [custB-colo](node:custB-colo) has 2 active 802.3ad members (`eth1` -> [sr1a](node:sr1a), `eth2` -> [sr1b](node:sr1b)) and IP `10.20.0.10/24`:

```sh exec=custB-colo
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports"
ip -br addr show
```

> **Expected:** `802.3ad`, `MII Status: up`, `Number of ports: 2`, and `bond0` configured with `10.20.0.10/24` plus `lo` `10.20.10.1/32`.

---

### 2. Confirm Customer B pings fail before VPLS-200

Try pinging [ce-b2](node:ce-b2) and [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 10.20.0.12 || echo "Blocked as expected (no VPLS-200 yet)"
ping -c 2 -W 1 10.20.0.10 || echo "Blocked as expected (no VPLS-200 yet)"
```

> **Expected:** `100% packet loss` on both pings because `VPLS-200` does not exist yet on [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), or [sr1b](node:sr1b).

---

### 3. Confirm VPLS-200 is absent on ixr-b1 and sr1a

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm its SR-ISIS underlay and iBGP EVPN sessions are up, port `1/1/c2/1` is up, and no `vpls` service exists yet:

```text
show router bgp summary family evpn
show port 1/1/c2/1
show service service-using vpls
```

> **Expected:** 2 iBGP EVPN sessions Established (`10.255.0.11`, `10.255.0.12`), port `1/1/c2/1` `up` (`access` / `null`), and `show service service-using vpls` returns `No Matching Entries`.

---

### 4. Optional: run baseline verification from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab05-evpn-elan/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A `VPLS-100` is live and Customer B `VPLS-200` is cleanly absent.

## 5. Configure VPLS-200 on remote PEs (ixr-b1 & ixr-b2)

First, build `vpls "VPLS-200"` (`service-id 10200`, `evi 200`, RT `target:65000:200`) on the two remote 7250 IXR-e2n access PEs ([ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2)). Notice each PE uses a unique Route Distinguisher (`65000:2041` on `ixr-b1`, `65000:2042` on `ixr-b2`), binds `sr-isis` for MPLS transport, disables STP (`stp admin-state disable` — EVPN provides loop prevention), and attaches untagged CE access port `sap 1/1/c2/1`.

---

### 1. Apply VPLS-200 on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and commit `VPLS-200`:

```text
configure private
service vpls "VPLS-200" customer "1"
service vpls "VPLS-200" service-id 10200
service vpls "VPLS-200" description "Customer B Pure L2 EVPN-MPLS E-LAN (Site 1 ce-b1)"
service vpls "VPLS-200" bgp 1 route-distinguisher "65000:2041"
service vpls "VPLS-200" bgp 1 route-target export "target:65000:200"
service vpls "VPLS-200" bgp 1 route-target import "target:65000:200"
service vpls "VPLS-200" bgp-evpn evi 200
service vpls "VPLS-200" bgp-evpn mpls 1 ecmp 2
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" sap 1/1/c2/1 description "Customer B Site 1 CE (ce-b1:eth1)"
service vpls "VPLS-200" sap 1/1/c2/1 admin-state enable
service vpls "VPLS-200" stp admin-state disable
service vpls "VPLS-200" admin-state enable
commit
exit all
```

---

### 2. Apply VPLS-200 on ixr-b2

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin`) and commit `VPLS-200` with RD `65000:2042`:

```text
configure private
service vpls "VPLS-200" customer "1"
service vpls "VPLS-200" service-id 10200
service vpls "VPLS-200" description "Customer B Pure L2 EVPN-MPLS E-LAN (Site 2 ce-b2)"
service vpls "VPLS-200" bgp 1 route-distinguisher "65000:2042"
service vpls "VPLS-200" bgp 1 route-target export "target:65000:200"
service vpls "VPLS-200" bgp 1 route-target import "target:65000:200"
service vpls "VPLS-200" bgp-evpn evi 200
service vpls "VPLS-200" bgp-evpn mpls 1 ecmp 2
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" sap 1/1/c2/1 description "Customer B Site 2 CE (ce-b2:eth1)"
service vpls "VPLS-200" sap 1/1/c2/1 admin-state enable
service vpls "VPLS-200" stp admin-state disable
service vpls "VPLS-200" admin-state enable
commit
exit all
```

---

### 3. Verify direct site-to-site switching (ce-b1 <-> ce-b2)

Even before [sr1a](node:sr1a) and [sr1b](node:sr1b) join `VPLS-200`, [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2) can already talk directly PE-to-PE across SR-ISIS! Here is why: **Type-3 IMET** routes let `ixr-b1` and `ixr-b2` discover each other to deliver the initial ARP broadcast, and once each PE sees its local CE's MAC, BGP **Type-2 MAC/IP** routes advertise it across the fabric so unicast traffic switches straight over SR-ISIS without flooding. Test from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 3 10.20.0.12 && ping -c 3 -I 10.20.11.1 10.20.12.1
```

And inspect `VPLS-200` on [ixr-b1](node:ixr-b1):

```text
show service service-using vpls
show service id 10200 fdb detail
```

> **Expected:** `0% packet loss` directly between [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2) without touching [custB-colo](node:custB-colo), and `ixr-b1` shows `ce-b2`'s MAC learned via `evpn-mpls` from `10.255.0.42`.

## 6. Configure VPLS-200 on Headend PE sr1a

Now bring [custB-colo](node:custB-colo) into `VPLS-200` starting on [sr1a](node:sr1a). Because `sap lag-2` belongs to dual-homed Active/Active `ESI-CUSTB-COLO`, enable `ingress-replication-bum-label true`: when [custB-colo](node:custB-colo) sends a broadcast (like an ARP) up its LACP link to [sr1a](node:sr1a), [sr1a](node:sr1a) replicates it to peer PEs (including [sr1b](node:sr1b)) carrying an **ESI Split-Horizon MPLS label**. That label tells [sr1b](node:sr1b) "this frame originated on our shared `bond0`—do not send it back down `lag-2`," preventing a Layer 2 broadcast loop.

---

### 1. Apply VPLS-200 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and commit `VPLS-200` (RD `65000:2011`, `sap lag-2`):

```text
configure private
service vpls "VPLS-200" customer "1"
service vpls "VPLS-200" service-id 10200
service vpls "VPLS-200" description "Customer B Pure L2 EVPN-MPLS E-LAN (ce-b1, ce-b2, custB-colo)"
service vpls "VPLS-200" bgp 1 route-distinguisher "65000:2011"
service vpls "VPLS-200" bgp 1 route-target export "target:65000:200"
service vpls "VPLS-200" bgp 1 route-target import "target:65000:200"
service vpls "VPLS-200" bgp-evpn evi 200
service vpls "VPLS-200" bgp-evpn mpls 1 ecmp 2
service vpls "VPLS-200" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" sap lag-2 description "Cust-B Colo Dual-Homed LACP (ESI-CUSTB-COLO)"
service vpls "VPLS-200" sap lag-2 admin-state enable
service vpls "VPLS-200" stp admin-state disable
service vpls "VPLS-200" admin-state enable
commit
exit all
```

---

### 2. Verify VPLS-200 on sr1a

Check service status and `ESI-CUSTB-COLO` association on [sr1a](node:sr1a):

```text
show service service-using vpls
show service id 10200 base
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 200
```

> **Expected:** Both `10100` (`VPLS-100`) and `10200` (`VPLS-200`) are `Up/Up` on [sr1a](node:sr1a), and `sr1a` is currently the sole PE participating in EVI `200` on `ESI-CUSTB-COLO`.

## 7. Configure VPLS-200 on Headend PE sr1b

Complete dual-homed All-Active EVPN multihoming for Customer B by adding `VPLS-200` on [sr1b](node:sr1b) (RD `65000:2012`, `sap lag-2`). Once committed, [sr1a](node:sr1a) and [sr1b](node:sr1b) automatically run **Designated Forwarder (DF) election** for `evi 200` so only **one** headend PE floods BUM traffic down `lag-2` onto `bond0` (preventing duplicate ARP/broadcasts on [custB-colo](node:custB-colo)), while both PEs advertise Type-1 AD-per-EVI aliasing routes so [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) can load-balance unicast across both headends.

---

### 1. Apply VPLS-200 on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin`) and commit `VPLS-200`:

```text
configure private
service vpls "VPLS-200" customer "1"
service vpls "VPLS-200" service-id 10200
service vpls "VPLS-200" description "Customer B Pure L2 EVPN-MPLS E-LAN (ce-b1, ce-b2, custB-colo)"
service vpls "VPLS-200" bgp 1 route-distinguisher "65000:2012"
service vpls "VPLS-200" bgp 1 route-target export "target:65000:200"
service vpls "VPLS-200" bgp 1 route-target import "target:65000:200"
service vpls "VPLS-200" bgp-evpn evi 200
service vpls "VPLS-200" bgp-evpn mpls 1 ecmp 2
service vpls "VPLS-200" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "VPLS-200" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" sap lag-2 description "Cust-B Colo Dual-Homed LACP (ESI-CUSTB-COLO)"
service vpls "VPLS-200" sap lag-2 admin-state enable
service vpls "VPLS-200" stp admin-state disable
service vpls "VPLS-200" admin-state enable
commit
exit all
```

---

### 2. Verify DF election and Type-3 IMET mesh on sr1b & sr1a

Run the following on [sr1b](node:sr1b) (and compare with [sr1a](node:sr1a)):

```text
show service service-using vpls
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 200
show router bgp routes evpn incl-mcast
```

> **Expected:** Exactly ONE of [sr1a](node:sr1a) or [sr1b](node:sr1b) is elected Designated Forwarder (DF) for EVI `200` on `ESI-CUSTB-COLO` while the peer is Non-DF, and Type-3 IMET routes exist for all four `VPLS-200` PEs (`10.255.0.11`, `.12`, `.41`, `.42`).

## 8. Verify full-mesh E-LAN, isolation & ESI failover

Now verify Customer B's full-mesh L2 broadcast domain, EVPN Type-2 MAC learning, strict tenant isolation, live Headend ESI failover, and the automated grading suite.

---

### 1. Test Customer B full-mesh & loopback pings

Ping from [ce-b1](node:ce-b1) to [ce-b2](node:ce-b2) and [custB-colo](node:custB-colo), and from [custB-colo](node:custB-colo) back to both remote CEs:

```sh exec=ce-b1
ping -c 3 10.20.0.12 && ping -c 3 10.20.0.10 && ping -c 3 -I 10.20.11.1 10.20.10.1 && ping -c 3 -I 10.20.11.1 10.20.12.1
```

```sh exec=custB-colo
ping -c 3 -I 10.20.10.1 10.20.11.1 && ping -c 3 -I 10.20.10.1 10.20.12.1
```

> **Expected:** `0% packet loss` on every ping across `10.20.0.0/24` and all three Customer B loopbacks.

---

### 2. Inspect EVPN Type-2 MAC routes, VPLS FDB & ARP table

Check the ARP table on [custB-colo](node:custB-colo) to confirm both remote CEs (`10.20.0.11` and `10.20.0.12`) appear directly on `bond0` with zero Customer A entries:

```sh exec=custB-colo
ip neigh show dev bond0
```

Then SSH into [sr1a](node:sr1a) (or [ixr-b1](node:ixr-b1)) to inspect EVPN Type-2 MAC routes and the live `VPLS-200` FDB:

```text
show router bgp routes evpn mac
show service id 10200 fdb detail
```

> **Expected:** Type-2 MAC routes for Customer B (`65000:2011/2012/2041/2042`) are populated across all four PEs, and `custB-colo` resolves `10.20.0.11` and `10.20.0.12` directly over `bond0`.

---

### 3. Verify strict tenant isolation

Confirm [ce-b1](node:ce-b1) cannot reach Customer A (`10.10.0.11` or `10.10.0.10`):

```sh exec=ce-b1
ping -c 2 -W 1 10.10.0.11 || echo "Isolated as expected"
ping -c 2 -W 1 10.10.0.10 || echo "Isolated as expected"
```

> **Expected:** `ping: sendto: Network unreachable` (no route to Customer A's subnet) — `VPLS-100` (`RT 65000:100`) and `VPLS-200` (`RT 65000:200`) remain strictly isolated at Layer 2.

---

### 4. Live Headend ESI colo failover & recovery

SSH into [sr1a](node:sr1a) and shut both colo ports (`1/1/c3/1` for [custA-colo](node:custA-colo) and `1/1/c4/1` for [custB-colo](node:custB-colo)) to trigger EVPN Type-1 AD-per-ES mass-withdrawal and fast LACP failover to [sr1b](node:sr1b):

```text
configure private
port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable
commit
exit all
```

Wait ~5–10 seconds (for LACP partner timeout), then confirm [custB-colo](node:custB-colo) `bond0` shifted to 1 active link (`eth2` -> [sr1b](node:sr1b)) and remote CEs reach both colo hubs with 0% loss:

```sh exec=custB-colo
cat /proc/net/bonding/bond0 | grep -E "Number of ports|Slave Interface|MII Status"
```

```sh exec=ce-b1
ping -c 3 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-a1
ping -c 3 -I 10.10.11.1 10.10.10.1
```

Finally, re-enable `1/1/c3/1` and `1/1/c4/1` on [sr1a](node:sr1a) to restore full All-Active dual-homing:

```text
configure private
port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable
commit
exit all
```

> **Expected:** Traffic stays at `0% packet loss` during failover via [sr1b](node:sr1b), and re-enabling both ports restores `Number of ports: 2` on both colo routers.

---

### 5. Run the automated completion & failover suite

From a host terminal at the repository root, run the custom verification script included with this lab for full completion and automated failover verification:

```sh
./labs/lab05-evpn-elan/scripts/verify.sh
./labs/lab05-evpn-elan/scripts/verify.sh --failover
```

> **Expected:** All verification checks pass with zero failures. Complete reference configs for [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Destroy (cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --cleanup` from the repository root.
