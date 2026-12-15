# Lab 2 — Full QinQ L2 VPWS (`epipe`) Preserving Customer Inner VLANs to Colocated Trunks

This 12-node Nokia Containerlab topology extends Lab 1 to end-to-end **IEEE 802.1Q-in-802.1Q (QinQ)**. Every remote customer CE (`ce-a1`, `ce-a2`, `ce-b1`, `ce-b2`) sends **overlapping inner C-VLANs `10` and `20`** into its SP-owned **Nokia 7250 IXR-e2n** access PE (`mtu 9212`, pure `null` L2 `epipe` passing inner tags untouched). The **Nokia SR Linux** aggregation switch (`agg1`) stacks an outer SP **S-Tag (`101`, `102`, `201`, `202`, TPID `0x8100`)** onto the preserved C-Tags, and the **Nokia 7750 SR-1 PE (`sr1a`)** switches **eight explicit `S-Tag.C-Tag` QinQ `epipe`s** (`1010`–`2040`) all the way onto double-tagged QinQ trunks terminating on `custA-colo` and `custB-colo`.

**Hands-on design**: Customer A, `agg1`, all Customer B FRR routers (`ce-b1`, `ce-b2`, `custB-colo`), and `sr1a` QinQ port `1/1/c3/1` start pre-configured so Customer A serves as a live working reference. Customer B starts unconfigured on the PE routers (`ixr-b1`, `ixr-b2`, and `sr1a`) so you can build its transparent access PEs and four double-tagged QinQ Epipes step-by-step. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive VS Code Lab Guide**: Open [`lab02-vpws-qinq.clab.md`](lab02-vpws-qinq.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Topology & Frame Walk

![Lab 2 Topology](images/topology.svg)

### Step-by-Step Double-Tag Preservation (`ce-a1` VLAN 10 -> `custA-colo`)

1. **`ce-a1`** sends an 802.1Q single-tagged frame (**C-Tag `10`**, `0x8100`) from `eth1.10` (`10.10.101.2`) toward `10.10.101.1`.
2. **`ixr-a1`** (`1/1/c2/1` and `1/1/c1/1` in `mode access`, `encap-type null`, `mtu 9212`) bridges the frame untouched through local `epipe 100` — C-Tag `10` passes straight through.
3. **`agg1`** matches `ethernet-1/2.0` (`single-tagged-range 1..4094`, preserving C-Tag `10`), bridges across `mac-vrf-custA-site1` to `ethernet-1/1.101`, and **pushes outer SP S-Tag `101`** (`TPID_0X8100`).
4. **`sr1a`** matches **`sap 1/1/c1/1:101.10`** in **`epipe "CUST-A-R1-V10"` (`1010`)** and forwards out **`sap 1/1/c2/1:101.10`** on `1/1/c2/1` (`encap-type qinq`, `qinq-etype 0x8100`) — preserving **both** tags **`[S-Tag 101][C-Tag 10]`** onto the colo trunk.
5. **`custA-colo`** terminates the double-tagged frame directly on Linux QinQ subinterface **`eth1.101.10`** (`10.10.101.1/30`).

---

## QinQ Service & Addressing Matrix

Management network: `lab02-vpws-qinq-mgmt` (`172.20.42.0/24`).

| Customer | Service Name | Service ID | Agg SAP (`c1/1`) | Colo SAP (`c2/1` or `c3/1`) | Remote CE Interface | Colo QinQ Interface | Starting State |
| :--- | :--- | :---: | :--- | :--- | :--- | :--- | :--- |
| **Cust-A** | `CUST-A-R1-V10` | `1010` | `1/1/c1/1:101.10` | `1/1/c2/1:101.10` | `ce-a1:eth1.10` (`10.10.101.2/30`) | `custA-colo:eth1.101.10` (`10.10.101.1/30`) | Pre-configured |
| **Cust-A** | `CUST-A-R1-V20` | `1020` | `1/1/c1/1:101.20` | `1/1/c2/1:101.20` | `ce-a1:eth1.20` (`10.10.201.2/30`) | `custA-colo:eth1.101.20` (`10.10.201.1/30`) | Pre-configured |
| **Cust-A** | `CUST-A-R2-V10` | `1030` | `1/1/c1/1:102.10` | `1/1/c2/1:102.10` | `ce-a2:eth1.10` (`10.10.102.2/30`) | `custA-colo:eth1.102.10` (`10.10.102.1/30`) | Pre-configured |
| **Cust-A** | `CUST-A-R2-V20` | `1040` | `1/1/c1/1:102.20` | `1/1/c2/1:102.20` | `ce-a2:eth1.20` (`10.10.202.2/30`) | `custA-colo:eth1.102.20` (`10.10.202.1/30`) | Pre-configured |
| **Cust-B** | `CUST-B-R1-V10` | `2010` | `1/1/c1/1:201.10` | `1/1/c3/1:201.10` | `ce-b1:eth1.10` (`10.20.101.2/30`) | `custB-colo:eth1.201.10` (`10.20.101.1/30`) | **Hands-on** |
| **Cust-B** | `CUST-B-R1-V20` | `2020` | `1/1/c1/1:201.20` | `1/1/c3/1:201.20` | `ce-b1:eth1.20` (`10.20.201.2/30`) | `custB-colo:eth1.201.20` (`10.20.201.1/30`) | **Hands-on** |
| **Cust-B** | `CUST-B-R2-V10` | `2030` | `1/1/c1/1:202.10` | `1/1/c3/1:202.10` | `ce-b2:eth1.10` (`10.20.102.2/30`) | `custB-colo:eth1.202.10` (`10.20.102.1/30`) | **Hands-on** |
| **Cust-B** | `CUST-B-R2-V20` | `2040` | `1/1/c1/1:202.20` | `1/1/c3/1:202.20` | `ce-b2:eth1.20` (`10.20.202.2/30`) | `custB-colo:eth1.202.20` (`10.20.202.1/30`) | **Hands-on** |

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab02-vpws-qinq.clab.yml`](lab02-vpws-qinq.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab02-vpws-qinq

# 1. Deploy the 12-node Containerlab topology
sudo containerlab deploy -t lab02-vpws-qinq.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab02-vpws-qinq.clab.yml

# 3. Verify the baseline starting state (Customer A QinQ working, Customer B PE routers unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to provision Customer B on ixr-b1, ixr-b2, and sr1a

# 5. Run the full completion verification suite (all 8 QinQ Epipes, toggle test, tcpdump proof)
./scripts/verify.sh

# 6. Tear down cleanly when finished
sudo containerlab destroy -t lab02-vpws-qinq.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`) are also available in this directory. Reference solution configs for `sr1a`, `ixr-b1`, and `ixr-b2` are available in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia devices (SSH):** SR OS routers (`sr1a`, `ixr-*`) use `ssh admin@clab-lab02-vpws-qinq-<node>` (`admin` / `admin`); SR Linux (`agg1`) uses `ssh admin@clab-lab02-vpws-qinq-agg1` (`admin` / `NokiaSrl1!`).
- **FRR customer routers (`ce-*`, `cust*-colo`):** Open via right-click → **Shell** in VS Code Containerlab (or `docker exec -it clab-lab02-vpws-qinq-<node> sh`).

### Step 1 — Verify Customer A as a working reference

On `ce-a1`, confirm Customer A passes VLAN 10 and VLAN 20 to `custA-colo`:

```bash
ping -c 3 -W 2 -I 10.10.101.2 10.10.101.1
ping -c 3 -W 2 -I 10.10.201.2 10.10.201.1
```

On `agg1` (`ssh admin@clab-lab02-vpws-qinq-agg1`, `admin` / `NokiaSrl1!`), inspect the QinQ trunk TPID, southbound `single-tagged-range 1..4094` preservation, and `mac-vrf` instances:

```text
info from state / interface ethernet-1/1 tpid
info / interface ethernet-1/4 subinterface 0 vlan
show network-instance summary
```

Inspect `ixr-a1` (`ssh admin@clab-lab02-vpws-qinq-ixr-a1`) to view the transparent `encap-type null` + `mtu 9212` template:

```text
admin show configuration
show port 1/1/c2/1
```

Inspect `sr1a` (`ssh admin@clab-lab02-vpws-qinq-sr1a`) to view Customer A's QinQ Epipes (`1010`–`1040`) and confirm port `1/1/c3/1` (to `custB-colo`) is already up with `encap-type qinq` and `qinq-etype 0x8100`:

```text
show port 1/1/c3/1
admin show configuration
show service sap-using
```

### Step 2 — Confirm Customer B is currently unconfigured

On `custB-colo`, confirm its nested QinQ subinterfaces (`eth1.201.10`, `eth1.201.20`, `eth1.202.10`, `eth1.202.20`) are already configured and `UP`:

```bash
ip -br addr show
```

On `ce-b1`, confirm pings to `custB-colo` currently fail (`100% packet loss`):

```bash
ping -c 2 -W 1 -I 10.20.101.2 10.20.101.1
```

SSH into `ixr-b1` (`ssh admin@clab-lab02-vpws-qinq-ixr-b1`) and confirm no access ports or services exist yet:

```text
show card
show service service-using
```

### Step 3 — Configure transparent access PE `ixr-b1`

Connect via `ssh admin@clab-lab02-vpws-qinq-ixr-b1` (`admin` / `admin`). Using `encap-type null` passes customer C-Tags (`10` and `20`) transparently without stripping, while `mtu 9212` provides headroom for stacked tags:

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

Verify on `ixr-b1`:

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

### Step 4 — Configure transparent access PE `ixr-b2`

Connect via `ssh admin@clab-lab02-vpws-qinq-ixr-b2` (`admin` / `admin`) and repeat the same transparent configuration for Site 2 (`1/1/c1/1` to `agg1:e1-5`, `1/1/c2/1` to `ce-b2:eth1`):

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

Verify on `ixr-b2`:

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service sap-using
```

### Step 5 — Configure Customer B QinQ Epipes on `sr1a`

Connect via `ssh admin@clab-lab02-vpws-qinq-sr1a` (`admin` / `admin`). Ports `1/1/c1/1` (`agg1`) and `1/1/c3/1` (`custB-colo`) are already up in `qinq` mode (`qinq-etype 0x8100`, `mtu 9212`). Provision all four Customer B QinQ Epipes (`2010`, `2020`, `2030`, `2040`) matching `S-Tag.C-Tag` symmetrically on both SAPs:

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

### Step 6 — Verify Customer B QinQ end-to-end

Test both VLAN 10 and VLAN 20 across both Customer B sites and confirm isolation from Customer A.

On `ce-b1` (Site 1 VLAN 10 & VLAN 20, plus isolation check expecting `100% packet loss`):

```bash
ping -c 3 -W 2 -I 10.20.101.2 10.20.101.1
ping -c 3 -W 2 -I 10.20.201.2 10.20.201.1
ping -c 2 -W 1 -I 10.20.101.2 10.10.101.1
```

On `ce-b2` (Site 2 VLAN 10 & VLAN 20):

```bash
ping -c 3 -W 2 -I 10.20.102.2 10.20.102.1
ping -c 3 -W 2 -I 10.20.202.2 10.20.202.1
```

Watch preserved double-tagged QinQ frames (`201.10/20` and `202.10/20`) on both trunks. (In VS Code Containerlab, you can also right-click the `agg1:e1-1 <-> sr1a:1/1/c1/1` and `sr1a:1/1/c3/1 <-> custB-colo:eth1` links on the canvas to open live Wireshark packet captures directly.)

On `agg1` (SP trunk `agg1:e1-1 -> sr1a:1/1/c1/1`):

```text
bash sudo tcpdump -nn -e -i e1-1
```

In a host terminal (Customer B colo QinQ trunk `sr1a:1/1/c3/1 -> custB-colo:eth1`, since the FRR container does not bundle `tcpdump`):

```bash
sudo nsenter -t "$(docker inspect -f '{{.State.Pid}}' clab-lab02-vpws-qinq-custB-colo)" -n tcpdump -nn -e -i eth1
```

Finally, run the full automated verification suite:

```bash
./scripts/verify.sh
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab02-vpws-qinq.clab.yml --cleanup`.
