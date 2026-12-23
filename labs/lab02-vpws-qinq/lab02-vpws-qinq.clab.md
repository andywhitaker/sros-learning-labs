---
title: "Lab 2 — Full QinQ L2 VPWS (Epipe) Preserving Inner VLANs to Colo Trunks"
duration: 35m
---

In the last lab, we connected untagged customer branches over a single provider VLAN (`201` / `202`) and swapped it on [sr1a](node:sr1a) into a single hub VLAN (`11` / `12`) using two `dot1q` Epipes. In this lab, the same physical topology stays in place, and we will add **IEEE 802.1Q-in-802.1Q (QinQ) double-tagging** and **jumbo MTU (`9212`)** so every branch can carry multiple overlapping customer VLANs (**VLAN 10** and **VLAN 20**) end to end without colliding. **Customer A** is pre-configured as a live reference, while you configure transparent jumbo-MTU access PEs and four explicit `S-Tag.C-Tag` QinQ `epipe` services for **Customer B**.

> **Launching & stopping this lab:** Click the **▶ Play (Deploy)** button on the VS Code Containerlab Topology View toolbar to deploy the topology (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --reconfigure` from the repository root (inspect management IPs with `containerlab inspect -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml`). **Wait ~30–60 seconds after deploy** for all 5 SR OS routers to finish booting before connecting or running checks. When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia node on the canvas and choose **SSH** — SR OS routers ([sr1a](node:sr1a), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) use `admin` / `admin`, and SR Linux ([agg1](node:agg1)) uses `admin` / `NokiaSrl1!`. Blocks targeting the FRR customer routers can still be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect the Customer A QinQ reference**: Trace how [ixr-a1](node:ixr-a1), [agg1](node:agg1), and [sr1a](node:sr1a) stack an outer S-Tag onto customer C-Tags and deliver double-tagged `S-Tag.C-Tag` frames into [custA-colo](node:custA-colo). *(Steps 2–4)*
- **Configure jumbo-MTU access PEs ([ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2))**: Keep `encap-type null` so Customer B's C-Tags (`10` and `20`) pass untouched through local `epipe 200`, and add `mtu 9212` for double-tag headroom. *(Steps 5–6)*
- **Build four QinQ headend Epipes ([sr1a](node:sr1a))**: Replace Lab 1's two single-tag `dot1q` VLAN-swap wires with four explicit `S-Tag.C-Tag` QinQ `epipe` services (`2010`–`2040`, matching `201.10`, `201.20`, `202.10`, and `202.20`) that preserve both tags (`0x8100`) to [custB-colo](node:custB-colo). *(Step 7)*
- **Verify end-to-end QinQ forwarding & packet tags**: Confirm VLAN `10` and VLAN `20` reachability across Customer B, prove isolation from Customer A, and capture double-tagged `[S-Tag][C-Tag]` frames on the wire. *(Step 8)*

Every remote customer CE ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) sends the same overlapping inner **C-Tags** (Customer VLANs) — **VLAN 10** (corporate data) and **VLAN 20** (voice/management) — so the provider stacks a unique outer **S-Tag** (Service Provider VLAN: `101`, `102`, `201`, `202`) on top. Because each 802.1Q VLAN tag adds 4 bytes to the frame header, we raise port **MTU** (Maximum Transmission Unit — max frame size) to jumbo `9212` bytes so full-size 1500-byte packets plus both tags never get dropped. Each layer of the SP network handles a distinct part of the QinQ pipeline:

- **Access PEs** ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)): 7250 IXR-e2n nodes pass customer 802.1Q tags transparently through a `null`-encapsulated `epipe` (`mtu 9212`).

- **Aggregation** ([agg1](node:agg1)): Matches `single-tagged-range 1..4094` to preserve each customer **C-Tag** while pushing a per-site outer **S-Tag** (`101`, `102`, `201`, `202`) using VLAN tag type `0x8100` (`TPID_0X8100` — the marker that tells switches and Linux routers "an 802.1Q VLAN tag follows").

- **Core PE** ([sr1a](node:sr1a)): Matches **both** tags (`S-Tag.C-Tag`) across eight dedicated QinQ `epipe`s (`1010`–`2040`) and delivers double-tagged trunks directly into [custA-colo](node:custA-colo) and [custB-colo](node:custB-colo).

---

### What is pre-configured vs. what you will build

- **Already working (live reference):** All of Customer A ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [sr1a](node:sr1a) QinQ Epipes `1010`–`1040`, [custA-colo](node:custA-colo)), the aggregation switch [agg1](node:agg1), all Customer B customer-side FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), and physical QinQ trunk port `1/1/c3/1` on [sr1a](node:sr1a).

- **Your hands-on task:** Provision Customer B across the SP PE routers — configure transparent jumbo-MTU (`9212`) access ports and local `epipe` services on [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2), then build all four double-tagged QinQ `epipe` services (`2010`, `2020`, `2030`, `2040`) on [sr1a](node:sr1a).

## 2. Trace double tagging & QinQ map

Follow a VLAN 10 ping from [ce-a1](node:ce-a1) (`10.10.101.2`) to [custA-colo](node:custA-colo) (`10.10.101.1`):

1. [ce-a1](node:ce-a1) **(customer branch router)** transmits an 802.1Q single-tagged frame carrying **C-Tag 10** (`0x8100`) out `eth1.10` (`10.10.101.2/30`) toward its colocated hub [custA-colo](node:custA-colo).

2. [ixr-a1](node:ixr-a1) **(provider router on customer's premises)** receives the frame on `1/1/c2/1` (`mode access`, `encap-type null`, `mtu 9212`) and bridges it through local `epipe 100` out `1/1/c1/1` across the **provider access circuit** to [agg1](node:agg1) without touching C-Tag `10`.

3. [agg1](node:agg1) **(SP aggregation switch in the POP)** receives the frame on `ethernet-1/2.0` (`single-tagged-range 1..4094`, keeping C-Tag `10` intact), bridges across `mac-vrf-custA-site1` to `ethernet-1/1.101`, and **pushes outer S-Tag 101** (`TPID_0X8100`).

4. [sr1a](node:sr1a) **(SP core PE in the POP)** matches `sap 1/1/c1/1:101.10` in `epipe "CUST-A-R1-V10"` (ID `1010`) and forwards out `sap 1/1/c2/1:101.10` on `1/1/c2/1` (`encap-type qinq`, `qinq-etype 0x8100`), preserving **both** tags `[S-Tag 101][C-Tag 10]` all the way to [custA-colo](node:custA-colo).

5. [custA-colo](node:custA-colo) **(customer colocated hub router in the POP)** terminates the double-tagged frame on its nested Linux QinQ subinterface `eth1.101.10` (`10.10.101.1/30`).

---

### QinQ service and addressing cheat sheet

| Service | ID | Remote CE & IP | `sr1a` QinQ SAP Pair | Colo QinQ Interface & IP | Status |
|---|---|---|---|---|---|
| `CUST-A-R1-V10` | `1010` | [ce-a1](node:ce-a1) `eth1.10` (`10.10.101.2/30`) | `c1/1:101.10` <-> `c2/1:101.10` | [custA-colo](node:custA-colo) `eth1.101.10` (`10.10.101.1/30`) | Pre-configured |
| `CUST-A-R1-V20` | `1020` | [ce-a1](node:ce-a1) `eth1.20` (`10.10.201.2/30`) | `c1/1:101.20` <-> `c2/1:101.20` | [custA-colo](node:custA-colo) `eth1.101.20` (`10.10.201.1/30`) | Pre-configured |
| `CUST-A-R2-V10` | `1030` | [ce-a2](node:ce-a2) `eth1.10` (`10.10.102.2/30`) | `c1/1:102.10` <-> `c2/1:102.10` | [custA-colo](node:custA-colo) `eth1.102.10` (`10.10.102.1/30`) | Pre-configured |
| `CUST-A-R2-V20` | `1040` | [ce-a2](node:ce-a2) `eth1.20` (`10.10.202.2/30`) | `c1/1:102.20` <-> `c2/1:102.20` | [custA-colo](node:custA-colo) `eth1.102.20` (`10.10.202.1/30`) | Pre-configured |
| `CUST-B-R1-V10` | `2010` | [ce-b1](node:ce-b1) `eth1.10` (`10.20.101.2/30`) | `c1/1:201.10` <-> `c3/1:201.10` | [custB-colo](node:custB-colo) `eth1.201.10` (`10.20.101.1/30`) | **You build** |
| `CUST-B-R1-V20` | `2020` | [ce-b1](node:ce-b1) `eth1.20` (`10.20.201.2/30`) | `c1/1:201.20` <-> `c3/1:201.20` | [custB-colo](node:custB-colo) `eth1.201.20` (`10.20.201.1/30`) | **You build** |
| `CUST-B-R2-V10` | `2030` | [ce-b2](node:ce-b2) `eth1.10` (`10.20.102.2/30`) | `c1/1:202.10` <-> `c3/1:202.10` | [custB-colo](node:custB-colo) `eth1.202.10` (`10.20.102.1/30`) | **You build** |
| `CUST-B-R2-V20` | `2040` | [ce-b2](node:ce-b2) `eth1.20` (`10.20.202.2/30`) | `c1/1:202.20` <-> `c3/1:202.20` | [custB-colo](node:custB-colo) `eth1.202.20` (`10.20.202.1/30`) | **You build** |

## 3. Verify Customer A as a working reference

### 1. Ping across Customer A

Confirm Customer A passes both VLAN 10 and VLAN 20 from [ce-a1](node:ce-a1) to [custA-colo](node:custA-colo):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.101.2 10.10.101.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.201.2 10.10.201.1
```

> **Expected:** Both pings succeed with `0% packet loss`, confirming VLAN 10 and VLAN 20 traverse Customer A's QinQ Epipes cleanly.

---

### 2. Inspect agg1

SSH into [agg1](node:agg1) (`admin` / `NokiaSrl1!`) to confirm the QinQ trunk TPID (`TPID_0X8100`), southbound `single-tagged-range 1..4094` preservation, and all four per-site `mac-vrf` instances:

```text
info from state / interface ethernet-1/1 tpid
info / interface ethernet-1/4 subinterface 0 vlan
show network-instance summary
```

> **Expected:** `ethernet-1/1` reports `TPID_0X8100`, `ethernet-1/4.0` preserves `single-tagged-range 1..4094`, and all four `mac-vrf` instances are configured (`mac-vrf-custA-site1/2` are `up`; Customer B's southbound links `ethernet-1/4` and `ethernet-1/5` come `up` once you configure `ixr-b1` and `ixr-b2` in Steps 5–6).

---

### 3. Inspect ixr-a1

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to check the working transparent access PE port and local `epipe`:

```text
environment more false
show port 1/1/c2/1
show service id 100 base
show service sap-using
```

**What to look for:**

- **`show port 1/1/c2/1`:** In the top summary section, check `Oper State : up`, `Configured Mode : access`, `Encap Type : null` (passes customer C-Tags untouched), and `MTU : 9212` (the jumbo MTU added over Lab 1). You can ignore the lower transceiver and counter lines.
- **`show service id 100 base` & `show service sap-using`:** Confirm local `Epipe` service `100` (`CUST-A-ACCESS`) is `Up / Up` and both `null` SAP rows (`sap:1/1/c1/1` toward [agg1](node:agg1) and `sap:1/1/c2/1` toward [ce-a1](node:ce-a1)) show `AdmMTU 9212` / `OprMTU 9212` and `Up / Up`. *(Seeing default `MTU : 1514` in the top `Service Basic Information` header is normal — that is the default Epipe `service-mtu` for standard 1500-byte IP payloads plus the 14-byte Ethernet header, while `mtu 9212` on the ports gives headroom for the extra 802.1Q C-Tag/S-Tag bytes. To carry jumbo IP payloads >1500 bytes across `sr1a`, you would also raise `service-mtu` on the Epipe, up to `9204` on a `9212`-byte QinQ port.)*

*(Optional: Run `admin show configuration` if you want to view the raw `port 1/1/c1/1`–`c2/1` and `service epipe "CUST-A-ACCESS"` blocks.)*

> **Expected:** Port `1/1/c2/1` is `up` in `access` / `null` mode with `MTU : 9212`, and both SAPs in `epipe 100` are `Up/Up`.

---

### 4. Inspect sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) to verify port `1/1/c3/1` toward [custB-colo](node:custB-colo) and inspect Customer A's four live QinQ Epipes (`1010`–`1040`):

```text
environment more false
show port 1/1/c3/1
show service service-using
show service sap-using
```

**What to look for:**

- **`show port 1/1/c3/1`:** In the top summary block, check `Oper State : up`, `Configured Mode : access`, `Encap Type : qinq`, `QinQ Ethertype : 0x8100`, and `MTU : 9212` — confirming the trunk to [custB-colo](node:custB-colo) is ready for double-tagged SAPs.
- **`show service service-using`:** Confirm Customer A's four QinQ Epipes (`1010`–`1040`, `CUST-A-R1-V10` through `CUST-A-R2-V20`) are `Up / Up` (and no Customer B `2010`–`2040` services exist yet).
- **`show service sap-using`:** Confirm all eight Customer A `S.C` SAPs (`101.10`, `101.20`, `102.10`, `102.20` on `1/1/c1/1` and `1/1/c2/1`) are `Up / Up`.

> **Expected:** Port `1/1/c3/1` is `Up` in `qinq` mode (`qinq-etype 0x8100`, `mtu 9212`), Customer A's four Epipes (`1010`–`1040`) are `Up/Up`, and all eight `S.C` SAPs are `Up/Up`.

## 4. Confirm Customer B is currently unconfigured

### 1. Inspect custB-colo QinQ interfaces

Check the nested Linux QinQ subinterfaces (`eth1.201.10`, `eth1.201.20`, `eth1.202.10`, `eth1.202.20`) already ready on [custB-colo](node:custB-colo):

```sh exec=custB-colo
ip -br addr show
```

> **Expected:** All four double-tagged subinterfaces are `UP` with their `/30` gateway IPs configured.

---

### 2. Confirm Customer B pings fail

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1) on VLAN 10:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.101.2 10.20.101.1
```

> **Expected:** `100% packet loss` — [ixr-b1](node:ixr-b1) and [sr1a](node:sr1a) have no Customer B services yet.

---

### 3. Inspect ixr-b1

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm it has no access ports or services configured yet:

```text
show card
show service service-using
```

> **Expected:** Card `1` is provisioned and `up`, while `show service service-using` returns no configured Customer B services.

---

### 4. Run optional baseline check

Optional: from a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab *(requires `sshpass` and host `tcpdump`; Section 6 uses `sudo nsenter` and may prompt for your Linux password)*:

```sh
./labs/lab02-vpws-qinq/scripts/verify.sh --baseline
```

> **Expected:** Customer A reference checks pass and all Customer B unconfigured baseline checks pass.

## 5. Configure transparent access PE ixr-b1

Compared to Lab 1, keep two details in mind on the access PE:

- **`encap-type null`** is still the right choice even though [ce-b1](node:ce-b1) sends 802.1Q-tagged frames (VLANs `10` and `20`). In SR OS, a `null` SAP accepts all frames regardless of 802.1Q tags and forwards them without popping or rewriting the customer C-Tag.

- **`mtu 9212`** gives plenty of headroom for customer C-Tags and downstream SP S-Tags without silently dropping full-size frames.

---

### 1. Apply configuration on ixr-b1

Open an SSH session to [ixr-b1](node:ixr-b1) (`admin` / `admin`) and paste the following configuration block:

```text
configure private
port 1/1/c1 description "1G SFP connector northbound to agg1:e1-4"
port 1/1/c1 connector breakout c1-1g
port 1/1/c1 admin-state enable
port 1/1/c1/1 description "Northbound transparent L2 uplink to agg1:e1-4 (preserves C-tags 10/20)"
port 1/1/c1/1 ethernet mode access
port 1/1/c1/1 ethernet encap-type null
port 1/1/c1/1 ethernet mtu 9212
port 1/1/c1/1 ethernet autonegotiate false
port 1/1/c1/1 admin-state enable
port 1/1/c2 description "1G SFP connector southbound to ce-b1:eth1"
port 1/1/c2 connector breakout c1-1g
port 1/1/c2 admin-state enable
port 1/1/c2/1 description "Southbound transparent L2 UNI to ce-b1:eth1 (preserves C-tags 10/20)"
port 1/1/c2/1 ethernet mode access
port 1/1/c2/1 ethernet encap-type null
port 1/1/c2/1 ethernet mtu 9212
port 1/1/c2/1 ethernet autonegotiate false
port 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" customer "1"
service epipe "CUST-B-ACCESS" service-id 200
service epipe "CUST-B-ACCESS" description "Transparent L2 access wire (ce-b1 <-> agg1, passes C-tags 10/20)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 description "Southbound null UNI to ce-b1 (transparent dot1q)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 description "Northbound null uplink to agg1:e1-4 (transparent dot1q)"
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 admin-state enable
service epipe "CUST-B-ACCESS" admin-state enable
commit
exit all
```

---

### 2. Verify on ixr-b1

Check both ports and SAPs on [ixr-b1](node:ixr-b1):

```text
environment more false
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

> **Expected:** Both ports are `Up` with `MTU : 9212`, and both SAPs (`1/1/c1/1` and `1/1/c2/1`) in `epipe 200` are `Up/Up`.

## 6. Configure transparent access PE ixr-b2

### 1. Apply configuration on ixr-b2

Open an SSH session to [ixr-b2](node:ixr-b2) (`admin` / `admin`) and apply the matching transparent access configuration for Customer B Site 2 (`1/1/c1/1` to `agg1:e1-5`, `1/1/c2/1` to `ce-b2:eth1`, `mtu 9212`):

```text
configure private
port 1/1/c1 description "1G SFP connector northbound to agg1:e1-5"
port 1/1/c1 connector breakout c1-1g
port 1/1/c1 admin-state enable
port 1/1/c1/1 description "Northbound transparent L2 uplink to agg1:e1-5 (preserves C-tags 10/20)"
port 1/1/c1/1 ethernet mode access
port 1/1/c1/1 ethernet encap-type null
port 1/1/c1/1 ethernet mtu 9212
port 1/1/c1/1 ethernet autonegotiate false
port 1/1/c1/1 admin-state enable
port 1/1/c2 description "1G SFP connector southbound to ce-b2:eth1"
port 1/1/c2 connector breakout c1-1g
port 1/1/c2 admin-state enable
port 1/1/c2/1 description "Southbound transparent L2 UNI to ce-b2:eth1 (preserves C-tags 10/20)"
port 1/1/c2/1 ethernet mode access
port 1/1/c2/1 ethernet encap-type null
port 1/1/c2/1 ethernet mtu 9212
port 1/1/c2/1 ethernet autonegotiate false
port 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" customer "1"
service epipe "CUST-B-ACCESS" service-id 200
service epipe "CUST-B-ACCESS" description "Transparent L2 access wire (ce-b2 <-> agg1, passes C-tags 10/20)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 description "Southbound null UNI to ce-b2 (transparent dot1q)"
service epipe "CUST-B-ACCESS" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 description "Northbound null uplink to agg1:e1-5 (transparent dot1q)"
service epipe "CUST-B-ACCESS" sap 1/1/c1/1 admin-state enable
service epipe "CUST-B-ACCESS" admin-state enable
commit
exit all
```

---

### 2. Verify on ixr-b2

Verify both ports and SAPs on [ixr-b2](node:ixr-b2):

```text
environment more false
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

> **Expected:** Both ports are `Up` with `MTU : 9212`, and both SAPs (`1/1/c1/1` and `1/1/c2/1`) in `epipe 200` are `Up/Up`.

## 7. Configure Customer B QinQ Epipes on sr1a

Ports `1/1/c1/1` (to [agg1](node:agg1)) and `1/1/c3/1` (to [custB-colo](node:custB-colo)) on [sr1a](node:sr1a) are already configured with `mode access`, `encap-type qinq`, `qinq-etype 0x8100` (matching `agg1`'s `TPID_0X8100` instead of `0x88a8` so Linux colo hubs read nested `eth1.<S>.<C>` VLANs directly), and `mtu 9212`.

Because each `(Site, C-VLAN)` pair gets its own independent virtual wire, you will create four QinQ `epipe` services matching explicit `S-Tag.C-Tag` SAPs on both sides:

- `CUST-B-R1-V10` (`2010`): `1/1/c1/1:201.10` <-> `1/1/c3/1:201.10`
- `CUST-B-R1-V20` (`2020`): `1/1/c1/1:201.20` <-> `1/1/c3/1:201.20`
- `CUST-B-R2-V10` (`2030`): `1/1/c1/1:202.10` <-> `1/1/c3/1:202.10`
- `CUST-B-R2-V20` (`2040`): `1/1/c1/1:202.20` <-> `1/1/c3/1:202.20`

> **How tag preservation works:** When both SAPs carry identical `S.C` values, SR OS preserves both tags end-to-end onto [custB-colo](node:custB-colo)'s trunk.

---

### 1. Apply configuration on sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`) and paste the following configuration block:

```text
configure private
service epipe "CUST-B-R1-V10" customer "1"
service epipe "CUST-B-R1-V10" service-id 2010
service epipe "CUST-B-R1-V10" description "Customer B Site 1 VLAN 10 QinQ VPWS (201.10 <-> custB-colo 201.10)"
service epipe "CUST-B-R1-V10" sap 1/1/c1/1:201.10 description "ce-b1 S-tag 201 / C-tag 10 via agg1"
service epipe "CUST-B-R1-V10" sap 1/1/c1/1:201.10 admin-state enable
service epipe "CUST-B-R1-V10" sap 1/1/c3/1:201.10 description "custB-colo:eth1.201.10 (QinQ S-tag 201 / C-tag 10)"
service epipe "CUST-B-R1-V10" sap 1/1/c3/1:201.10 admin-state enable
service epipe "CUST-B-R1-V10" admin-state enable
service epipe "CUST-B-R1-V20" customer "1"
service epipe "CUST-B-R1-V20" service-id 2020
service epipe "CUST-B-R1-V20" description "Customer B Site 1 VLAN 20 QinQ VPWS (201.20 <-> custB-colo 201.20)"
service epipe "CUST-B-R1-V20" sap 1/1/c1/1:201.20 description "ce-b1 S-tag 201 / C-tag 20 via agg1"
service epipe "CUST-B-R1-V20" sap 1/1/c1/1:201.20 admin-state enable
service epipe "CUST-B-R1-V20" sap 1/1/c3/1:201.20 description "custB-colo:eth1.201.20 (QinQ S-tag 201 / C-tag 20)"
service epipe "CUST-B-R1-V20" sap 1/1/c3/1:201.20 admin-state enable
service epipe "CUST-B-R1-V20" admin-state enable
service epipe "CUST-B-R2-V10" customer "1"
service epipe "CUST-B-R2-V10" service-id 2030
service epipe "CUST-B-R2-V10" description "Customer B Site 2 VLAN 10 QinQ VPWS (202.10 <-> custB-colo 202.10)"
service epipe "CUST-B-R2-V10" sap 1/1/c1/1:202.10 description "ce-b2 S-tag 202 / C-tag 10 via agg1"
service epipe "CUST-B-R2-V10" sap 1/1/c1/1:202.10 admin-state enable
service epipe "CUST-B-R2-V10" sap 1/1/c3/1:202.10 description "custB-colo:eth1.202.10 (QinQ S-tag 202 / C-tag 10)"
service epipe "CUST-B-R2-V10" sap 1/1/c3/1:202.10 admin-state enable
service epipe "CUST-B-R2-V10" admin-state enable
service epipe "CUST-B-R2-V20" customer "1"
service epipe "CUST-B-R2-V20" service-id 2040
service epipe "CUST-B-R2-V20" description "Customer B Site 2 VLAN 20 QinQ VPWS (202.20 <-> custB-colo 202.20)"
service epipe "CUST-B-R2-V20" sap 1/1/c1/1:202.20 description "ce-b2 S-tag 202 / C-tag 20 via agg1"
service epipe "CUST-B-R2-V20" sap 1/1/c1/1:202.20 admin-state enable
service epipe "CUST-B-R2-V20" sap 1/1/c3/1:202.20 description "custB-colo:eth1.202.20 (QinQ S-tag 202 / C-tag 20)"
service epipe "CUST-B-R2-V20" sap 1/1/c3/1:202.20 admin-state enable
service epipe "CUST-B-R2-V20" admin-state enable
commit
exit all
```

---

### 2. Verify on sr1a

Verify all eight QinQ Epipes (`1010`–`2040`) and all sixteen `S.C` SAPs:

```text
environment more false
show service service-using
show service sap-using
```

> **Expected:** All eight QinQ Epipes (`1010`–`1040` and `2010`–`2040`) and all sixteen `S.C` SAPs show `Up/Up`.

## 8. Verify Customer B QinQ end-to-end

### 1. Ping across Customer B

Test both VLAN 10 and VLAN 20 from [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2) to [custB-colo](node:custB-colo):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.101.2 10.20.101.1
```

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.201.2 10.20.201.1
```

```sh exec=ce-b2
ping -c 3 -W 2 -I 10.20.102.2 10.20.102.1
```

```sh exec=ce-b2
ping -c 3 -W 2 -I 10.20.202.2 10.20.202.1
```

> **Expected:** All four pings succeed with `0% packet loss`.

---

### 2. Confirm customer isolation

Confirm Customer B cannot reach Customer A:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.101.2 10.10.101.1
```

> **Expected:** `ping: sendto: Network unreachable` (no route / `0` packets received) — Customer A and Customer B remain strictly isolated.

---

### 3. Capture preserved double-tagged frames on the wire

To confirm both tags survive end-to-end, capture traffic on both trunks using the **VS Code Containerlab Topology View**:

1. Right-click the `agg1:e1-1 <-> sr1a:1/1/c1/1` link → **Capture** → pick an endpoint (`agg1:e1-1` or `sr1a:1/1/c1/1`) to open a live Wireshark tab.
2. Repeat on the `sr1a:1/1/c3/1 <-> custB-colo:eth1` link (`custB-colo:eth1` or `sr1a:1/1/c3/1`).
3. Apply the display filter `icmp || vlan` and expand the **two stacked `802.1Q Virtual LAN` headers** (outer S-Tag `201`/`202` first, inner C-Tag `10`/`20` second; see `getting-started.html` Step 6).

**CLI alternative (`containerlab capture`):** From a host terminal at the repository root, stream both trunks simultaneously through `tcpdump`:

```sh
containerlab capture -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --target agg1:e1-1 --target custB-colo:eth1 -w - | tcpdump -l -e -nn -r -
```

Or save a combined `.pcapng` capture to open in Wireshark (or print it in the terminal with `tcpdump`: `-e` shows VLAN tags, `-nn` keeps numeric IPs, `-l` prints live line by line, and `-r - < file` reads from stdin to avoid Linux permission errors):

```sh
containerlab capture -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --target agg1:e1-1 --target custB-colo:eth1 --duration 30s -w qinq-proof.pcapng
tcpdump -e -nn -r - < qinq-proof.pcapng
```

*(Run `containerlab capture -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --list` to see all capturable node/interface names.)*

Send VLAN 10 and VLAN 20 pings from [ce-b1](node:ce-b1) and [ce-b2](node:ce-b2):

```sh exec=ce-b1
ping -c 2 -W 2 -I 10.20.101.2 10.20.101.1
```

```sh exec=ce-b1
ping -c 2 -W 2 -I 10.20.201.2 10.20.201.1
```

```sh exec=ce-b2
ping -c 2 -W 2 -I 10.20.102.2 10.20.102.1
```

```sh exec=ce-b2
ping -c 2 -W 2 -I 10.20.202.2 10.20.202.1
```

> **Expected:** Both captures display two sequential `802.1Q (0x8100)` tags on every frame (`vlan 201` + `vlan 10/20`, and `vlan 202` + `vlan 10/20`), confirming end-to-end QinQ preservation into [custB-colo](node:custB-colo).

---

### 4. Run the automated completion check

From a host terminal at the repository root, run the custom verification script included with this lab (which also tests per-VLAN Epipe separation by toggling VLAN 20 independently of VLAN 10; *requires `sshpass` and host `tcpdump`, and Section 6 uses `sudo nsenter` which may prompt for your Linux password*):

```sh
./labs/lab02-vpws-qinq/scripts/verify.sh
```

> **Expected:** All connectivity, isolation, and per-VLAN Epipe separation checks pass.

Complete reference configs for [sr1a](node:sr1a), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/` if you want to compare your running configuration.

> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --cleanup` from the repository root.
