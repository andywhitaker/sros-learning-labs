---
title: "Lab 5 — Pure L2 EVPN-MPLS E-LAN (Cust-A Reference / Cust-B Build)"
duration: 45m
---

In the last lab (Lab 4), we extended SR-MPLS and point-to-point **EVPN-VPWS (`epipe`)** wires to the remote access PEs, so branch-to-branch traffic ([ce-a1](node:ce-a1)/[ce-a2](node:ce-a2) and [ce-b1](node:ce-b1)/[ce-b2](node:ce-b2)) still had to hairpin through the colo hub ([custA-colo](node:custA-colo) and [custB-colo](node:custB-colo)). In this lab, the SR-ISIS underlay, iBGP EVPN Route Reflectors, and dual-homed LACP ESIs carry over pre-built, and we replace those point-to-point wires with a multipoint **Layer 2 EVPN-MPLS E-LAN (`vpls`)** service so remote branches switch directly PE-to-PE over SR-ISIS on one flat `/24` broadcast domain. **Customer A**'s `VPLS-100` (`10.10.0.0/24`) runs out of the box as a live reference while you build **Customer B**'s `VPLS-200` (`10.20.0.0/24`) across all four PEs and verify All-Active ESI failover.

> **Launching & stopping this lab:** Click **▶ Deploy** on the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --reconfigure` from a **host** terminal at the repository root (inspect with `containerlab inspect -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml`). When finished, click **■ Destroy (cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the six FRR customer routers can be run directly from this guide (or open a container shell via `docker exec -it clab-lab05-evpn-elan-<node> bash` from your host terminal; run `hostname` anytime to check which container you are in, and `exit` to return to your host).

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the underlay & Customer A `VPLS-100` reference**: Verify the pre-built SR-ISIS tunnels, iBGP EVPN sessions, and Customer A's working multipoint `10.10.0.0/24` broadcast domain. *(Steps 2–4)*
- **Configure `VPLS-200` on remote access PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2))**: Replace Lab 4's per-site `epipe` wires with multipoint `vpls "VPLS-200"` (`service-id 10200`, `evi 200`), untagged customer SAPs, and `bgp-evpn mpls` signaling. *(Step 5)*
- **Configure `VPLS-200` on dual-homed headends ([sr1a](node:sr1a), [sr1b](node:sr1b))**: Bind `sap lag-2` (`ESI-CUSTB-COLO`) into `VPLS-200` with `ingress-replication-bum-label true` for All-Active split-horizon. *(Steps 6–7)*
- **Verify EVPN signaling, direct switching & failover**: Inspect Type-2 MAC routes, Type-3 IMET flood lists, and DF election, confirm direct [ce-b1](node:ce-b1) ↔ [ce-b2](node:ce-b2) switching without hub hairpinning, and prove 0%-loss live headend failover. *(Step 8)*

In **Lab 3**, you built dual-headend Active/Active multihoming at the colo site (`sr1a`/`sr1b`), and in **Lab 4** you extended SR-MPLS and point-to-point **EVPN-VPWS (`epipe`)** with ECMP aliasing to the remote access PEs. Because an E-Line (`epipe`) works like a private two-ended wire, branch-to-branch traffic (`ce-b1` <-> `ce-b2`) still had to detour up to the colo hub and back down.

In **Lab 5**, multipoint **EVPN-MPLS E-LAN (`vpls`)** turns the four customer PEs into one shared virtual Ethernet switch on a single flat `/24` LAN (`10.20.0.0/24`), so remote branches talk directly PE-to-PE over SR-ISIS.

### Plain-English primer: how EVPN-MPLS E-LAN works

- **E-Line (`epipe`, Lab 4) vs. multipoint E-LAN (`vpls`, Lab 5)**: An `epipe` connects two endpoints like a point-to-point cable through the hub. A `vpls` connects any number of PEs into one shared flat `/24` LAN — so [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) switch branch-to-branch traffic directly over SR-ISIS while [custB-colo](node:custB-colo) stays dual-homed Active/Active on [sr1a](node:sr1a) and [sr1b](node:sr1b).
- **The 4 EVPN Route Types in BGP (the "phonebook")**:
  - **Type-2 (MAC/IP)**: *"I learned customer MAC `aa:c1:ab:...` on my port — send unicast traffic for it to me using this EVPN service label."* Acts as a shared unicast MAC phonebook across all PEs so frames go straight to the right PE without flooding.
  - **Type-3 (IMET — Inclusive Multicast Ethernet Tag)**: *"I belong to `VPLS-200` — send me a copy of ARPs and broadcasts."* Builds the automatic **Ingress Replication** broadcast/ARP flood list so PEs know who needs broadcast (**BUM**) frames.
  - **Type-1 (EAD — Ethernet Auto-Discovery)**: *"My cable for bundle `ESI-CUSTB-COLO` is UP (allowing Active/Active ECMP), and here is my Split-Horizon label."* Also enables **AD-per-ES mass-withdrawal** on failover so remote PEs immediately stop sending traffic to a failed headend link.
  - **Type-4 (ES — Ethernet Segment)**: *"I have a cable plugged into bundle `ESI-CUSTB-COLO`."* Lets `sr1a` and `sr1b` discover each other on the same dual-homed bundle and run Designated Forwarder election.
- **Designated Forwarder (DF) election & Split-Horizon**: Because [custB-colo](node:custB-colo) plugs one cable into [sr1a](node:sr1a) and one into [sr1b](node:sr1b) (one LACP `bond0` bundle):
  - **DF election (`service-carving-mode auto`)** splits broadcast duty by `EVI mod 2` (after a ~3-second activation timer) so **only one** headend floods broadcasts/ARPs down `lag-2`, preventing duplicate frames.
  - **ESI Split-Horizon (`ingress-replication-bum-label true`)** tags broadcasts sent sideways from `sr1a` to `sr1b` with an ESI MPLS label so `sr1b` recognizes its own bundle and never loops the frame back down `lag-2` — preventing Layer 2 loops without Spanning Tree (STP).
- **SR-ISIS underlay reminder (the "shipping labels", pre-built)**: All six SP routers share a pre-configured MPLS label block (**SRGB**) starting at **`16000`**. Each router's **Node-SID index** adds to `16000` to form its permanent MPLS transport label (`sr1a`: `11` -> **`16011`**, `sr1b`: `12` -> **`16012`**, `ixr-a1`/`a2`: `31`/`32` -> **`16031`**/**`16032`**, `ixr-b1`/`b2`: `41`/`42` -> **`16041`**/**`16042`**). Setting `auto-bind-tunnel ... sr-isis true` wraps every frame in two labels: the outer **SR-ISIS Node-SID** (*"deliver to which PE?"*) + the inner **EVPN label** (*"put inside which VPLS?"*).

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: The entire end-to-end IS-IS + SR-ISIS underlay (`SIDs 16011/12/31/32/41/42`), iBGP EVPN Route Reflection (`AS 65000`), [agg1](node:agg1) jumbo `MTU 9212` underlay switch, `oper-group "CORE-EVPN"`, dual-homed All-Active LACP ESIs (`ESI-CUSTA-COLO` on `lag-1` and `ESI-CUSTB-COLO` on `lag-2`), all six FRR customer routers, and **Customer A's `VPLS-100` (`evi 100`)** on [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), and [ixr-a2](node:ixr-a2).

- **Your hands-on task**: Build **Customer B's `VPLS-200` (`service-id 10200`, `evi 200`, RT `target:65000:200`)** across all four Customer B PEs — [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), and [sr1b](node:sr1b) — then verify EVPN Type-2 MAC learning, Type-3 IMET BUM replication, Designated Forwarder (DF) election on `ESI-CUSTB-COLO`, direct `ce-b1 <-> ce-b2` switching, strict tenant isolation, and live headend ESI failover.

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

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) and confirm all four point-to-point MPLS underlay `mac-vrf` bridges are operational with jumbo `mtu 9212` (ignore the built-in `mgmt` `ip-vrf` row):

```text
show network-instance summary
info from state interface ethernet-1/1 mtu
```

> **Expected:** `mac-vrf-ixr-a1`, `mac-vrf-ixr-a2`, `mac-vrf-ixr-b1`, and `mac-vrf-ixr-b2` are all `enable / up` and `ethernet-1/1` reports `mtu 9212`.

---

### 2. Inspect SR-ISIS, iBGP EVPN & ESIs on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to verify IS-IS Level-2 adjacencies, all six Prefix-SIDs (`16011/12/31/32/41/42`), SR-ISIS tunnels, all five iBGP EVPN sessions, and both All-Active colo ESIs.

**Why we run `environment more false` first:** By default, SR OS pauses long outputs with `Press any key to continue` (pagination), which breaks multi-line copy-pastes. Running `environment more false` disables pagination for your current SSH session only.

```text
environment more false
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment
show service oper-group "CORE-EVPN"
```

**What to look for:**
- **`show router isis adjacency`, `prefix-sids` & `tunnel-table`:** Confirm 3 IS-IS L2 adjacencies are `Up`. In `prefix-sids`, you will see SID indexes `11`, `12`, `31`, `32`, `41`, `42` — SR OS adds these to the pre-configured SRGB base (`16000`), producing MPLS Node-SID labels **`16011`**..**`16042`**. In `tunnel-table`, SR OS lists 3 local metric-`0` next-hop entries (`10.0.11.1/32`, `.101.1/32`, `.201.1/32`) alongside the 5 remote PE loopback tunnels (`10.255.0.12/32`..`.42/32`).
- **`show router bgp summary family evpn`:** Skip the block of zero-counter stats at the top and look at the **`BGP EVPN Summary`** table at the bottom — confirm all 5 neighbors (`AS 65000`) show live `Recv/Actv/Sent` counts rather than `Connect`/`Active`.
- **`show service system bgp-evpn ethernet-segment` & `oper-group "CORE-EVPN"`:** Confirm both `ESI-CUSTA-COLO` and `ESI-CUSTB-COLO` show `Enabled / Up`, and `CORE-EVPN` shows `Oper Status : up`.

> **Expected:** 3 IS-IS L2 adjacencies `Up`, all 6 Prefix-SIDs present (indexes `11`–`42` -> MPLS `16011`–`16042`), 5 SR-ISIS remote tunnels, 5 iBGP EVPN sessions Established, `CORE-EVPN` `up`, and both `ESI-CUSTA-COLO` & `ESI-CUSTB-COLO` `Enabled / Up`.

---

### 3. Test Customer A direct E-LAN reachability

Ping directly from [ce-a1](node:ce-a1) to [ce-a2](node:ce-a2) (`10.10.0.12`), [custA-colo](node:custA-colo) (`10.10.0.10`), and loopback-to-loopback (`10.10.11.1` -> `10.10.12.1`). Running these pings first populates Customer A's MAC addresses across the EVPN fabric so you can inspect them on [ixr-a1](node:ixr-a1) next *(Linux `ping` flags: `-c 3` = 3 packets, `-W 2` = 2s timeout per reply, `-I 10.10.11.1` = source from loopback instead of `eth1`)*:

```sh exec=ce-a1
ping -c 3 -W 2 10.10.0.12 && ping -c 3 -W 2 10.10.0.10 && ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** All three pings succeed with `0% packet loss`, proving Customer A's flat `10.10.0.0/24` L2 broadcast domain is live.

---

### 4. Inspect the working VPLS-100 reference on ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to view the exact `vpls` syntax you will replicate for Customer B, along with live EVPN Type-3 IMET and Type-2 MAC routes populated by the pings above. Running `admin show configuration` by itself displays the router's full configuration; adding `/configure service` scopes the output to just that section of the configuration tree *(we also include `environment more false` first because this is a fresh SSH session on `ixr-a1`)*:

```text
environment more false
admin show configuration /configure service
show service id 10100 fdb detail
show router bgp routes evpn incl-mcast
show router bgp routes evpn mac
```

> **Expected:** `VPLS-100` (`service-id 10100`, `evi 100`) is active with `sr-isis` auto-bind-tunnel, Type-3 IMET entries for `sr1a`/`sr1b`/`ixr-a2`, and learned MACs in the FDB.

## 4. Confirm Customer B baseline is ready

Customer B's FRR endpoints ([custB-colo](node:custB-colo), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)), dual-homed LACP `bond0`, `lag-2`, `ESI-CUSTB-COLO`, and underlay/iBGP sessions are already running — only `VPLS-200` is missing.

> [!NOTE]
> **Customer routers run as Linux containers:** To keep lab CPU and RAM usage low, the customer CE and colo routers (`ce-*`, `cust*-colo`) run as lightweight **FRR Linux containers** rather than full router VMs. That is why you inspect them with standard Linux commands (`ip -br addr show` = brief interface IP list; `/proc/net/bonding/bond0` = Linux's live LACP status file, like `show lag` on a router; `ip neigh` = Linux's ARP table) instead of a vendor router CLI.

---

### 1. Verify custB-colo LACP bond0 is already active

Inspect [custB-colo](node:custB-colo)'s brief interface IPs (`ip -br addr show`) and the top 24 summary lines (`head -n 24`) of its live LACP bond status:

```sh exec=custB-colo
ip -br addr show
```

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** `lo` (`10.20.10.1/32` — `UNKNOWN` is normal on Linux) and `bond0` (`10.20.0.10/24`) exist (ignore management `eth0` and IPv6 `fe80::` entries; `eth1`/`eth2` have no IPs because they are L2 members of `bond0`). Under `Active Aggregator Info:`, `802.3ad`, `MII Status: up`, `Number of ports: 2`, and `Partner Mac Address: 00:00:00:00:00:22` confirm both uplinks (`sr1a` + `sr1b`) are already bundled.

---

### 2. Confirm Customer B pings fail before VPLS-200

Try pinging [ce-b2](node:ce-b2) and [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1) (`-c 2 -W 1` = 2 packets, 1s timeout so it fails fast):

```sh exec=ce-b1
ping -c 2 -W 1 10.20.0.12 || echo "Blocked as expected (no VPLS-200 yet)"
ping -c 2 -W 1 10.20.0.10 || echo "Blocked as expected (no VPLS-200 yet)"
```

> **Expected:** `100% packet loss` on both pings because `VPLS-200` does not exist yet on [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), [sr1a](node:sr1a), or [sr1b](node:sr1b).

---

### 3. Confirm VPLS-200 is absent on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm its SR-ISIS underlay and iBGP EVPN sessions are up, port `1/1/c2/1` is up, and no `vpls` service exists yet *(we include `environment more false` first so the ~95-line `show port 1/1/c2/1` output doesn't pause at `Press any key to continue` and cut off `show service service-using vpls`)*:

```text
environment more false
show router bgp summary family evpn
show port 1/1/c2/1
show service service-using vpls
```

> **Expected:** 2 iBGP EVPN sessions Established (`10.255.0.11`, `10.255.0.12` — seeing `0/0/0` is normal because SR OS automatically discards Customer A's `target:65000:100` routes when no local service imports that Route Target), port `1/1/c2/1` `up` (`access` / `null`, near the top of the `show port` output), and `show service service-using vpls` returns `No Matching Entries`.

---

### 4. Optional: run baseline verification from host

From a **host** terminal at the repository root (not inside a container shell), you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab05-evpn-elan/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A `VPLS-100` is live and Customer B `VPLS-200` is cleanly absent.

## 5. Configure VPLS-200 on remote PEs (ixr-b1 & ixr-b2)

First, build `vpls "VPLS-200"` (`service-id 10200`, `evi 200`, RT `target:65000:200`) on the two remote 7250 IXR-e2n access PEs ([ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2)). *(Note: `service-id 10200` is a local SR OS ID chosen in the `10xxx` range so it won't collide with Lab 6's L3 `VPRN-200` using `service-id 200`; BGP matches all four PEs using `evi 200` and `target:65000:200`.)* Each VPLS block has three simple parts:
- **`bgp 1`**: Sets the unique per-PE **Route Distinguisher (`RD`)** (`65000:2041` on `ixr-b1`, `65000:2042` on `ixr-b2`) so routers don't overwrite each other's BGP routes, and the shared **Route Target (`RT`)** (`target:65000:200`) that joins all four Customer B PEs and isolates Customer A (`target:65000:100`).
- **`bgp-evpn`**: Joins `evi 200` and enables `auto-bind-tunnel ... sr-isis true` (`ecmp 2`) so Type-3 IMET and Type-2 MAC routes automatically use the pre-built SR-ISIS MPLS tunnels.
- **`sap 1/1/c2/1`** + **`stp admin-state disable`**: Attaches the untagged CE port and turns off legacy Spanning Tree since EVPN prevents loops natively.

*(Optional: Compare with Customer A's live service on [ixr-a1](node:ixr-a1) via `admin show configuration /configure service vpls "VPLS-100"`.)*

---

### 1. Apply VPLS-200 on ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin` — confirm your prompt says `A:admin@ixr-b1#`) and commit `VPLS-200`:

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

SSH into [ixr-b2](node:ixr-b2) (`admin` / `admin` — confirm your prompt says `A:admin@ixr-b2#`) and mirror `VPLS-200` *(only the per-PE Route Distinguisher `65000:2042` and Site 2 descriptions differ from `ixr-b1`)*:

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

Even before [sr1a](node:sr1a) and [sr1b](node:sr1b) join `VPLS-200`, [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2) can already talk directly PE-to-PE across SR-ISIS! **Type-3 IMET** routes let `ixr-b1` and `ixr-b2` discover each other to deliver the initial ARP broadcast, and once each PE sees its local CE's MAC, BGP **Type-2 MAC/IP** routes advertise it across the fabric so unicast traffic switches straight over SR-ISIS without flooding. Test from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.12 && ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

And inspect `VPLS-200` on [ixr-b1](node:ixr-b1) *(note: `show service service-using vpls` filters to VPLS rows only; without `vpls`, SR OS also prints two harmless built-in `_tmnx_Internal*` rows)*:

```text
show service service-using vpls
show service id 10200 fdb detail
```

> **Expected:** `0% packet loss` directly between [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2) without touching [custB-colo](node:custB-colo), and `ixr-b1` shows `ce-b2`'s MAC learned via `mpls-1: 10.255.0.42:...` (`Evpn` over `isis:...`).

## 6. Configure VPLS-200 on Headend PE sr1a

Now bring [custB-colo](node:custB-colo) into `VPLS-200` starting on [sr1a](node:sr1a). Compared to `ixr-b1`, a dual-homed headend PE changes only two multihoming settings (plus its unique RD `65000:2011`):
- **`sap lag-2` (untagged, no `:VLAN`)**: Binds the pre-configured 802.3ad LACP bundle (`ESI-CUSTB-COLO`) instead of a single physical port. Because Customer B now uses one untagged flat `/24` on `bond0` (instead of VLAN `11`/`12` subinterfaces as in Labs 3–4), `lag-2` uses `encap-type null` and binds as bare `sap lag-2` *(SR OS note: you configure `sap lag-2`, whereas classic `show` commands take just the number: `show lag 2`)*.
- **`ingress-replication-bum-label true`**: Tags flooded broadcasts with an **ESI Split-Horizon MPLS label** so if [custB-colo](node:custB-colo) sends a broadcast to [sr1a](node:sr1a), [sr1b](node:sr1b) recognizes its own ESI label and never loops that frame back down `lag-2`.

*(Optional: Run `admin show configuration /configure service vpls "VPLS-100"` on `sr1a` first to inspect Customer A's live headend service.)*

---

### 1. Apply VPLS-200 on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm your prompt says `A:admin@sr1a#`) and commit `VPLS-200` (RD `65000:2011`, `sap lag-2`):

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

Check service status and `ESI-CUSTB-COLO` association on [sr1a](node:sr1a) *(we include `environment more false` in case this is a fresh SSH session so `show service id 10200 base` prints cleanly without pausing)*:

```text
environment more false
show service service-using vpls
show service id 10200 base
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 200
```

> **Expected:** Both `10100` (`VPLS-100`) and `10200` (`VPLS-200`) are `Up/Up` on [sr1a](node:sr1a), and `sr1a` is currently the sole candidate (`10.255.0.11`) for EVI `200` on `ESI-CUSTB-COLO`. *(Right after committing Step 6.1, `Actv Timer Rem` counts down from `3` to `0` before `DF` transitions to `yes`.)*

## 7. Configure VPLS-200 on Headend PE sr1b

Complete dual-homed All-Active EVPN multihoming for Customer B by adding `VPLS-200` on [sr1b](node:sr1b) (RD `65000:2012`, `sap lag-2`). Once committed, [sr1a](node:sr1a) and [sr1b](node:sr1b) automatically run **Designated Forwarder (DF) election** (`service-carving-mode auto` / `EVI mod 2`, after a ~3-second activation timer) for `evi 200` so only **one** headend PE floods BUM traffic down `lag-2` onto `bond0`, while both PEs advertise Type-1 AD-per-EVI aliasing routes so [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2) can load-balance unicast across both headends.

---

### 1. Apply VPLS-200 on sr1b

SSH into [sr1b](node:sr1b) (`admin` / `admin` — confirm your prompt says `A:admin@sr1b#`) and commit `VPLS-200` *(only one line differs from `sr1a`: `route-distinguisher "65000:2012"`)*:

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

### 2. Verify DF election and Type-3 IMET mesh on sr1b

Run the following on [sr1b](node:sr1b) *(we include `environment more false` first to disable pagination on `sr1b` so these multi-line outputs print without pausing)*:

```text
environment more false
show service service-using vpls
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 200
show router bgp routes evpn incl-mcast
```

> **Expected:** Both `10100` (`VPLS-100`) and `10200` (`VPLS-200`) are `Up/Up`; on `sr1b`, `ESI-CUSTB-COLO` EVI `200` prints `DF: no` (even `200 mod 2 = 0` elects `sr1a` `10.255.0.11` as `DF: yes`) with both `10.255.0.11` and `10.255.0.12` under `DF Candidates`; and `incl-mcast` shows `Routes : 10` (received Type-3 IMET routes from `sr1a` `65000:2011` plus direct `u*>i` and RR-reflected `*i` pairs from `ixr-b1`/`ixr-b2` alongside Customer A — `sr1b`'s own local route isn't printed in received BGP routes). *(If `Actv Timer Rem` is non-zero right after committing Step 7.1, wait ~3 seconds and re-run.)*
>
> **Quick fixes if something looks off:** Pasted on the wrong router? Run `discard` before `commit`, or `rollback 1` + `commit` after (or fix just the `route-distinguisher` line: `:2041` on `ixr-b1`, `:2042` on `ixr-b2`, `:2011` on `sr1a`, `:2012` on `sr1b`). `VPLS-200` shows `Down` or missing remote peers? Check `evi 200`, `target:65000:200` (both `export` and `import`), `bgp-evpn mpls 1 admin-state enable`, and `sap ... admin-state enable`. Only `1` DF Candidate? Verify `VPLS-200` is enabled on both `sr1a` and `sr1b` with `sap lag-2` and `ingress-replication-bum-label true`.

## 8. Verify full-mesh E-LAN, isolation & ESI failover

First confirm Customer B has full-mesh switching (and zero reachability to Customer A) and capture a healthy **"before"** snapshot of `custB-colo`'s ARP table and `sr1a`'s EVPN MAC/FDB state. Then shut `sr1a`'s colo ports to watch EVPN Type-1 AD-per-ES mass-withdrawal and LACP keep traffic running at `0%` loss via `sr1b`, restore both ports, and run the automated grading script.

| Phase | What happens | What you'll see in CLI | Traffic path & result |
| --- | --- | --- | --- |
| **1. Before — Healthy (2/2)** | Both colo cables are up (`sr1a` + `sr1b`) | `sr1a`: `ESI-CUSTA/B-COLO: Up`, `custB-colo` MAC on local `sap:lag-2`<br>`custB-colo`: `bond0` has **2 of 2** ports, clean ARP for `.11`/`.12` | Full-mesh flat `10.20.0.0/24` (`0%` loss), direct `ce-b1 <-> ce-b2`, Customer A blocked. |
| **2. During — `sr1a` colo ports shut** | Task 8.3 shuts `sr1a 1/1/c3/1` & `1/1/c4/1`; Task 8.4 tests live failover | `sr1a`: both ESIs **`Down`**, `custB-colo` MAC shifts to remote EVPN via `sr1b`<br>`custB-colo`: `bond0` has **1 of 2** (`eth2` -> `sr1b`) | Type-1 AD-per-ES mass-withdrawal + fast LACP shift all colo traffic to `sr1b` (`0%` loss). |
| **3. After — Restored (2/2)** | Task 8.5 re-enables `sr1a 1/1/c3/1` & `1/1/c4/1` | `sr1a`: both ESIs back **`Up`**<br>`custB-colo`: `bond0` back to **2 of 2** | Normal dual-active ECMP forwarding resumes cleanly. |

---

### 1. Test Customer B full-mesh pings & strict tenant isolation

From [ce-b1](node:ce-b1), ping [ce-b2](node:ce-b2), [custB-colo](node:custB-colo), and their loopbacks, then confirm [ce-b1](node:ce-b1) cannot reach Customer A (`10.10.0.11` or `10.10.0.10`). Also ping both remote loopbacks from [custB-colo](node:custB-colo):

```sh exec=ce-b1
ping -c 3 -W 2 10.20.0.12 && ping -c 3 -W 2 10.20.0.10 && ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1 && ping -c 3 -W 2 -I 10.20.10.1 10.20.12.1
```

```sh exec=ce-b1
ping -c 2 -W 1 10.10.0.11 || echo "Isolated as expected"
ping -c 2 -W 1 10.10.0.10 || echo "Isolated as expected"
```

> **Expected:** `0% packet loss` on every Customer B ping across `10.20.0.0/24` and all three Customer B loopbacks, while Customer A pings fail immediately (`Network unreachable` — `VPLS-100` and `VPLS-200` stay strictly isolated via separate Route Targets).

---

### 2. Capture healthy "before" snapshot (ARP, Type-2 MACs & FDB)

Check Linux's ARP table (`ip neigh show dev bond0`) on [custB-colo](node:custB-colo) to confirm both remote CEs (`10.20.0.11` and `10.20.0.12`) resolve directly on `bond0` with zero Customer A entries:

```sh exec=custB-colo
ip neigh show dev bond0
```

Then SSH into [sr1a](node:sr1a) (`admin` / `admin`) to capture the healthy **"before"** EVPN Type-2 MAC routes, `VPLS-200` FDB, and ESI states *(we include `environment more false` first in case this is a fresh SSH session)*:

```text
environment more false
show router bgp routes evpn mac
show service id 10200 fdb detail
show service system bgp-evpn ethernet-segment
```

> **Expected:** `custB-colo` resolves only `10.20.0.11` and `10.20.0.12` on `bond0`. On `sr1a`, Type-2 MAC routes exist for Customer B (`65000:2012/2041/2042`), `show service id 10200 fdb detail` shows `custB-colo`'s MAC on local `sap:lag-2` while `ce-b1`/`ce-b2` point to `mpls-1: 10.255.0.41/42:...` (`Evpn`), and both ESIs are `Enabled / Up`.

---

### 3. Shut sr1a colo ports to trigger ESI failover

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) and shut both colo ports (`1/1/c3/1` for [custA-colo](node:custA-colo) and `1/1/c4/1` for [custB-colo](node:custB-colo)) to trigger EVPN Type-1 AD-per-ES mass-withdrawal and fast LACP failover to [sr1b](node:sr1b):

```text
configure private
port 1/1/c3/1 admin-state disable
port 1/1/c4/1 admin-state disable
commit
exit all
show service system bgp-evpn ethernet-segment
```

> **Expected:** Both `ESI-CUSTA-COLO` and `ESI-CUSTB-COLO` transition to `Oper State: Down` on `sr1a`, and `sr1a` immediately withdraws its Type-1/Type-4 routes for both bundles.

---

### 4. Wait, prove 0% loss & inspect live failover during the outage

**Wait ~5–10 seconds** after shutting the ports so Linux's fast LACP timer drops `eth1` cleanly (pinging mid-timeout can drop 1–2 packets). Then verify all three sides while the ports are still shut:

```sh exec=custB-colo
cat /proc/net/bonding/bond0
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

And on [sr1a](node:sr1a), re-check `VPLS-200`'s FDB during the outage to visibly prove `custB-colo`'s MAC moved off local `sap:lag-2`:

```text
show service id 10200 fdb detail
```

> **Expected:** `custB-colo` stays `MII Status: up` with `Number of ports: 1` (`eth2` keeps partner `00:00:00:00:00:22` while `eth1` drops to `00:00:00:00:00:00`), both Customer B and Customer A pings pass with `0% packet loss`, and `sr1a`'s `VPLS-200` FDB shows `custB-colo`'s MAC shifted from local `sap:lag-2` (Task 8.2) to `eES: 01:00:00:00:00:02:00:00:02:00` (`Evpn`). (`eES:` stands for *EVPN Ethernet Segment*: instead of tying the MAC to one router IP, SR OS points it to the shared Ethernet Segment, which automatically sends traffic to whichever headend still has a working cable — now only `sr1b`, `10.255.0.12`.)

---

### 5. Restore sr1a colo ports & confirm recovery

Re-enable `1/1/c3/1` and `1/1/c4/1` on [sr1a](node:sr1a) (confirm prompt `A:admin@sr1a#`):

```text
configure private
port 1/1/c3/1 admin-state enable
port 1/1/c4/1 admin-state enable
commit
exit all
```

**Wait ~3–5 seconds** for LACP to re-sync (checking immediately after `commit` can briefly still show `Down`), then confirm both ESIs return to `Enabled / Up` on [sr1a](node:sr1a) and [custB-colo](node:custB-colo)'s `bond0` returns to 2 of 2 active links:

```text
show service system bgp-evpn ethernet-segment
```

```sh exec=custB-colo
head -n 24 /proc/net/bonding/bond0
```

> **Expected:** Both `ESI-CUSTA-COLO` and `ESI-CUSTB-COLO` return to `Enabled / Up` on `sr1a`, and `custB-colo` restores to `Number of ports: 2`.

---

### 6. Run the automated verification suite & tear down

From a **host** terminal at the repository root (not inside a container shell), run the custom verification script included with this lab. Passing `--failover` runs all 99 completion checks *plus* the 13 automated `sr1a` colo failover & recovery checks (112 total) in one pass (omit `--failover` to skip the outage test):

```sh
./labs/lab05-evpn-elan/scripts/verify.sh --failover
```

> **Expected:** All 112 verification checks pass (`Passed: 112`, `Failed: 0`). Complete reference configs for [sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/`.

> **Cleaning up:** When finished, click **■ Destroy (cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --cleanup` from the repository root.
