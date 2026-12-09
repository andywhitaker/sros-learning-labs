# Lab 1 — Basic L2 VPWS (`epipe`) to Colocated Customer Router Trunks

A 12-node Nokia Containerlab topology demonstrating **MPLS-free Layer 2 Virtual Private Wire Service (VPWS / `epipe`)** delivering remote customer sites across SP-owned **Nokia 7250 IXR-e2n** access demarcation PEs and a **Nokia SR Linux** aggregation switch (`agg1`) to customer-managed colocated hub routers (`custA-colo`, `custB-colo`) over shared 802.1Q trunks on a **Nokia 7750 SR-1** PE (`sr1a`).

Because each customer's colocated router terminates on a dedicated physical port on `sr1a` (`1/1/c2/1` and `1/1/c3/1`), `sr1a` translates the Service Provider's internal outer VLANs (`101`/`102` and `201`/`202`) into each customer's own chosen trunk VLANs (**`11` and `12` reused independently by both Customer A and Customer B**).

**Hands-on design**: Customer A, `agg1`, all Customer B FRR routers (`ce-b1`, `ce-b2`, `custB-colo`), and `sr1a` port `1/1/c3/1` start pre-configured so Customer A serves as a live working reference. Customer B starts unconfigured on the PE routers (`ixr-b1`, `ixr-b2`, and `sr1a`) so you can provision it step-by-step. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive VS Code Lab Guide**: Open [`lab01-vpws-basic.clab.md`](lab01-vpws-basic.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Learning Objectives

1. **Separate SP Access Demarcation from Customer CEs**: Provision SP-managed `7250 IXR-e2n` access PEs (`ixr-b1`, `ixr-b2`) with `c1-1g` breakout connectors, `mode access` / `encap-type null` ports, and local untagged `epipe` wires (`sap 1/1/c2/1` <-> `sap 1/1/c1/1`).
2. **Aggregate Remote Sites with Strict 1-to-1 P2P MAC-VRFs**: Inspect how `agg1` (`ixrd2l`, SR Linux 26.7.2) isolates each site in its own `mac-vrf` and pushes unique outer SP VLAN tags (`101`, `102`, `201`, `202`) northbound toward `sr1a`.
3. **Translate SP VLANs to Customer-Chosen Colo Trunk VLANs**: Configure Customer B's local `epipe`s (`201`, `202`) on `sr1a` to strip SP outer tags and push customer-chosen trunk VLANs (`11` and `12`) on `1/1/c3/1` without conflicting with Customer A on `1/1/c2/1`.
4. **Verify Hub-and-Spoke L3 Routing Over Pure SP L2 VPWS**: Confirm `ce-b1 <-> custB-colo <-> ce-b2` reachability, strict Customer A <-> Customer B isolation, and wire-level VLAN translation via `tcpdump`.

---

## Topology

```text
Legend:  [===] Configure (hands-on)   [REF] Live reference (inspect)   [---] Pre-configured (do not edit)

   +------------------------+                       +------------------------+   |
   |  custA-colo (FRR)      |                       |  custB-colo (FRR)      |   | PRE-CONFIGURED
   |  Lo: 10.10.10.1/32     |                       |  Lo: 10.20.10.1/32     |   | (test endpoints,
   |  eth1.11: 10.10.1.1/30 |                       |  eth1.11: 10.20.1.1/30 |   |  do not edit)
   |  eth1.12: 10.10.2.1/30 |                       |  eth1.12: 10.20.2.1/30 |   |
   +-----------+------------+                       +------------+-----------+   |
               | eth1 (VLAN 11, 12)               eth1 (VLAN 11, 12) |
               | 1/1/c2/1                                   1/1/c3/1 |
               +--------------------+   +----------------------------+
                                    |   |
                       +============+===+============+                           |
                       |      sr1a (7750 SR-1 PE)    |                           | YOUR TASK (Cust-B)
                       |  epipe 101: c1/1:101<>c2/1:11  [REF]                    |  + REF (Cust-A)
                       |  epipe 102: c1/1:102<>c2/1:12  [REF]                    |
                       |  epipe 201: c1/1:201<>c3/1:11  [CONFIGURE]              |
                       |  epipe 202: c1/1:202<>c3/1:12  [CONFIGURE]              |
                       +==============+==============+                           |
                                      | 1/1/c1/1 (dot1q: 101, 102, 201, 202)
                                      | e1-1
                       +--------------+--------------+                           |
                       |    agg1 (SR Linux ixrd2l)   |                           | PRE-CONFIGURED
                       |  4 strict 1:1 P2P MAC-VRFs  |                           | (do not edit)
                       +----+------+------+------+---+                           |
                       e1-2 | e1-3 | e1-4 | e1-5 | (untagged L2)
                       +----+--+ +----+--+ +====+==+ +====+==+                   |
                       |ixr-a1 | |ixr-a2 | |ixr-b1 | |ixr-b2 |  7250 IXR-e2n     | REF (a1/a2)
                       |ep 100 | |ep 100 | |ep 200 | |ep 200 |                   | YOUR TASK (b1/b2)
                       | [REF] | | [REF] | |[CONF] | |[CONF] |                   |
                       +---+---+ +---+---+ +===+===+ +===+===+                   |
                     c2/1  |   c2/1  |   c2/1  |   c2/1  |      (untagged L2)
                       +---+---+ +---+---+ +---+---+ +---+---+                   |
                       | ce-a1 | | ce-a2 | | ce-b1 | | ce-b2 |  Customer FRR CEs | PRE-CONFIGURED
                       |.1.2/30| |.2.2/30| |.1.2/30| |.2.2/30|                   | (test endpoints,
                       |Lo.11.1| |Lo.12.1| |Lo.11.1| |Lo.12.1|                   |  do not edit)
                       +-------+ +-------+ +-------+ +-------+                   |
```

---

## Addressing, VLAN & Service Mapping

Management network: `lab01-vpws-basic-mgmt` (`172.20.41.0/24`).

| Customer | Remote CE (FRR) | CE IP / Loopback | SP Access PE (`ixr-e2n`) | `agg1` Port & MAC-VRF | SP Outer VLAN (`e1-1` <-> `sr1a:c1/1`) | `sr1a` Epipe | Colo Trunk SAP & VLAN | Colo Router Interface | Starting State |
|---|---|---|---|---|---|---|---|---|---|
| **Cust-A** | `ce-a1` | `10.10.1.2/30` / `10.10.11.1/32` | `ixr-a1` (`epipe 100`) | `e1-2.0` (`mac-vrf-custA-site1`) | **VLAN `101`** | `101` (`CUST-A-SITE1`) | `1/1/c2/1:11` (**VLAN `11`**) | `custA-colo:eth1.11` (`10.10.1.1/30`) | Pre-configured |
| **Cust-A** | `ce-a2` | `10.10.2.2/30` / `10.10.12.1/32` | `ixr-a2` (`epipe 100`) | `e1-3.0` (`mac-vrf-custA-site2`) | **VLAN `102`** | `102` (`CUST-A-SITE2`) | `1/1/c2/1:12` (**VLAN `12`**) | `custA-colo:eth1.12` (`10.10.2.1/30`) | Pre-configured |
| **Cust-B** | `ce-b1` | `10.20.1.2/30` / `10.20.11.1/32` | `ixr-b1` (`epipe 200`) | `e1-4.0` (`mac-vrf-custB-site1`) | **VLAN `201`** | `201` (`CUST-B-SITE1`) | `1/1/c3/1:11` (**VLAN `11`**) | `custB-colo:eth1.11` (`10.20.1.1/30`) | **Hands-on** |
| **Cust-B** | `ce-b2` | `10.20.2.2/30` / `10.20.12.1/32` | `ixr-b2` (`epipe 200`) | `e1-5.0` (`mac-vrf-custB-site2`) | **VLAN `202`** | `202` (`CUST-B-SITE2`) | `1/1/c3/1:12` (**VLAN `12`**) | `custB-colo:eth1.12` (`10.20.2.1/30`) | **Hands-on** |

Colo loopbacks: `custA-colo` `10.10.10.1/32`, `custB-colo` `10.20.10.1/32`.

---

## Quickstart

```bash
cd labs/lab01-vpws-basic

# 1. Deploy the 12-node Containerlab topology
make deploy

# 2. Inspect running containers & management IPs
make status

# 3. Verify the baseline starting state (Customer A working, Customer B PE routers unconfigured)
make verify-baseline

# 4. Complete the Lab Instructions below to provision Customer B on ixr-b1, ixr-b2, and sr1a

# 5. Run the full completion verification suite (Customer A + Customer B, isolation, tcpdump proof)
make verify

# 6. Tear down cleanly when finished
make destroy
```

Reference solution configs for `sr1a`, `ixr-b1`, and `ixr-b2` are available in [`solutions/`](solutions/).

---

## Lab Instructions

SR OS nodes (`sr1a`, `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`) use SSH credentials `admin` / `admin`.

### Step 1 — Verify Customer A as a working reference

Confirm Customer A has full hub-and-spoke reachability (`ce-a1` -> `custA-colo` -> `ce-a2`) and inspect `agg1`:

```bash
docker exec clab-lab01-vpws-basic-ce-a1 ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
docker exec clab-lab01-vpws-basic-ce-a1 ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
docker exec clab-lab01-vpws-basic-agg1 sr_cli -d "show network-instance summary"
docker exec clab-lab01-vpws-basic-agg1 sr_cli -d "show interface ethernet-1/1 brief"
```

Inspect `ixr-a1` (`ssh admin@clab-lab01-vpws-basic-ixr-a1`) to see the working access PE template:

```text
admin show configuration
show service sap-using
```

Inspect `sr1a` (`ssh admin@clab-lab01-vpws-basic-sr1a`) to see Customer A's Epipes (`101`, `102`) and verify that Customer B's colo trunk port `1/1/c3/1` is already provisioned and up:

```text
admin show configuration
show port 1/1/c3/1
show service service-using
```

### Step 2 — Confirm Customer B is currently unconfigured

Customer B's FRR routers are already configured, so pings fail only because `ixr-b1`, `ixr-b2`, and `sr1a` have no Customer B services yet:

```bash
docker exec clab-lab01-vpws-basic-custB-colo ip -br addr show
docker exec clab-lab01-vpws-basic-ce-b1 ping -c 2 -W 1 10.20.1.1
```

SSH into `ixr-b1` (`ssh admin@clab-lab01-vpws-basic-ixr-b1`) and confirm `card 1` / `mda 1` are auto-provisioned while no access ports or services exist yet:

```text
show card
show service service-using
```

### Step 3 — Configure access PE `ixr-b1`

Connect via `ssh admin@clab-lab01-vpws-basic-ixr-b1` (`admin` / `admin`). Break out `1/1/c1` (northbound to `agg1:e1-4`) and `1/1/c2` (southbound to `ce-b1:eth1`) as `c1-1g`, set both ports to `mode access` / `encap-type null` with `autonegotiate false`, and bind them in local `epipe "CUST-B-ACCESS"` (`service-id 200`):

```text
configure global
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

Verify on `ixr-b1`:

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service id 200 base
show service sap-using
```

### Step 4 — Configure access PE `ixr-b2`

Connect via `ssh admin@clab-lab01-vpws-basic-ixr-b2` (`admin` / `admin`) and repeat the same access PE provisioning for Site 2 (`1/1/c1/1` to `agg1:e1-5`, `1/1/c2/1` to `ce-b2:eth1`):

```text
configure global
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

Verify on `ixr-b2`:

```text
show port 1/1/c1/1
show port 1/1/c2/1
show service id 200 base
show service sap-using
```

### Step 5 — Configure Customer B Epipes on `sr1a`

Connect via `ssh admin@clab-lab01-vpws-basic-sr1a` (`admin` / `admin`). Ports `1/1/c1/1` (`agg1`) and `1/1/c3/1` (`custB-colo`) are already up in `dot1q` access mode. Create `CUST-B-SITE1` (`201`: SP VLAN `201` <-> colo VLAN `11`) and `CUST-B-SITE2` (`202`: SP VLAN `202` <-> colo VLAN `12`):

```text
configure global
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

Verify all four Epipes (`101`, `102`, `201`, `202`) and all eight SAPs are `Up/Up`:

```text
show service service-using
show service sap-using
show service id 201 base
show service id 202 base
```

### Step 6 — Verify Customer B end-to-end

Test Customer B hub-and-spoke reachability and isolation against Customer A:

```bash
# Site 1 -> custB-colo loopback
docker exec clab-lab01-vpws-basic-ce-b1 ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1

# Hub-and-spoke Site 1 <-> Site 2 via custB-colo
docker exec clab-lab01-vpws-basic-ce-b1 ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
docker exec clab-lab01-vpws-basic-ce-b2 ping -c 3 -W 2 -I 10.20.12.1 10.20.11.1

# Confirm isolation (100% packet loss expected)
docker exec clab-lab01-vpws-basic-ce-b1 ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

Watch the VLAN swap live in two terminals (SP outer VLANs `201`/`202` on `agg1:e1-1` vs. swapped VLANs `11`/`12` on `custB-colo:eth1`):

```bash
# Terminal 1 — SP trunk
docker exec -it clab-lab01-vpws-basic-agg1 tcpdump -i e1-1 -e -nn

# Terminal 2 — Customer B colo trunk
sudo nsenter -t "$(docker inspect -f '{{.State.Pid}}' clab-lab01-vpws-basic-custB-colo)" -n tcpdump -i eth1 -e -nn
```

Finally, run the automated grading suite:

```bash
make verify
```
