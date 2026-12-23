---
title: "Lab 1 — Basic L2 VPWS (Epipe) to Colocated Customer Trunks"
duration: 30m
---

In the last lab (Lab 0), we learned Nokia SR OS MD-CLI fundamentals, port breakouts, IS-IS, and a single local `vprn` service on a 3-node topology. In this lab, we move into our full 12-node multi-tenant service-provider topology and build **basic Layer 2 VPWS (`epipe`) services with VLAN translation** — connecting remote customer branches to their colocated hub routers with zero IGP, MPLS, or BGP control plane required. Two enterprise tenants share this network: **Customer A** is pre-configured as a live working reference, and you will provision **Customer B** end to end on [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2), and [sr1a](node:sr1a) so both customers can independently reuse VLANs `11` and `12` without colliding.

> **Launching & stopping this lab:** Click the **▶ Play (Deploy)** button on the VS Code Containerlab Topology View toolbar to deploy the topology (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --reconfigure` from the repository root (inspect management IPs with `containerlab inspect -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml`). **Wait ~30–60 seconds after deploy** for all 5 SR OS routers to finish booting before connecting or running checks. When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the FRR customer routers ([ce-a1](node:ce-a1), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)) can still be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect a live reference**: Trace Customer A's working circuits across [ixr-a1](node:ixr-a1), [agg1](node:agg1), and [sr1a](node:sr1a) to see how the service is built. *(Steps 2–4)*
- **Provision Customer B's access PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2))**: Break out 1G ports and bridge each branch CE to the aggregation network using local untagged `epipe` wires. *(Steps 5–6)*
- **Build VLAN-translating headend Epipes ([sr1a](node:sr1a))**: Map provider outer VLANs `201` and `202` to Customer B's hub VLANs `11` and `12` on port `1/1/c3/1`. *(Step 7)*
- **Verify forwarding, isolation, and VLAN swap**: Confirm [ce-b1](node:ce-b1) ↔ [custB-colo](node:custB-colo) ↔ [ce-b2](node:ce-b2) reachability, prove Customer A and Customer B stay isolated, and capture packets on both sides of [sr1a](node:sr1a) to watch VLAN translation on the wire. *(Step 8)*

An `epipe` behaves like a point-to-point Ethernet cable between two **Service Access Points (SAPs)**, forwarding frames directly from one port/VLAN to the other with no MAC learning or IP routing. Each remote CE sends untagged Ethernet frames into an SP-owned Nokia 7250 IXR-e2n access PE ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)). The aggregation switch ([agg1](node:agg1)) stamps a unique SP outer VLAN (`101`, `102`, `201`, `202`) on each circuit northbound.

On [sr1a](node:sr1a), each `epipe` translates the SP outer VLAN into the customer's own chosen trunk VLAN (`11` for Site 1, `12` for Site 2) on that customer's colocated handoff port — so both customers independently reuse VLANs `11` and `12` without colliding.

---

### What is pre-configured vs. what you will build

- **Already working (live reference)**: All of Customer A ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [sr1a](node:sr1a) Epipes `101` & `102`, [custA-colo](node:custA-colo)), the entire aggregation switch [agg1](node:agg1), all Customer B customer-side FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), and the physical dot1q trunk port `1/1/c3/1` on [sr1a](node:sr1a).

- **Your hands-on task**: Provision Customer B across the SP PE routers — configure breakout ports and local access `epipe` services from scratch on [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2), then build the VLAN-translating `epipe` services (`201` and `202`) on [sr1a](node:sr1a).

## 2. Trace the packet walk & VLAN map

Follow how a loopback-to-loopback ping moves from [ce-a1](node:ce-a1) (`10.10.11.1`) to [ce-a2](node:ce-a2) (`10.10.12.1`) via [custA-colo](node:custA-colo):

1. [ce-a1](node:ce-a1) (customer router) sends an **untagged** Ethernet frame out `eth1` (`10.10.1.2/30`) toward its default gateway `10.10.1.1` on the [custA-colo](node:custA-colo) router.

2. [ixr-a1](node:ixr-a1) (provider router on customer's premises) bridges the frame transparently at Layer 2 through local `epipe "CUST-A-ACCESS"` (ID `100`: `sap 1/1/c2/1` <-> `sap 1/1/c1/1`) across the provider access circuit to [agg1](node:agg1).

3. [agg1](node:agg1) receives the untagged frame on `ethernet-1/2.0`, forwards it across `mac-vrf-custA-site1` to `ethernet-1/1.101`, and **pushes SP outer VLAN 101**.

4. [sr1a](node:sr1a) receives VLAN `101` on `sap 1/1/c1/1:101` in `epipe "CUST-A-SITE1"` (ID `101`), **strips VLAN 101 and pushes VLAN 11**, and transmits out `sap 1/1/c2/1:11` to [custA-colo](node:custA-colo).

   > **Note (VLAN swap vs. preservation):** Alternatively, we could have designed this service to preserve the incoming VLAN tag unchanged (for example, by using matching dot1q VLAN IDs on both SAPs or a transparent `:*` / `null` wire). In this lab, we intentionally swap tags (`101 -> 11` and `201 -> 11`) to demonstrate SR OS's VLAN translation capability.

5. [custA-colo](node:custA-colo) routes the packet at Layer 3 from `eth1.11` out `eth1.12` tagged **VLAN 12**.

6. [sr1a](node:sr1a) matches `sap 1/1/c2/1:12` in `epipe "CUST-A-SITE2"` (ID `102`), **swaps VLAN 12 -> 102**, and sends it down through [agg1](node:agg1) (`mac-vrf-custA-site2`, pops `102`) and [ixr-a2](node:ixr-a2) to [ce-a2](node:ce-a2).

Customer B follows the exact same architecture with SP outer VLANs `201`/`202` and `sr1a` colo handoff port `1/1/c3/1`.

---

### Addressing and VLAN cheat sheet

| Customer | Remote CE | CE Transit / Loopback | SP Access PE | `agg1` Port & MAC-VRF | SP Outer VLAN | `sr1a` Epipe | Colo Trunk SAP & IP | Status |
|---|---|---|---|---|---|---|---|---|
| **Cust-A** | [ce-a1](node:ce-a1) | `10.10.1.2/30` · `10.10.11.1/32` | [ixr-a1](node:ixr-a1) (`100`) | `e1-2.0` (`mac-vrf-custA-site1`) | `101` | `101` (`CUST-A-SITE1`) | `c2/1:11` -> [custA-colo](node:custA-colo) `10.10.1.1/30` | Pre-configured |
| **Cust-A** | [ce-a2](node:ce-a2) | `10.10.2.2/30` · `10.10.12.1/32` | [ixr-a2](node:ixr-a2) (`100`) | `e1-3.0` (`mac-vrf-custA-site2`) | `102` | `102` (`CUST-A-SITE2`) | `c2/1:12` -> [custA-colo](node:custA-colo) `10.10.2.1/30` | Pre-configured |
| **Cust-B** | [ce-b1](node:ce-b1) | `10.20.1.2/30` · `10.20.11.1/32` | [ixr-b1](node:ixr-b1) (`200`) | `e1-4.0` (`mac-vrf-custB-site1`) | `201` | `201` (`CUST-B-SITE1`) | `c3/1:11` -> [custB-colo](node:custB-colo) `10.20.1.1/30` | **You build** |
| **Cust-B** | [ce-b2](node:ce-b2) | `10.20.2.2/30` · `10.20.12.1/32` | [ixr-b2](node:ixr-b2) (`200`) | `e1-5.0` (`mac-vrf-custB-site2`) | `202` | `202` (`CUST-B-SITE2`) | `c3/1:12` -> [custB-colo](node:custB-colo) `10.20.2.1/30` | **You build** |

## 3. Verify Customer A as a working reference

Before configuring Customer B, verify that Customer A is working end-to-end and inspect its PE configuration as a live blueprint.

---

### 1. Ping across Customer A

Ping from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) to [custA-colo](node:custA-colo) (`10.10.10.1`) and across [custA-colo](node:custA-colo) to [ce-a2](node:ce-a2) (`10.10.12.1`) *(Linux flags: `-c 3` = 3 pings, `-W 2` = 2-second timeout, `-I` = source IP)*:

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

> **Expected:** Both pings succeed with `0% packet loss`, proving Customer A's hub-and-spoke path is live.

---

### 2. Inspect agg1

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) to confirm all four point-to-point `mac-vrf` instances (`mac-vrf-custA-site1/2` and `mac-vrf-custB-site1/2`) and trunk VLANs `101`, `102`, `201`, and `202` are already in place:

```text
show network-instance summary
show interface ethernet-1/1
```

> **Expected:** All four `mac-vrf` instances are configured (`mac-vrf-custA-site1/2` are `up`; Customer B's southbound links `ethernet-1/4` and `ethernet-1/5` come `up` once you configure `ixr-b1` and `ixr-b2` in Steps 5–6), and `ethernet-1/1` shows subinterfaces `.101`, `.102`, `.201`, and `.202` operational.

---

### 3. Inspect ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to see how a finished access PE is structured — two `c1-1g` breakout connectors, two `mode access` / `encap-type null` ports, and a local `epipe`:

```text
environment more false
admin show configuration /configure service
show port 1/1/c2/1
show service id "CUST-A-ACCESS" base
show service sap-using
```

**What to look for:**
- **`admin show configuration /configure service`:** Prints only the compact `epipe "CUST-A-ACCESS"` (`service-id 100`) stanza bridging `sap 1/1/c2/1` (`ce-a1`) and `sap 1/1/c1/1` (`agg1`), instead of dumping the whole router config.
- **`show port 1/1/c2/1`:** In the top summary block, check `Oper State : up`, `Configured Mode : access`, and `Encap Type : null` (ignore the lower transceiver and counter lines).
- **`show service id "CUST-A-ACCESS" base` & `show service sap-using`:** Confirm local `Epipe` `100` (`CUST-A-ACCESS`) and both SAPs (`1/1/c1/1`, `1/1/c2/1`) are `Up / Up`.

> **Expected:** Local `epipe "CUST-A-ACCESS"` (ID `100`) is active with both `1/1/c1/1` and `1/1/c2/1` SAPs `Up/Up` — `base` displays the service name alongside ID `100`, while `sap-using` lists all SAPs by numeric `SvcId`.

---

### 4. Inspect sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to inspect Customer A's working Epipes (`101` and `102`) and confirm port `1/1/c3/1` (toward [custB-colo](node:custB-colo)) is ready:

```text
environment more false
admin show configuration /configure service
show port 1/1/c3/1
show service service-using
```

**What to look for:**
- **`admin show configuration /configure service`:** Prints only Customer A's two `epipe` blocks (`101` `CUST-A-SITE1` and `102` `CUST-A-SITE2`) showing the dot1q VLAN swap SAP pairs (`1/1/c1/1:101` <-> `1/1/c2/1:11`, `1/1/c1/1:102` <-> `1/1/c2/1:12`).
- **`show port 1/1/c3/1`:** In the top summary block, confirm `Oper State : up`, `Configured Mode : access`, and `Encap Type : 802.1q` (the operational display name for config `encap-type dot1q`, ready for Customer B's colo SAPs; ignore the lower transceiver and counter lines).
- **`show service service-using`:** Confirm Epipes `101` and `102` are `Up / Up` (ignore any built-in `_tmnx_Internal*` rows).

> **Expected:** Epipes `101` and `102` are `Up/Up`, and port `1/1/c3/1` is already up in `dot1q` access mode.

## 4. Confirm Customer B is currently unconfigured

In this lab, the customer routers are represented by FRR Linux containers (accessed via **Shell** rather than SSH). Customer B's customer routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)) already have their IPs and VLAN subinterfaces configured, so traffic will flow immediately once you provision the SP PE nodes.

---

### 1. Check custB-colo interfaces

Verify Linux host [custB-colo](node:custB-colo) already has `eth1.11` (`10.20.1.1/30`), `eth1.12` (`10.20.2.1/30`), and loopback `10.20.10.1/32` using `ip -br addr show` *(Linux's compact 1-line-per-interface table, similar to the SR OS command `show router interface` or on some routers `show ip interface brief`)*:

```sh exec=custB-colo
ip -br addr show
```

> **Expected:** `lo`, `eth1.11`, and `eth1.12` are up with the Customer B IP addresses listed above.

---

### 2. Confirm Customer B ping fails

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 10.20.1.1
```

> **Expected:** `100% packet loss` — [ixr-b1](node:ixr-b1) and [sr1a](node:sr1a) have no Customer B services configured yet.

---

### 3. Inspect unconfigured ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm it only has its system name configured (`card 1` / `mda 1` are auto-provisioned by Containerlab, with no access ports or services yet):

```text
show card
show service service-using
```

> **Expected:** Card/MDA are provisioned and `show service service-using` returns `No Matching Entries`.

---

### 4. Optional: run baseline check from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with a custom script we've included in this lab *(requires `sshpass` and host `tcpdump`; Section 6 uses `sudo nsenter` and may prompt for your Linux password)*:

```sh
./labs/lab01-vpws-basic/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A is healthy and Customer B is clean.

## 5. Configure access PE ixr-b1

Open an SSH session to [ixr-b1](node:ixr-b1) (`admin` / `admin`). You will configure two pieces here:

1. **Break out and enable both 1G SFP access ports**: `1/1/c1` (`1/1/c1/1` northbound to `agg1:e1-4`) and `1/1/c2` (`1/1/c2/1` southbound to `ce-b1:eth1`), using `mode access`, `encap-type null`, and `autonegotiate false` for untagged virtual 1G links.

2. **Cross-connect them in local `epipe "CUST-B-ACCESS"` (`service-id 200`)**: A pure Layer 2 wire between `sap 1/1/c2/1` and `sap 1/1/c1/1` with no IP routing on the access PE.

---

### 1. Apply configuration

Paste the following configuration block into [ixr-b1](node:ixr-b1) *(SR OS MD-CLI accepts both the nested `{ }` blocks from Lab 0 and the flat single-line commands below — both produce the exact same configuration)*:

```text
configure private
port 1/1/c1 description "1G SFP connector northbound to agg1:e1-4"
port 1/1/c1 connector breakout c1-1g
port 1/1/c1 admin-state enable
port 1/1/c1/1 description "Northbound pure L2 uplink to agg1:e1-4 (untagged -> VLAN 201)"
port 1/1/c1/1 ethernet mode access
port 1/1/c1/1 ethernet encap-type null
port 1/1/c1/1 ethernet autonegotiate false
port 1/1/c1/1 admin-state enable
port 1/1/c2 description "1G SFP connector southbound to ce-b1:eth1"
port 1/1/c2 connector breakout c1-1g
port 1/1/c2 admin-state enable
port 1/1/c2/1 description "Southbound pure L2 UNI handoff to ce-b1:eth1 (untagged)"
port 1/1/c2/1 ethernet mode access
port 1/1/c2/1 ethernet encap-type null
port 1/1/c2/1 ethernet autonegotiate false
port 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" customer "1"
service epipe "CUST-B-ACCESS" service-id 200
service epipe "CUST-B-ACCESS" description "SP Access PE L2 wire (ce-b1:eth1 <-> agg1:e1-4)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 description "Southbound untagged UNI to ce-b1"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 description "Northbound untagged uplink to agg1:e1-4"
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 admin-state enable
service epipe "CUST-B-ACCESS" admin-state enable
commit
exit all
```

---

### 2. Verify on ixr-b1

Check both ports, the service base, and SAP status on [ixr-b1](node:ixr-b1):

```text
environment more false
show port 1/1/c1/1
show port 1/1/c2/1
show service id 200 base
show service sap-using
```

> **Expected:** Ports `1/1/c1/1` and `1/1/c2/1`, service `200`, and both SAPs are `Up/Up`.

## 6. Configure access PE ixr-b2

Repeat the same access demarcation setup on [ixr-b2](node:ixr-b2) (`admin` / `admin`) for Customer B Site 2 (`1/1/c1/1` northbound to `agg1:e1-5`, `1/1/c2/1` southbound to `ce-b2:eth1`). Because each access PE is an independent chassis, reusing `service-id 200` locally on both `ixr-b1` and `ixr-b2` is standard practice.

---

### 1. Apply configuration

Paste the following configuration block into [ixr-b2](node:ixr-b2):

```text
configure private
port 1/1/c1 description "1G SFP connector northbound to agg1:e1-5"
port 1/1/c1 connector breakout c1-1g
port 1/1/c1 admin-state enable
port 1/1/c1/1 description "Northbound pure L2 uplink to agg1:e1-5 (untagged -> VLAN 202)"
port 1/1/c1/1 ethernet mode access
port 1/1/c1/1 ethernet encap-type null
port 1/1/c1/1 ethernet autonegotiate false
port 1/1/c1/1 admin-state enable
port 1/1/c2 description "1G SFP connector southbound to ce-b2:eth1"
port 1/1/c2 connector breakout c1-1g
port 1/1/c2 admin-state enable
port 1/1/c2/1 description "Southbound pure L2 UNI handoff to ce-b2:eth1 (untagged)"
port 1/1/c2/1 ethernet mode access
port 1/1/c2/1 ethernet encap-type null
port 1/1/c2/1 ethernet autonegotiate false
port 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" customer "1"
service epipe "CUST-B-ACCESS" service-id 200
service epipe "CUST-B-ACCESS" description "SP Access PE L2 wire (ce-b2:eth1 <-> agg1:e1-5)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 description "Southbound untagged UNI to ce-b2"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 description "Northbound untagged uplink to agg1:e1-5"
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 admin-state enable
service epipe "CUST-B-ACCESS" admin-state enable
commit
exit all
```

---

### 2. Verify on ixr-b2

Check both ports, the service base, and SAP status on [ixr-b2](node:ixr-b2):

```text
environment more false
show port 1/1/c1/1
show port 1/1/c2/1
show service id 200 base
show service sap-using
```

> **Expected:** Ports `1/1/c1/1` and `1/1/c2/1`, service `200`, and both SAPs are `Up/Up`.

## 7. Configure Customer B Epipes on sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`). Both `1/1/c1/1` (dot1q trunk to [agg1](node:agg1)) and `1/1/c3/1` (dot1q trunk to [custB-colo](node:custB-colo)) are already provisioned and up.

Add two local `epipe` services that perform implicit VLAN translation between the two dot1q SAPs:

- **`CUST-B-SITE1` (`service-id 201`)**: Swaps SP outer VLAN `201` on `1/1/c1/1:201` <-> Customer B colo VLAN `11` on `1/1/c3/1:11`.

- **`CUST-B-SITE2` (`service-id 202`)**: Swaps SP outer VLAN `202` on `1/1/c1/1:202` <-> Customer B colo VLAN `12` on `1/1/c3/1:12`.

Because Customer B's colo router sits on its own physical port (`1/1/c3/1`), reusing VLANs `11` and `12` does not conflict with Customer A's `1/1/c2/1:11` and `1/1/c2/1:12`.

---

### 1. Apply configuration

Paste the following configuration block into [sr1a](node:sr1a):

```text
configure private
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Customer B Site 1 VPWS (SP VLAN 201 <-> Cust-B Colo VLAN 11)"
service epipe "CUST-B-SITE1" sap 1/1/c1/1:201 description "ce-b1 via ixr-b1 & agg1:e1-1.201 (outer SP VLAN 201)"
service epipe "CUST-B-SITE1" sap 1/1/c1/1:201 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 description "custB-colo:eth1.11 (customer-chosen VLAN 11)"
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Customer B Site 2 VPWS (SP VLAN 202 <-> Cust-B Colo VLAN 12)"
service epipe "CUST-B-SITE2" sap 1/1/c1/1:202 description "ce-b2 via ixr-b2 & agg1:e1-1.202 (outer SP VLAN 202)"
service epipe "CUST-B-SITE2" sap 1/1/c1/1:202 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 description "custB-colo:eth1.12 (customer-chosen VLAN 12)"
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

---

### 2. Verify on sr1a

Check all four Epipes (`101`, `102`, `201`, `202`) and all eight SAPs on [sr1a](node:sr1a):

```text
environment more false
show service service-using
show service sap-using
show service id 201 base
show service id 202 base
```

> **Expected:** All four Epipes (`101`, `102`, `201`, `202`) and all eight SAPs are `Up/Up`.

## 8. Verify Customer B end-to-end

Now verify reachability, isolation, live VLAN translation, and the automated lab checks for Customer B.

---

### 1. Ping from ce-b1 to custB-colo and ce-b2

Test reachability from [ce-b1](node:ce-b1) to [custB-colo](node:custB-colo) (`10.20.10.1`) and hub-and-spoke across [custB-colo](node:custB-colo) to [ce-b2](node:ce-b2) (`10.20.12.1`):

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

> **Expected:** `0% packet loss` confirming symmetric hub-and-spoke routing.

---

### 3. Confirm strict customer isolation

Verify Customer B cannot reach Customer A:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

> **Expected:** `100% packet loss` — Customer A and Customer B remain strictly isolated.

---

### 4. Watch VLAN translation on the wire

To see the VLAN swap happen live, capture traffic on both sides of [sr1a](node:sr1a) using the **VS Code Containerlab Topology View**:

1. Right-click the `agg1:e1-1 <-> sr1a:1/1/c1/1` link → **Capture** → pick an endpoint (`agg1:e1-1` or `sr1a:1/1/c1/1`) to open a live Wireshark tab.
2. Repeat on the `sr1a:1/1/c3/1 <-> custB-colo:eth1` link (`custB-colo:eth1` or `sr1a:1/1/c3/1`).
3. Apply the Wireshark display filter `icmp || vlan` in both tabs to compare `802.1Q` IDs `201`/`202` vs. `11`/`12` side by side (see `getting-started.html` Step 6 for the filter cheat sheet).

**CLI alternative (`containerlab capture`):** From a host terminal at the repository root, stream both interfaces simultaneously through `tcpdump`:

```sh
containerlab capture -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --target agg1:e1-1 --target custB-colo:eth1 -w - | tcpdump -l -e -nn -r -
```

Or save a combined `.pcapng` capture to open in Wireshark (or print it in the terminal with `tcpdump`: `-e` shows VLAN tags, `-nn` keeps numeric IPs, `-l` prints live line by line, and `-r - < file` reads from stdin to avoid Linux permission errors):

```sh
containerlab capture -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --target agg1:e1-1 --target custB-colo:eth1 --duration 30s -w vlan-swap.pcapng
tcpdump -e -nn -r - < vlan-swap.pcapng
```

*(Run `containerlab capture -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --list` to see all capturable node/interface names.)*

Generate a hub-and-spoke ping from [ce-b1](node:ce-b1) to [ce-b2](node:ce-b2):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

> **Expected:** On `agg1:e1-1` (or `sr1a:1/1/c1/1`) you see `802.1Q` IDs `201` and `202`, while on `custB-colo:eth1` (or `sr1a:1/1/c3/1`) the exact same ICMP exchange appears on swapped `vlan 11` and `vlan 12`.

---

### 5. Run the automated completion check

From a host terminal at the repository root, run the custom verification script included with this lab *(requires `sshpass` and host `tcpdump`; Section 6 uses `sudo nsenter` and may prompt for your Linux password)*:

```sh
./labs/lab01-vpws-basic/scripts/verify.sh
```

> **Expected:** All verification checks pass. Complete reference configs for [sr1a](node:sr1a), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/` if you want to compare your running configuration.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --cleanup` from the repository root.
