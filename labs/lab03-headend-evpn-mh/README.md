# Lab 3 — Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)

A 13-node Nokia Containerlab topology showing how a Service Provider adds **Active/Active headend redundancy** on a pair of **Nokia 7750 SR-1** routers (`sr1a` and `sr1b`) **without deploying MPLS, IS-IS, or BGP onto remote access rings**.

All four remote **Nokia 7250 IXR-e2n** access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`) stay **100% pure Layer 2** (`epipe` services bridging untagged CE frames into 802.1Q VLANs). The **Nokia SR Linux** aggregation switch (`agg1`) bundles two uplinks into a single 802.3ad LACP LAG (`lag1`) split across `sr1a` and `sr1b`, and each customer's colocated FRR hub router (`custA-colo`, `custB-colo`) runs a dual-homed LACP `bond0` split across `sr1a` and `sr1b`. Only the **two headend routers (`sr1a` and `sr1b`)** run a compact 2-node IS-IS + SR-ISIS + iBGP EVPN-MPLS link between each other to coordinate Active/Active multihoming and protect against asymmetric link failures.

**Hands-on design**: The 2-node `sr1a <-> sr1b` fabric, all four pure-L2 IXR access PEs, `agg1` (`lag1` + 4 P2P `mac-vrf`s), `ESI-AGG1` (`lag-10`), and **Customer A** (`lag-1`, `ESI-CUSTA-COLO`, VPLS `101` & `102`) are pre-configured as a live working reference. **Customer B**'s FRR routers (`ce-b1`, `ce-b2`, `custB-colo`) and physical ports `1/1/c4/1` on `sr1a` & `sr1b` are ready, while `lag-2`, `ESI-CUSTB-COLO`, and VPLS `201` & `202` are left for you to build step-by-step. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Lab Guides**: Open [`guide.html`](guide.html) in any browser for the full interactive guide, or open [`lab03-headend-evpn-mh.clab.md`](lab03-headend-evpn-mh.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Key Concepts in Plain English

Before touching the CLI, here are the six building blocks that make dual-headend Active/Active multihoming work cleanly:

1. **Active/Active Multihoming**: Instead of leaving the backup headend idle (Active/Standby), both `sr1a` and `sr1b` forward customer traffic at the same time. Downstream devices (`agg1` and the colo hubs) use standard 802.3ad LACP to load-share flows across both headends and survive a link or chassis outage in seconds.
2. **Shared LACP `system-id`**: Normally, standard LACP refuses to bundle links going to two different routers because their MAC addresses differ. By configuring the exact same `system-id`, `system-priority`, and `administrative-key` on both `sr1a` and `sr1b`, the two independent 7750 SR-1 routers appear to `agg1` (or `custB-colo`) as **one single logical switch**.
3. **Ethernet Segment Identifier (ESI)**: A 10-byte label (for example `01:00:00:00:00:00:22:00:00:22`) configured identically on `sr1a` and `sr1b` for each dual-homed LAG. It tells BGP-EVPN, *"these two LAGs on two different routers connect to the exact same downstream device."*
4. **Designated Forwarder (DF) Election**: When a broadcast, unknown unicast, or multicast (BUM) frame — such as an ARP request — needs to be sent down a dual-homed LAG, both headends must **not** send a copy, or the customer would receive duplicate packets. Using EVPN Type-4 routes, `sr1a` and `sr1b` automatically elect one **DF** per service (EVI) to send BUM frames out that ESI while the other router blocks BUM egress.
5. **Split-Horizon (ESI Label)**: When `custB-colo` sends a broadcast up its LACP link to `sr1a`, `sr1a` replicates that broadcast across the inter-headend MPLS link to `sr1b` tagged with an **ESI Split-Horizon MPLS label**. Seeing that label tells `sr1b`, *"this frame already came from `ESI-CUSTB-COLO` — do not send it back out `lag-2`,"* preventing Layer 2 loops without Spanning Tree (STP).
6. **Why 2-SAP EVPN-MPLS `vpls` on `sr1a` & `sr1b`?**: Each remote site service (`101`, `102`, `201`, `202`) terminates both of its SAPs (`lag-10` toward `agg1` and `lag-1`/`lag-2` toward the colo hub) locally on **both** `sr1a` and `sr1b`. During normal operation, whichever headend receives a frame switches it **directly between its two local SAPs** (no unnecessary hop to the other headend). If a single link fails asymmetrically — for instance, `sr1a`'s port to `custB-colo` goes down while `sr1a`'s link to `agg1` stays up — `sr1a` automatically **hairpins** incoming Customer B frames across the 2-node `sr1a <-> sr1b` SR-ISIS EVPN-MPLS tunnel so `sr1b` delivers them to `custB-colo` with **0% packet loss**.

---

## Learning Objectives

1. **Keep Remote Access Rings Pure Layer 2**: Inspect how `ixr-a1`..`ixr-b2` (`7250 IXR-e2n`) run plain local `epipe`s (zero MPLS/IS-IS/BGP) and how `agg1` (`ixrd2l`, SR Linux 26.7.2) aggregates all four sites onto a dual-homed 802.3ad LACP `lag1`.
2. **Build a Dual-Homed All-Active LAG & Ethernet Segment**: Configure `lag-2` (shared LACP `system-id 00:00:00:00:00:22`, `system-priority 100`, `monitor-oper-group CORE-EVPN`) and `ESI-CUSTB-COLO` (`01:00:00:00:00:00:22:00:00:22`) on both `sr1a` and `sr1b`, then verify 2/2 LACP `bond0` on `custB-colo` and EVPN Type-4 route exchange.
3. **Provision 2-SAP Active/Active EVPN-MPLS VPLS Services**: Build `vpls 201` (`CUST-B-SITE1`) and `vpls 202` (`CUST-B-SITE2`) on `sr1a` and `sr1b` with VLAN translation (`201 -> 11`, `202 -> 12`), `ingress-replication-bum-label true`, and SR-ISIS auto-bind tunnels.
4. **Prove Asymmetric Single-Link Failover**: Shut down `sr1a` port `1/1/c4/1` (Customer B colo link) while keeping `sr1a <-> agg1` active, and verify Customer B continues passing traffic with **0% packet loss** via the 2-node EVPN-MPLS hairpin to `sr1b`.

---

## Topology

![Lab 3 Topology](images/topology.svg)

---

## Addressing, VLAN & ESI Mapping

Management network: `lab03-headend-evpn-mh-mgmt` (`172.20.43.0/24`, deterministic `mgmt-ipv4` `.11`–`.36`).

### Inter-Headend 2-Node EVPN-MPLS Fabric (Pre-configured)

| Headend PE | Mgmt IP | System / BGP IP | SR-ISIS Node-SID | Inter-Headend Link (`1/1/c1/1`) | Core Oper-Group |
|---|---|---|---|---|---|
| `sr1a` | `172.20.43.11` | `10.0.0.1/32` | Index `101` (`16101`) | `10.255.0.0/31` (`mtu 9000`) | `CORE-EVPN` |
| `sr1b` | `172.20.43.12` | `10.0.0.2/32` | Index `102` (`16102`) | `10.255.0.1/31` (`mtu 9000`) | `CORE-EVPN` |

### All-Active LAGs & Ethernet Segments (ESIs)

| Downstream Device | Headend LAG | Member Port (`sr1a` / `sr1b`) | Shared LACP `system-id` / Key | Ethernet Segment Name & 10-Byte ESI | Starting State |
|---|---|---|---|---|---|
| `agg1` (`lag1`) | `lag-10` | `1/1/c2/1` (`e1-1` / `e1-2`) | `00:00:00:00:00:10` / Key `10` | `ESI-AGG1` (`01:00:00:00:00:00:10:00:00:10`) | Pre-configured |
| `custA-colo` (`bond0`) | `lag-1` | `1/1/c3/1` (`eth1` / `eth2`) | `00:00:00:00:00:11` / Key `100` | `ESI-CUSTA-COLO` (`01:00:00:00:00:00:00:00:11`) | Pre-configured |
| `custB-colo` (`bond0`) | `lag-2` | `1/1/c4/1` (`eth1` / `eth2`) | `00:00:00:00:00:22` / Key `200` | `ESI-CUSTB-COLO` (`01:00:00:00:00:00:00:00:22`) | **Hands-on** |

### Customer Services & VLAN Translation

| Customer | Remote CE | CE Transit / Loopback | Pure-L2 Access PE | `agg1` MAC-VRF | Headend VPLS & EVI | Access SAP -> Colo SAP | Colo Interface (`bond0`) | Starting State |
|---|---|---|---|---|---|---|---|---|
| **Cust-A** | `ce-a1` | `10.10.1.2/30` / `10.10.11.1/32` | `ixr-a1` (`epipe 101`) | `mac-vrf-101` (`e1-3.101 <-> lag1.101`) | `101` (`CUST-A-SITE1`) | `lag-10:101` <-> `lag-1:11` | `custA-colo:bond0.11` (`10.10.1.1/30`) | Pre-configured |
| **Cust-A** | `ce-a2` | `10.10.2.2/30` / `10.10.12.1/32` | `ixr-a2` (`epipe 102`) | `mac-vrf-102` (`e1-4.102 <-> lag1.102`) | `102` (`CUST-A-SITE2`) | `lag-10:102` <-> `lag-1:12` | `custA-colo:bond0.12` (`10.10.2.1/30`) | Pre-configured |
| **Cust-B** | `ce-b1` | `10.20.1.2/30` / `10.20.11.1/32` | `ixr-b1` (`epipe 201`) | `mac-vrf-201` (`e1-5.201 <-> lag1.201`) | `201` (`CUST-B-SITE1`) | `lag-10:201` <-> `lag-2:11` | `custB-colo:bond0.11` (`10.20.1.1/30`) | **Hands-on** |
| **Cust-B** | `ce-b2` | `10.20.2.2/30` / `10.20.12.1/32` | `ixr-b2` (`epipe 202`) | `mac-vrf-202` (`e1-6.202 <-> lag1.202`) | `202` (`CUST-B-SITE2`) | `lag-10:202` <-> `lag-2:12` | `custB-colo:bond0.12` (`10.20.2.1/30`) | **Hands-on** |

Colo loopbacks: `custA-colo` `10.10.10.1/32`, `custB-colo` `10.20.10.1/32`.

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab03-headend-evpn-mh.clab.yml`](lab03-headend-evpn-mh.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab03-headend-evpn-mh

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab03-headend-evpn-mh.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab03-headend-evpn-mh.clab.yml

# 3. Verify the baseline starting state (Cust-A & ESI-AGG1 live, Cust-B unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to provision Customer B on sr1a & sr1b

# 5. Run the full completion check (Customer A + Customer B, ESIs, LACP, isolation)
./scripts/verify.sh

# 6. Run the full suite PLUS automated asymmetric single-link failover & recovery
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab03-headend-evpn-mh.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make deploy`, `make inspect`, `make verify-baseline`, `make verify`, `make verify-failover`, `make destroy`) are also available in this directory. Reference solution configs for `sr1a` and `sr1b` are saved in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia routers:** Connect via SSH to SR OS routers (`sr1a`, `sr1b`, `ixr-*` — `admin` / `admin`) and SR Linux (`agg1` — `admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab03-headend-evpn-mh-sr1a`.
- **FRR customer routers:** Open `ce-*` and `cust*-colo` via right-click → **Shell** in VS Code Containerlab (or `docker exec -it clab-lab03-headend-evpn-mh-<node> sh`).

### Step 1 — Inspect the L2 access ring & Customer A reference

Confirm Customer A has full hub-and-spoke reachability (`ce-a1` -> `custA-colo` -> `ce-a2`) over the dual-homed headend pair:

On `ce-a1`:

```sh
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

On `ixr-a1` (`ssh admin@clab-lab03-headend-evpn-mh-ixr-a1`), notice how simple the remote access PE stays — **zero IS-IS, zero MPLS, zero BGP**, just a plain local `epipe 101` bridging untagged `1/1/c2/1` to dot1q `1/1/c1/1:101`:

```text
admin show configuration
show service sap-using
```

On `agg1` (`ssh admin@clab-lab03-headend-evpn-mh-agg1`, `admin` / `NokiaSrl1!`), verify that `lag1` has **both** member ports (`ethernet-1/1` to `sr1a` and `ethernet-1/2` to `sr1b`) `IN_SYNC` under partner MAC `00:00:00:00:00:10`, and that all four `mac-vrf-*` instances are `up`:

```text
show interface lag1 detail
show network-instance summary
```

On `sr1a` (`ssh admin@clab-lab03-headend-evpn-mh-sr1a`), inspect the 2-node inter-headend fabric (`sr1a <-> sr1b`), `ESI-AGG1`, `ESI-CUSTA-COLO`, and Customer A's 2-SAP EVPN-MPLS VPLS services (`101` and `102`):

```text
show router isis adjacency
show router isis prefix-sids
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment
show service service-using
```

### Step 2 — Confirm Customer B is cleanly unconfigured

Customer B's remote access PEs (`ixr-b1`, `ixr-b2`), `agg1` (`mac-vrf-201`/`202`), FRR routers (`ce-b1`, `ce-b2`, `custB-colo`), and physical ports `1/1/c4/1` on `sr1a` and `sr1b` are already provisioned. Only `lag-2`, `ESI-CUSTB-COLO`, and VPLS `201`/`202` are missing on the two headends.

On `custB-colo`, check `bond0` and confirm it has no active LACP partner yet while its VLAN subinterfaces `bond0.11` (`10.20.1.1/30`) and `bond0.12` (`10.20.2.1/30`) are ready:

```sh
ip -br addr show
cat /proc/net/bonding/bond0
```

On `ce-b1`, confirm pings to `custB-colo` currently fail (`100% packet loss`):

```sh
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

On `sr1a`, confirm port `1/1/c4/1` is up in `access / 802.1q` mode and that `lag-2` and VPLS `201`/`202` do not exist yet:

```text
show port 1/1/c4/1
show lag 2
show service service-using
```

### Step 3 — Configure Customer B All-Active `lag-2` & `ESI-CUSTB-COLO` on `sr1a` and `sr1b`

Both headends must advertise the **same** LACP `system-id` (`00:00:00:00:00:22`), `system-priority` (`100`), and `administrative-key` (`200`) so `custB-colo` bundles `eth1` and `eth2` into one active 802.3ad `bond0`. Attaching `monitor-oper-group "CORE-EVPN"` protects against blackholing if the inter-headend core link fails, and associating `lag-2` with `ethernet-segment "ESI-CUSTB-COLO"` (`01:00:00:00:00:00:22:00:00:22`, `all-active`) makes `sr1a` and `sr1b` exchange EVPN Type-4 routes to coordinate DF election.

On `sr1a` (`ssh admin@clab-lab03-headend-evpn-mh-sr1a`):

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LACP LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 100
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 100
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:00:22:00:00:22
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

On `sr1b` (`ssh admin@clab-lab03-headend-evpn-mh-sr1b`) — identical LACP system parameters and ESI, with member port `priority 200`:

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LACP LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 100
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 200
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:00:22:00:00:22
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

Verify `bond0` on `custB-colo` (`Number of ports: 2`, `Partner Mac Address: 00:00:00:00:00:22`) and ESI / EVPN Type-4 state on `sr1a`:

```sh
# On custB-colo:
cat /proc/net/bonding/bond0
```

```text
# On sr1a:
show lag 2
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

### Step 4 — Configure 2-SAP Active/Active EVPN-MPLS VPLS (`201` & `202`) on `sr1a`

Each Customer B site gets its own 2-SAP EVPN-MPLS `vpls` (`CUST-B-SITE1` = `201` / `evi 201`, `CUST-B-SITE2` = `202` / `evi 202`) binding the access LAG SAP (`lag-10:201` or `:202`) to the Customer B colo LAG SAP (`lag-2:11` or `:12`). Setting `ingress-replication-bum-label true` enables ESI Split-Horizon MPLS labels across `sr1a <-> sr1b`, and `stp admin-state disable` lets EVPN handle loop prevention cleanly.

On `sr1a` (`ssh admin@clab-lab03-headend-evpn-mh-sr1a`):

```text
configure global
service vpls "CUST-B-SITE1" customer "1"
service vpls "CUST-B-SITE1" service-id 201
service vpls "CUST-B-SITE1" description "Cust-B Site 1 Active/Active EVPN-MPLS (ESI-AGG1:201 <-> ESI-CUSTB-COLO:11)"
service vpls "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20101"
service vpls "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service vpls "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service vpls "CUST-B-SITE1" bgp-evpn evi 201
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE1" sap lag-10:201 description "Access agg1 LACP LAG VLAN 201 (ESI-AGG1 -> ixr-b1 -> ce-b1)"
service vpls "CUST-B-SITE1" sap lag-10:201 admin-state enable
service vpls "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo LACP LAG VLAN 11 (ESI-CUSTB-COLO -> custB-colo:bond0.11)"
service vpls "CUST-B-SITE1" sap lag-2:11 admin-state enable
service vpls "CUST-B-SITE1" stp admin-state disable
service vpls "CUST-B-SITE1" admin-state enable
service vpls "CUST-B-SITE2" customer "1"
service vpls "CUST-B-SITE2" service-id 202
service vpls "CUST-B-SITE2" description "Cust-B Site 2 Active/Active EVPN-MPLS (ESI-AGG1:202 <-> ESI-CUSTB-COLO:12)"
service vpls "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20201"
service vpls "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service vpls "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service vpls "CUST-B-SITE2" bgp-evpn evi 202
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE2" sap lag-10:202 description "Access agg1 LACP LAG VLAN 202 (ESI-AGG1 -> ixr-b2 -> ce-b2)"
service vpls "CUST-B-SITE2" sap lag-10:202 admin-state enable
service vpls "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo LACP LAG VLAN 12 (ESI-CUSTB-COLO -> custB-colo:bond0.12)"
service vpls "CUST-B-SITE2" sap lag-2:12 admin-state enable
service vpls "CUST-B-SITE2" stp admin-state disable
service vpls "CUST-B-SITE2" admin-state enable
commit
exit all
```

### Step 5 — Configure matching 2-SAP Active/Active EVPN-MPLS VPLS (`201` & `202`) on `sr1b`

Apply the matching services on `sr1b` using `sr1b`'s unique Route Distinguishers (`65000:20102` and `65000:20202`). Once committed, `sr1a` and `sr1b` exchange EVPN Type-1 EAD, Type-2 MAC, and Type-3 IMET routes and automatically carve DF ownership across EVI `201` and EVI `202`.

On `sr1b` (`ssh admin@clab-lab03-headend-evpn-mh-sr1b`):

```text
configure global
service vpls "CUST-B-SITE1" customer "1"
service vpls "CUST-B-SITE1" service-id 201
service vpls "CUST-B-SITE1" description "Cust-B Site 1 Active/Active EVPN-MPLS (ESI-AGG1:201 <-> ESI-CUSTB-COLO:11)"
service vpls "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service vpls "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service vpls "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service vpls "CUST-B-SITE1" bgp-evpn evi 201
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE1" sap lag-10:201 description "Access agg1 LACP LAG VLAN 201 (ESI-AGG1 -> ixr-b1 -> ce-b1)"
service vpls "CUST-B-SITE1" sap lag-10:201 admin-state enable
service vpls "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo LACP LAG VLAN 11 (ESI-CUSTB-COLO -> custB-colo:bond0.11)"
service vpls "CUST-B-SITE1" sap lag-2:11 admin-state enable
service vpls "CUST-B-SITE1" stp admin-state disable
service vpls "CUST-B-SITE1" admin-state enable
service vpls "CUST-B-SITE2" customer "1"
service vpls "CUST-B-SITE2" service-id 202
service vpls "CUST-B-SITE2" description "Cust-B Site 2 Active/Active EVPN-MPLS (ESI-AGG1:202 <-> ESI-CUSTB-COLO:12)"
service vpls "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service vpls "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service vpls "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service vpls "CUST-B-SITE2" bgp-evpn evi 202
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 ingress-replication-bum-label true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service vpls "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service vpls "CUST-B-SITE2" sap lag-10:202 description "Access agg1 LACP LAG VLAN 202 (ESI-AGG1 -> ixr-b2 -> ce-b2)"
service vpls "CUST-B-SITE2" sap lag-10:202 admin-state enable
service vpls "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo LACP LAG VLAN 12 (ESI-CUSTB-COLO -> custB-colo:bond0.12)"
service vpls "CUST-B-SITE2" sap lag-2:12 admin-state enable
service vpls "CUST-B-SITE2" stp admin-state disable
service vpls "CUST-B-SITE2" admin-state enable
commit
exit all
```

Verify services, SAPs, EVPN Type-1 routes, and DF election on `sr1a` and `sr1b`:

```text
show service service-using
show service sap-using
show router bgp routes evpn auto-disc
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 201
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 202
```

### Step 6 — Verify Customer B end-to-end & test asymmetric single-link failover

Test Customer B hub-and-spoke reachability and isolation from Customer A:

On `ce-b1`:

```sh
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

Now test **asymmetric single-link failover**: shut ONLY `sr1a` port `1/1/c4/1` (Customer B's colo link) while keeping `sr1a`'s link to `agg1` (`1/1/c2/1`) UP! Even when `agg1` hashes frames onto `sr1a`, `sr1a` seamlessly hairpins them over the 2-node SR-ISIS EVPN-MPLS tunnel (`16102`) to `sr1b -> custB-colo`:

On `sr1a`:

```text
configure global
port 1/1/c4/1 admin-state disable
commit
exit all
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show service system bgp-evpn ethernet-segment name "ESI-AGG1"
```

Re-run pings from `ce-b1` (`10.20.11.1` -> `10.20.10.1` and `10.20.12.1` — **0% loss**), then restore `sr1a` port `1/1/c4/1`:

```text
configure global
port 1/1/c4/1 admin-state enable
commit
exit all
```

Finally, run the automated completion and failover verification suite from a host terminal:

```bash
./scripts/verify.sh
./scripts/verify.sh --failover
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab03-headend-evpn-mh.clab.yml --cleanup`.
