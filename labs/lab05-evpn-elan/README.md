# Lab 5 — Pure L2 EVPN-MPLS E-LAN (`vpls`) with All-Active Colo Multihoming

A 13-node Nokia Containerlab topology building on **Lab 3** (dual-headend Active/Active multihoming) and upgrading **Lab 4**'s point-to-point SR-MPLS + EVPN-VPWS circuits into multipoint **Pure Layer 2 EVPN-MPLS E-LAN (`VPLS-100` & `VPLS-200`)** over an end-to-end **IS-IS Level-2 + SR-ISIS** fabric. Each customer's dual-homed colocated router (`custA-colo`, `custB-colo`) and both remote CE sites (`ce-a1`/`ce-a2`, `ce-b1`/`ce-b2`) now sit on **one flat L2 broadcast domain** (`10.10.0.0/24` and `10.20.0.0/24`), with **zero SP Layer 3 IRB or VPRN** yet.

**Hands-on design**: The entire SR-ISIS underlay, iBGP EVPN Route Reflection (`sr1a`, `sr1b`), `agg1`, `oper-group "CORE-EVPN"`, dual-homed All-Active LACP ESIs (`ESI-CUSTA-COLO` & `ESI-CUSTB-COLO`), all FRR customer routers, and **Customer A's `VPLS-100` (`evi 100`)** start pre-configured so Customer A works out of the box as a live reference. **Customer B's `VPLS-200` (`evi 200`)** starts unconfigured across `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b` so you can provision it step-by-step. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Lab Guides**:
> - **Browser Guide (recommended)**: Open [`guide.html`](guide.html) directly in any browser for an interactive walkthrough with clickable device inspection, vertical EVPN packet-flow diagram, progress tracking, and copyable native CLI blocks.
> - **VS Code TopoViewer Guide**: Open [`lab05-evpn-elan.clab.md`](lab05-evpn-elan.clab.md) in the VS Code Containerlab extension for paginated steps with canvas node highlighting and clickable FRR execution controls.

---

## Learning Objectives

1. **Move from Point-to-Point VPWS to Multipoint E-LAN**: Understand how EVPN-MPLS `vpls` eliminates hub hairpinning by allowing remote sites (`ce-b1` <-> `ce-b2`) to switch directly PE-to-PE over SR-ISIS tunnels using **EVPN Type-2 MAC/IP Advertisement** routes.
2. **Provision EVPN-MPLS `VPLS-200` Across 4 PEs**: Build `vpls "VPLS-200"` (`service-id 10200`, `evi 200`, RT `target:65000:200`) on `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b`, binding untagged remote access SAPs (`1/1/c2/1`) and the dual-homed All-Active colo LAG (`sap lag-2`).
3. **Observe BUM Flooding, DF Election & Split-Horizon**: Inspect **EVPN Type-3 Inclusive Multicast Ethernet Tag (IMET)** routes for Ingress Replication, verify single **Designated Forwarder (DF)** election on `ESI-CUSTB-COLO` for `evi 200`, and understand why `ingress-replication-bum-label true` prevents broadcast loops on dual-homed ESIs.
4. **Prove Tenant Isolation & Live All-Active ESI Failover**: Confirm Customer A (`10.10.0.0/24`) and Customer B (`10.20.0.0/24`) remain strictly isolated at Layer 2, then shut `sr1a`'s colo ports to watch Type-1 AD-per-ES mass-withdrawal and fast LACP failover keep traffic at 0% loss via `sr1b`.

### Key Concepts in This Lab

- **E-Line (`epipe`, Lab 4) vs. E-LAN (`vpls`, Lab 5)**: In Lab 4, we extended SR-MPLS and EVPN-VPWS (`epipe`) with ECMP aliasing to remote PEs—giving each branch a private point-to-point virtual wire to the colo hub, which meant branch-to-branch traffic had to hairpin through the hub. In Lab 5, **EVPN-MPLS E-LAN (`vpls`)** acts like a single distributed virtual switch across all four PEs so every site shares one `/24` subnet and talks directly PE-to-PE.
- **EVPN Type-2 (MAC/IP) Routes**: Traditional Layer 2 bridges discover remote hosts by flooding unknown unicast frames across the whole network. With EVPN, each PE learns MAC addresses locally on its customer ports and advertises them into BGP as **Type-2 routes**—so peer PEs know exactly which remote PE owns each MAC and forward unicast straight over SR-ISIS.
- **EVPN Type-3 (IMET) Routes**: Broadcast, Unknown unicast, and Multicast (**BUM**) traffic—especially ARP—still needs to reach every site in the VLAN. Each PE advertises a **Type-3 Inclusive Multicast Ethernet Tag (IMET)** route to announce its membership in the service, automatically building a clean Ingress Replication list for BUM frames.
- **DF Election & Split-Horizon (Dual-Homed Multihoming)**: Because `custA-colo` and `custB-colo` connect Active/Active to both `sr1a` and `sr1b` over a shared LACP `bond0` (from Lab 3), two safeguards prevent duplicates and loops:
  - **Designated Forwarder (DF) Election**: `sr1a` and `sr1b` elect exactly **one** PE (the DF) to forward BUM traffic down `lag-2` onto `bond0`; the Non-DF drops BUM copies headed to the ESI so the customer never sees duplicate broadcasts.
  - **Split-Horizon (`ingress-replication-bum-label true`)**: When `custB-colo` sends a broadcast up one LACP link to `sr1a`, `sr1a` floods it to peer PEs (including `sr1b`) carrying an **ESI Split-Horizon label**. `sr1b` recognizes its own local ESI label and refuses to loop the frame back down `lag-2`.

---

## Topology

![Lab 5 Topology](images/topology.svg)

---

## Addressing, SID & EVPN E-LAN Mapping

Management network: `lab05-evpn-elan-mgmt` (`172.20.45.0/24`).

| Layer / Role | Nodes | System IP / Node-SID | Underlay / Access Ports | EVPN Service & Identifiers | Starting State |
|---|---|---|---|---|---|
| **SP Headend ESI Pair & RRs** | `sr1a`, `sr1b` | `10.255.0.11` (`16011`), `10.255.0.12` (`16012`) | `1/1/c1/1` (`10.0.11.0/31`), `1/1/c2/1` (`dot1q` MTU `9004`), `lag-1`/`lag-2` | `VPLS-100` (Ref, RD `65000:1011/1012`) · `VPLS-200` (**Build**, RD `65000:2011/2012`) | **Hands-on (`VPLS-200`)** |
| **SP Underlay Switch** | `agg1` | SR Linux `ixrd2l` (`26.7.2`, MTU `9212`) | `e1-1` (`sr1a`: V101/201), `e1-2` (`sr1b`: V102/202), `e1-3..6` (`ixr-*`) | 4x P2P MPLS underlay `mac-vrf` bridges | Pre-configured |
| **Remote Access PEs (Cust-A)** | `ixr-a1`, `ixr-a2` | `10.255.0.31` (`16031`), `10.255.0.32` (`16032`) | `1/1/c1/1` (MTU `9000`), `1/1/c2/1` (`ce-a1`/`ce-a2`) | `VPLS-100` (`10100`, EVI `100`, RT `65000:100`, RD `65000:1031/1032`) | **Reference (Live)** |
| **Remote Access PEs (Cust-B)** | `ixr-b1`, `ixr-b2` | `10.255.0.41` (`16041`), `10.255.0.42` (`16042`) | `1/1/c1/1` (MTU `9000`), `1/1/c2/1` (`ce-b1`/`ce-b2`) | `VPLS-200` (`10200`, EVI `200`, RT `65000:200`, RD `65000:2041/2042`) | **Hands-on (`VPLS-200`)** |
| **Customer A Endpoints (FRR)** | `custA-colo`, `ce-a1`, `ce-a2` | Flat L2 `10.10.0.10`/`.11`/`.12` (`/24`) | `bond0` (`ESI-CUSTA-COLO`), `eth1` (untagged) | Loopbacks `10.10.10.1`, `10.10.11.1`, `10.10.12.1` | Pre-configured |
| **Customer B Endpoints (FRR)** | `custB-colo`, `ce-b1`, `ce-b2` | Flat L2 `10.20.0.10`/`.11`/`.12` (`/24`) | `bond0` (`ESI-CUSTB-COLO`), `eth1` (untagged) | Loopbacks `10.20.10.1`, `10.20.11.1`, `10.20.12.1` | Pre-configured |

Ethernet Segments on `sr1a` & `sr1b` (pre-configured `all-active`, `service-carving-mode auto`):
- `ESI-CUSTA-COLO`: `01:00:00:00:00:01:00:00:01:00` (`lag-1`, LACP `system-id 00:00:00:00:00:11`, key `100`)
- `ESI-CUSTB-COLO`: `01:00:00:00:00:02:00:00:02:00` (`lag-2`, LACP `system-id 00:00:00:00:00:22`, key `200`)

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab05-evpn-elan.clab.yml`](lab05-evpn-elan.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab05-evpn-elan

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab05-evpn-elan.clab.yml

# 2. Inspect running nodes & management IPs
sudo containerlab inspect -t lab05-evpn-elan.clab.yml

# 3. Verify the baseline starting state (Cust-A VPLS-100 live, Cust-B VPLS-200 unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to provision VPLS-200 on ixr-b1, ixr-b2, sr1a, and sr1b

# 5. Run the full completion verification suite (Cust-A + Cust-B, MAC/IMET, DF election, isolation)
./scripts/verify.sh

# 6. Run full verification + live Headend ESI colo failover & automatic recovery
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab05-evpn-elan.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`, `make verify-failover`) are also available in this directory. Reference solution configs for `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2` are available in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia routers**: Connect via SSH to SR OS nodes (`sr1a`, `sr1b`, `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2` — `admin` / `admin`) and SR Linux (`agg1` — `admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab05-evpn-elan-<node>`.
- **FRR customer routers**: Open `custA-colo`, `custB-colo`, `ce-a1`, `ce-a2`, `ce-b1`, or `ce-b2` via right-click -> **Shell** in VS Code Containerlab (or `docker exec -it clab-lab05-evpn-elan-<node> sh`).

### Step 1 — Inspect the SR-ISIS underlay & Customer A reference (`VPLS-100`)

On `agg1` (`ssh admin@clab-lab05-evpn-elan-agg1`, `admin` / `NokiaSrl1!`), confirm all four MPLS underlay `mac-vrf` instances are `up` with jumbo `mtu 9212`:

```text
show network-instance summary
info from state interface ethernet-1/1 mtu
```

On `sr1a` (`ssh admin@clab-lab05-evpn-elan-sr1a`), confirm IS-IS adjacencies, SR-ISIS Prefix-SIDs (`16011/12/31/32/41/42`), SR-ISIS tunnels, iBGP EVPN sessions, All-Active ESIs, and reference `VPLS-100`:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service system bgp-evpn ethernet-segment
show service service-using vpls
```

On `ixr-a1` (`ssh admin@clab-lab05-evpn-elan-ixr-a1`), inspect the working remote PE template for `VPLS-100`:

```text
admin show configuration service
show service id 10100 fdb detail
```

On `ce-a1`, confirm Customer A's direct site-to-site (`ce-a1` <-> `ce-a2`) and colo (`ce-a1` <-> `custA-colo`) connectivity works out of the box:

```sh
ping -c 3 10.10.0.12
ping -c 3 10.10.0.10
ping -c 3 -I 10.10.11.1 10.10.12.1
```

### Step 2 — Confirm Customer B baseline is ready

On `custB-colo`, confirm 802.3ad LACP `bond0` already has 2 active links (`eth1` -> `sr1a`, `eth2` -> `sr1b`) and IP `10.20.0.10/24`:

```sh
cat /proc/net/bonding/bond0 | grep -E "Bonding Mode|MII Status|Slave Interface|Number of ports"
ip -br addr show
```

On `ce-b1`, confirm pings fail (`100% packet loss`) because `VPLS-200` has not been created yet:

```sh
ping -c 2 -W 1 10.20.0.12
ping -c 2 -W 1 10.20.0.10
```

On `ixr-b1` (`ssh admin@clab-lab05-evpn-elan-ixr-b1`), confirm SR-ISIS and iBGP EVPN are up while `show service service-using vpls` returns no services yet:

```text
show router bgp summary family evpn
show service service-using vpls
```

### Step 3 — Configure `VPLS-200` on remote Access PEs (`ixr-b1` & `ixr-b2`)

On `ixr-b1` (`ssh admin@clab-lab05-evpn-elan-ixr-b1`), build `vpls "VPLS-200"` (`service-id 10200`, `evi 200`, RD `65000:2041`, RT `target:65000:200`, `sr-isis` tunnel resolution, `sap 1/1/c2/1`):

```text
configure global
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

On `ixr-b2` (`ssh admin@clab-lab05-evpn-elan-ixr-b2`), build `vpls "VPLS-200"` with RD `65000:2042`:

```text
configure global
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

Notice that on `ce-b1`, direct site-to-site switching to `ce-b2` (`ping -c 3 10.20.0.12`) ALREADY works over SR-ISIS even before `sr1a` and `sr1b` join `VPLS-200`! Both access PEs discovered each other via **Type-3 IMET** routes (handling the initial ARP broadcast) and then exchanged each CE's MAC address via **Type-2 MAC/IP** routes so unicast flows directly PE-to-PE.

### Step 4 — Configure `VPLS-200` on Headend PEs (`sr1a` & `sr1b`)

On `sr1a` (`ssh admin@clab-lab05-evpn-elan-sr1a`), add `VPLS-200` with RD `65000:2011`, `ingress-replication-bum-label true`, and `sap lag-2`. Enabling `ingress-replication-bum-label true` allocates a dedicated **ESI Split-Horizon MPLS label** for flooded BUM traffic so that a broadcast originating from `custB-colo` to `sr1a` is recognized and blocked by `sr1b` instead of looping back down `bond0`:

```text
configure global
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

On `sr1b` (`ssh admin@clab-lab05-evpn-elan-sr1b`), add `VPLS-200` with RD `65000:2012`:

```text
configure global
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

### Step 5 — Verify EVPN Type-2 MAC, Type-3 IMET, DF Election, Isolation & Failover

On `sr1a` and `sr1b`, inspect **DF election** on `ESI-CUSTB-COLO` (confirming only one headend PE forwards BUM traffic onto `bond0`), **EVPN Type-3 IMET** routes (broadcast membership across all 4 PEs), **Type-2 MAC** routes (BGP-advertised MAC addresses), and the live `VPLS-200` FDB:

```text
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO" evi 200
show router bgp routes evpn incl-mcast
show router bgp routes evpn mac
show service id 10200 fdb detail
```

On `ce-b1`, test full-mesh L2 switching, loopback reachability, and strict isolation from Customer A:

```sh
ping -c 3 10.20.0.12
ping -c 3 10.20.0.10
ping -c 3 -I 10.20.11.1 10.20.12.1
ping -c 3 -I 10.20.11.1 10.20.10.1
ping -c 2 -W 1 10.10.0.11 || echo "Isolated as expected"
```

Finally, run the automated grading and failover tests from a host terminal:

```bash
./scripts/verify.sh
./scripts/verify.sh --failover
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab05-evpn-elan.clab.yml --cleanup`.
