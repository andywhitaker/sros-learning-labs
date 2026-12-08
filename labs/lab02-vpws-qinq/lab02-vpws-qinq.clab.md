---
title: "Lab 2 — Full QinQ L2 VPWS (Epipe) Preserving Inner VLANs to Colo Trunks"
duration: 35m
---

This lab extends Lab 1 to end-to-end IEEE 802.1Q-in-802.1Q (**QinQ**). Every remote customer CE ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) sends the same overlapping inner customer VLANs — **VLAN 10** (corporate data) and **VLAN 20** (voice/management) — across the shared provider access network.

Each SP-owned 7250 IXR-e2n access PE ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) passes the customer's inner 802.1Q tags transparently through a `null`-encapsulated `epipe` (`mtu 9212`). On [agg1](node:agg1), `single-tagged-range 1..4094` preserves the customer's **C-Tag** while pushing a per-site outer **S-Tag** (`101`, `102`, `201`, `202`). Finally, [sr1a](node:sr1a) matches **both** tags (`S-Tag.C-Tag`) across **eight dedicated QinQ `epipe`s** (`1010`–`2040`) and delivers double-tagged QinQ trunks directly into [custA-colo](node:custA-colo) and [custB-colo](node:custB-colo).

### What is pre-configured vs. what you will build

- **Already working (live reference)**: All of Customer A ([ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [sr1a](node:sr1a) QinQ Epipes `1010`–`1040`, [custA-colo](node:custA-colo)), the aggregation switch [agg1](node:agg1), all Customer B customer-side FRR routers ([ce-b1](node:ce-b1), [ce-b2](node:ce-b2), [custB-colo](node:custB-colo)), and physical QinQ trunk port `1/1/c3/1` on [sr1a](node:sr1a).
- **Your hands-on task**: Provision Customer B across the SP PE routers — configure transparent jumbo-MTU (`9212`) access ports and local `epipe` services on [ixr-b1](node:ixr-b1) and [ixr-b2](node:ixr-b2), then build all four double-tagged QinQ `epipe` services (`2010`, `2020`, `2030`, `2040`) on [sr1a](node:sr1a).

> **Connecting to nodes**: Right-click any SR OS router ([sr1a](node:sr1a), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`). Blocks targeting [agg1](node:agg1) and the FRR routers can be run directly from this guide.

## 1. Review how double tagging works end-to-end

Follow a VLAN 10 ping from [ce-a1](node:ce-a1) (`10.10.101.2`) to [custA-colo](node:custA-colo) (`10.10.101.1`):

1. [ce-a1](node:ce-a1) transmits an 802.1Q single-tagged frame carrying **C-Tag 10** (`0x8100`) out `eth1.10`.
2. [ixr-a1](node:ixr-a1) receives the frame on `1/1/c2/1` (`mode access`, `encap-type null`, `mtu 9212`) and bridges it through local `epipe 100` out `1/1/c1/1` without touching C-Tag `10`.
3. [agg1](node:agg1) receives the frame on `ethernet-1/2.0` (`single-tagged-range 1..4094`, keeping C-Tag `10` intact), bridges across `mac-vrf-custA-site1` to `ethernet-1/1.101`, and **pushes outer S-Tag 101** (`TPID_0X8100`).
4. [sr1a](node:sr1a) matches `sap 1/1/c1/1:101.10` in `epipe "CUST-A-R1-V10"` (ID `1010`) and forwards out `sap 1/1/c2/1:101.10` on `1/1/c2/1` (`encap-type qinq`, `qinq-etype 0x8100`), preserving **both** tags `[S-Tag 101][C-Tag 10]` all the way to [custA-colo](node:custA-colo).
5. [custA-colo](node:custA-colo) terminates the double-tagged frame on its nested Linux QinQ subinterface `eth1.101.10` (`10.10.101.1/30`).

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

## 2. Verify Customer A as a working reference

Confirm Customer A passes both VLAN 10 and VLAN 20 from [ce-a1](node:ce-a1) to [custA-colo](node:custA-colo):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.101.2 10.10.101.1
```

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.201.2 10.10.201.1
```

Inspect [agg1](node:agg1) to confirm the QinQ trunk TPID (`TPID_0X8100`), southbound `single-tagged-range 1..4094` preservation, and all four per-site `mac-vrf` instances are already configured:

```sh exec=agg1
sr_cli -d "info from state / interface ethernet-1/1 tpid"
```

```sh exec=agg1
sr_cli -d "info / interface ethernet-1/4 subinterface 0 vlan"
```

```sh exec=agg1
sr_cli -d "show network-instance summary"
```

SSH into [ixr-a1](node:ixr-a1) (`admin` / `admin`) to view the working transparent access PE config — notice `encap-type null` and `mtu 9212`:

```text
admin show configuration
show port 1/1/c2/1
```

Then SSH into [sr1a](node:sr1a) (`admin` / `admin`) to inspect Customer A's four QinQ Epipes (`1010`–`1040`) and verify port `1/1/c3/1` (toward [custB-colo](node:custB-colo)) is already up in `qinq` mode (`qinq-etype 0x8100`, `mtu 9212`):

```text
show port 1/1/c3/1
admin show configuration
show service sap-using
```

## 3. Confirm Customer B is currently unconfigured

Inspect the nested Linux QinQ subinterfaces (`eth1.201.10`, `eth1.201.20`, `eth1.202.10`, `eth1.202.20`) already ready on [custB-colo](node:custB-colo):

```sh exec=custB-colo
ip -br addr show
```

Try pinging [custB-colo](node:custB-colo) from [ce-b1](node:ce-b1) on VLAN 10 — this fails (`100% packet loss`) because [ixr-b1](node:ixr-b1) and [sr1a](node:sr1a) have no Customer B services yet:

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.101.2 10.20.101.1
```

SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm it has no access ports or services configured yet:

```text
show card
show service service-using
```

Optional: from a host terminal in `labs/lab02-vpws-qinq`, confirm the baseline starting state:

```sh
make verify-baseline
```

## 4. Configure transparent access PE ixr-b1

Open an SSH session to [ixr-b1](node:ixr-b1) (`admin` / `admin`). Compared to Lab 1, notice two details on the access PE:

- **`encap-type null`** is still the right choice even though [ce-b1](node:ce-b1) sends 802.1Q-tagged frames (VLANs `10` and `20`). In SR OS, a `null` SAP accepts all frames regardless of 802.1Q tags and forwards them without popping or rewriting the customer C-Tag.
- **`mtu 9212`** gives plenty of headroom for customer C-Tags and downstream SP S-Tags without silently dropping full-size frames.

Paste the following configuration block into [ixr-b1](node:ixr-b1):

```text
configure global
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

Verify both ports are up with `MTU : 9212` and both SAPs are `Up/Up`:

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

## 5. Configure transparent access PE ixr-b2

Open an SSH session to [ixr-b2](node:ixr-b2) (`admin` / `admin`) and apply the matching transparent access configuration for Customer B Site 2 (`1/1/c1/1` to `agg1:e1-5`, `1/1/c2/1` to `ce-b2:eth1`, `mtu 9212`):

```text
configure global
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

Verify both ports and SAPs on [ixr-b2](node:ixr-b2):

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

## 6. Configure Customer B QinQ Epipes on sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`). Ports `1/1/c1/1` (to [agg1](node:agg1)) and `1/1/c3/1` (to [custB-colo](node:custB-colo)) are already configured with `mode access`, `encap-type qinq`, `qinq-etype 0x8100`, and `mtu 9212`.

Because each `(Site, C-VLAN)` pair gets its own independent virtual wire, you will create four QinQ `epipe` services matching explicit `S-Tag.C-Tag` SAPs on both sides:

- `CUST-B-R1-V10` (`2010`): `1/1/c1/1:201.10` <-> `1/1/c3/1:201.10`
- `CUST-B-R1-V20` (`2020`): `1/1/c1/1:201.20` <-> `1/1/c3/1:201.20`
- `CUST-B-R2-V10` (`2030`): `1/1/c1/1:202.10` <-> `1/1/c3/1:202.10`
- `CUST-B-R2-V20` (`2040`): `1/1/c1/1:202.20` <-> `1/1/c3/1:202.20`

When both SAPs carry identical `S.C` values, SR OS preserves both tags end-to-end onto [custB-colo](node:custB-colo)'s trunk.

Paste the following configuration block into [sr1a](node:sr1a):

```text
configure global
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

Verify all eight QinQ Epipes (`1010`–`2040`) and all sixteen `S.C` SAPs are `Up/Up`:

```text
show service service-using
show service sap-using
```

## 7. Verify Customer B QinQ end-to-end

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

Confirm strict customer isolation — Customer B cannot reach Customer A (`100% packet loss`):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.101.2 10.10.101.1
```

### Capture preserved double-tagged frames on the wire

To confirm both tags survive end-to-end, open two host terminals. In the first terminal, capture on `agg1:e1-1`:

```sh
docker exec -it clab-lab02-vpws-qinq-agg1 tcpdump -nn -e -i e1-1
```

In the second terminal, capture on `custB-colo:eth1`:

```sh
sudo nsenter -t "$(docker inspect -f '{{.State.Pid}}' clab-lab02-vpws-qinq-custB-colo)" -n tcpdump -nn -e -i eth1
```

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

Both captures display two sequential `802.1Q (0x8100)` tags on every frame (`vlan 201` + `vlan 10/20`, and `vlan 202` + `vlan 10/20`), confirming end-to-end QinQ preservation into [custB-colo](node:custB-colo).

### Run the automated completion check

From a host terminal in `labs/lab02-vpws-qinq`, run the full verification suite (which also tests per-VLAN Epipe separation by toggling VLAN 20 independently of VLAN 10):

```sh
make verify
```

Complete reference configs for [sr1a](node:sr1a), [ixr-b1](node:ixr-b1), and [ixr-b2](node:ixr-b2) are saved in `solutions/` if you want to compare your running configuration.
