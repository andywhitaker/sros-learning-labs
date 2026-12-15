# Lab 3 — SR-MPLS Underlay & Basic EVPN-VPWS (RFC 8214)

A 13-node Nokia Containerlab topology that upgrades the Service Provider network from single-PE MPLS-free VPWS (Labs 1–2) to an **end-to-end Segment Routing MPLS (SR-MPLS) underlay** with **IS-IS Level-2**, **SR-ISIS**, **iBGP EVPN Route Reflection**, and **RFC 8214 EVPN-VPWS (`epipe`)** terminating directly on all four remote **Nokia 7250 IXR-e2n** access PEs and two **Nokia 7750 SR-1** headend PEs (`sr1a`, `sr1b`).

Both colocated customer hubs (`custA-colo` on `sr1a`, `custB-colo` on `sr1b`) remain **single-homed** over standard 802.1Q trunks (VLANs `11` and `12`) with no LACP or ESI multihoming yet — isolating the SR-MPLS + EVPN-VPWS fundamentals cleanly before dual-homed All-Active ESI multihoming arrives in Lab 4. Because `ixr-a2` connects to `sr1b` while `custA-colo` sits on `sr1a` (and `ixr-b1` connects to `sr1a` while `custB-colo` sits on `sr1b`), traffic naturally traverses the intra-headend core link (`sr1a <-> sr1b`) using multi-hop SR-MPLS Node-SID label switching.

**Hands-on design**: Customer A (`sr1a`, `ixr-a1`, `ixr-a2`), the L2 underlay transport mux (`agg1`), all six FRR customer routers (`custA-colo`, `custB-colo`, `ce-a1`..`ce-b2`), `sr1b`'s underlay/RR/colo port, and base ports/interfaces on `ixr-b1` & `ixr-b2` start pre-configured so Customer A works out of the box as a live reference. You will build IS-IS + SR-ISIS, iBGP EVPN, and RFC 8214 EVPN-VPWS for Customer B on `ixr-b1`, `ixr-b2`, and `sr1b`. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Lab Guides**:
> - **Standalone Browser Guide**: Open [`guide.html`](guide.html) in any web browser for interactive topology inspection, packet flow diagrams, progress tracking, and copyable native CLI blocks.
> - **VS Code Containerlab Guide**: Open [`lab03-sr-mpls-evpn-vpws.clab.md`](lab03-sr-mpls-evpn-vpws.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Learning Objectives

1. **Build an End-to-End SR-MPLS Underlay (IS-IS L2 + SR-ISIS)**: Configure the SRGB (`16000–23999`), IS-IS Level-2 wide metrics, and unique IPv4 Node-SIDs (`121` -> `16121`, `122` -> `16122`) on `ixr-b1` and `ixr-b2`, verifying automatic `isis (0)` tunnel installation across all six SP routers with zero LDP.
2. **Establish iBGP EVPN Route Reflection (AS `65000`)**: Peer `ixr-b1` and `ixr-b2` (`group "ibgp-rr"`) with dual Route Reflectors `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`) for the `evpn` address family.
3. **Provision RFC 8214 EVPN-VPWS (`epipe`) Services**: Bind customer SAPs (`1/1/c2/1` untagged on `ixr-b1`/`ixr-b2` and `1/1/c3/1:11,12` dot1q on `sr1b`) using matching EVIs (`201`, `202`), Route Targets, and reciprocal local/remote Ethernet-Tag IDs (`201 <-> 11`, `202 <-> 12`) auto-bound to `sr-isis` tunnels.
4. **Verify Multi-Hop SR-MPLS Forwarding & Multi-Tenant Isolation**: Trace `ce-b1 -> ixr-b1 -> sr1a (SR-MPLS LSR, SID 16102) -> sr1b -> custB-colo -> ce-b2` end-to-end and verify strict isolation between Customer A and Customer B.

---

## Topology

![Lab 3 Topology](images/topology.svg)

---

## Underlay, SID & EVPN-VPWS Mapping

Management network: `lab03-sr-mpls-evpn-vpws-mgmt` (`172.20.43.0/24`).

### SP Router Underlay & SR-ISIS Plan (SRGB `16000–23999`, IS-IS Area `49.0001`, AS `65000`)

| Node | Platform | Mgmt IP | System IP (`/32`) | SR Node-SID (Index / Label) | Underlay Interfaces (`/31`, Auto IP MTU `8986`) | Starting State |
|---|---|---|---|---|---|---|
| `sr1a` | 7750 SR-1 | `172.20.43.11` | `10.0.0.1/32` | `101` / `16101` | `1/1/c1/1` (`10.255.0.0/31` -> `sr1b`), `1/1/c2/1:101` (`10.255.1.0/31` -> `ixr-a1`), `1/1/c2/1:201` (`10.255.3.0/31` -> `ixr-b1`) | **Reference** |
| `sr1b` | 7750 SR-1 | `172.20.43.12` | `10.0.0.2/32` | `102` / `16102` | `1/1/c1/1` (`10.255.0.1/31` -> `sr1a`), `1/1/c2/1:102` (`10.255.2.0/31` -> `ixr-a2`), `1/1/c2/1:202` (`10.255.4.0/31` -> `ixr-b2`) | **Hands-on** (add Epipes `201`/`202`) |
| `agg1` | 7220 IXR-D2L | `172.20.43.15` | L2 only | — | Pure L2 transport mux (`mtu 9212`): `mac-vrf-ixr-a1` (V101), `mac-vrf-ixr-a2` (V102), `mac-vrf-ixr-b1` (V201), `mac-vrf-ixr-b2` (V202) | Pre-configured |
| `ixr-a1` | 7250 IXR-e2n | `172.20.43.21` | `10.0.0.11/32` | `111` / `16111` | `1/1/c1/1` (`10.255.1.1/31` -> `sr1a` via `agg1:e1-3`) | **Reference** |
| `ixr-a2` | 7250 IXR-e2n | `172.20.43.22` | `10.0.0.12/32` | `112` / `16112` | `1/1/c1/1` (`10.255.2.1/31` -> `sr1b` via `agg1:e1-4`) | **Reference** |
| `ixr-b1` | 7250 IXR-e2n | `172.20.43.23` | `10.0.0.21/32` | `121` / `16121` | `1/1/c1/1` (`10.255.3.1/31` -> `sr1a` via `agg1:e1-5`) | **Hands-on** (SR-ISIS + BGP + Epipe) |
| `ixr-b2` | 7250 IXR-e2n | `172.20.43.24` | `10.0.0.22/32` | `122` / `16122` | `1/1/c1/1` (`10.255.4.1/31` -> `sr1b` via `agg1:e1-6`) | **Hands-on** (SR-ISIS + BGP + Epipe) |

### RFC 8214 EVPN-VPWS Service & Customer Addressing Plan

| Customer | Remote CE | CE Transit / Loopback | Access PE (`sap 1/1/c2/1`) | Epipe / EVI / RT | Eth-Tag (Access <-> Colo) | Headend PE & Colo SAP | Colo Router Interface | Starting State |
|---|---|---|---|---|---|---|---|---|
| **Cust-A** | `ce-a1` | `10.10.1.2/30` / `10.10.11.1/32` | `ixr-a1` | `101` (`CUST-A-SITE1`) / `target:65000:101` | `101 <-> 11` | `sr1a` `1/1/c3/1:11` | `custA-colo:eth1.11` (`10.10.1.1/30`) | **Reference** |
| **Cust-A** | `ce-a2` | `10.10.2.2/30` / `10.10.12.1/32` | `ixr-a2` | `102` (`CUST-A-SITE2`) / `target:65000:102` | `102 <-> 12` | `sr1a` `1/1/c3/1:12` | `custA-colo:eth1.12` (`10.10.2.1/30`) | **Reference** |
| **Cust-B** | `ce-b1` | `10.20.1.2/30` / `10.20.11.1/32` | `ixr-b1` | `201` (`CUST-B-SITE1`) / `target:65000:201` | `201 <-> 11` | `sr1b` `1/1/c3/1:11` | `custB-colo:eth1.11` (`10.20.1.1/30`) | **Hands-on** |
| **Cust-B** | `ce-b2` | `10.20.2.2/30` / `10.20.12.1/32` | `ixr-b2` | `202` (`CUST-B-SITE2`) / `target:65000:202` | `202 <-> 12` | `sr1b` `1/1/c3/1:12` | `custB-colo:eth1.12` (`10.20.2.1/30`) | **Hands-on** |

Colo loopbacks: `custA-colo` `10.10.10.1/32` (mgmt `172.20.43.31`), `custB-colo` `10.20.10.1/32` (mgmt `172.20.43.32`).

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab03-sr-mpls-evpn-vpws.clab.yml`](lab03-sr-mpls-evpn-vpws.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab03-sr-mpls-evpn-vpws

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab03-sr-mpls-evpn-vpws.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab03-sr-mpls-evpn-vpws.clab.yml

# 3. Verify the baseline starting state (Customer A working, Customer B unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below (or follow guide.html / lab03-sr-mpls-evpn-vpws.clab.md)

# 5. Run the full completion verification suite (SR-MPLS, iBGP EVPN, Cust-A + Cust-B, isolation)
./scripts/verify.sh

# 6. Tear down cleanly when finished
sudo containerlab destroy -t lab03-sr-mpls-evpn-vpws.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`) are also available in this directory. Complete reference configs for `sr1b`, `ixr-b1`, and `ixr-b2` are available in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia routers:** Connect via SSH to SR OS routers (`sr1a`, `sr1b`, `ixr-*` — `admin` / `admin`) and SR Linux (`agg1` — `admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab03-sr-mpls-evpn-vpws-<node>`.
- **FRR customer routers:** Open `ce-*` and `cust*-colo` via right-click -> **Shell** in VS Code Containerlab (or `docker exec -it clab-lab03-sr-mpls-evpn-vpws-<node> sh`).

### Step 1 — Verify Customer A as a working reference

On `ce-a1`, confirm Customer A has end-to-end hub-and-spoke reachability across SR-MPLS + EVPN-VPWS (including multi-hop `ce-a1 -> ixr-a1 -> sr1a -> custA-colo -> sr1a -> sr1b -> ixr-a2 -> ce-a2`):

```sh
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

On `agg1` (`ssh admin@clab-lab03-sr-mpls-evpn-vpws-agg1`, `admin` / `NokiaSrl1!`), confirm the four underlay MAC-VRFs and `mtu 9212` ports:

```text
show network-instance summary
info from state interface ethernet-1/* mtu
```

On `ixr-a1` (`ssh admin@clab-lab03-sr-mpls-evpn-vpws-ixr-a1`), inspect the working remote access PE blueprint:

```text
admin show configuration
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 101 evpn-mpls
```

On `sr1a` (`ssh admin@clab-lab03-sr-mpls-evpn-vpws-sr1a`), inspect the Route Reflector sessions, EVPN Type-1 AD routes, and Customer A Epipes `101` & `102`:

```text
show router bgp summary family evpn
show router bgp routes evpn auto-disc
show service service-using
show service sap-using
```

### Step 2 — Confirm Customer B is currently unconfigured

On `custB-colo`, confirm single-homed trunk interfaces `eth1.11` (`10.20.1.1/30`), `eth1.12` (`10.20.2.1/30`), and loopback `10.20.10.1/32` are ready:

```sh
ip -br addr show
```

On `ce-b1`, confirm pings to `custB-colo` fail (`100% packet loss`):

```sh
ping -c 2 -W 1 10.20.1.1
```

On `ixr-b1` (`ssh admin@clab-lab03-sr-mpls-evpn-vpws-ixr-b1`), confirm base ports and interfaces are pre-configured while IS-IS, BGP, and services are not yet configured:

```text
admin show configuration
show router interface
show router isis adjacency
show service service-using
```

### Step 3 — Configure SR-MPLS, iBGP EVPN & EVPN-VPWS on `ixr-b1`

Connect via `ssh admin@clab-lab03-sr-mpls-evpn-vpws-ixr-b1` (`admin` / `admin`).

1. **Configure the SRGB (`16000–23999`), IS-IS Level-2, and SR-ISIS Node-SID `121` (`16121`)**:

```text
configure global
router "Base" mpls-labels static-label-range 15968
router "Base" mpls-labels sr-labels start 16000 end 23999
router "Base" isis 0 admin-state enable
router "Base" isis 0 advertise-router-capability area
router "Base" isis 0 area-address [49.0001]
router "Base" isis 0 level-capability 2
router "Base" isis 0 traffic-engineering true
router "Base" isis 0 level 2 wide-metrics-only true
router "Base" isis 0 segment-routing admin-state enable
router "Base" isis 0 segment-routing prefix-sid-range global
router "Base" isis 0 interface "system" passive true
router "Base" isis 0 interface "system" ipv4-node-sid index 121
router "Base" isis 0 interface "to-sr1a" interface-type point-to-point
router "Base" isis 0 interface "to-sr1a" level 2 metric 100
commit
exit all
```

2. **Configure iBGP EVPN (`group "ibgp-rr"`) to both Route Reflectors (`10.0.0.1` & `10.0.0.2`)**:

```text
configure global
router "Base" bgp admin-state enable
router "Base" bgp connect-retry 5
router "Base" bgp rapid-withdrawal true
router "Base" bgp rapid-update evpn true
router "Base" bgp group "ibgp-rr" peer-as 65000
router "Base" bgp group "ibgp-rr" type internal
router "Base" bgp group "ibgp-rr" local-address 10.0.0.21
router "Base" bgp group "ibgp-rr" peer-ip-tracking true
router "Base" bgp group "ibgp-rr" keepalive 5
router "Base" bgp group "ibgp-rr" hold-time seconds 15
router "Base" bgp group "ibgp-rr" family evpn true
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

3. **Configure RFC 8214 EVPN-VPWS `epipe "CUST-B-SITE1"` (`service-id 201`, `evi 201`)**:

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ixr-b1 <-> sr1b via sr1a)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20121"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c2/1 description "Cust-B Site 1 CE untagged access (ce-b1:eth1)"
service epipe "CUST-B-SITE1" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
commit
exit all
```

Verify on `ixr-b1`:

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 201 base
```

### Step 4 — Configure SR-MPLS, iBGP EVPN & EVPN-VPWS on `ixr-b2`

Connect via `ssh admin@clab-lab03-sr-mpls-evpn-vpws-ixr-b2` (`admin` / `admin`) and repeat for Site 2 (Node-SID `122`, interface `to-sr1b`, `local-address 10.0.0.22`, Epipe `202` / EVI `202`):

```text
configure global
router "Base" mpls-labels static-label-range 15968
router "Base" mpls-labels sr-labels start 16000 end 23999
router "Base" isis 0 admin-state enable
router "Base" isis 0 advertise-router-capability area
router "Base" isis 0 area-address [49.0001]
router "Base" isis 0 level-capability 2
router "Base" isis 0 traffic-engineering true
router "Base" isis 0 level 2 wide-metrics-only true
router "Base" isis 0 segment-routing admin-state enable
router "Base" isis 0 segment-routing prefix-sid-range global
router "Base" isis 0 interface "system" passive true
router "Base" isis 0 interface "system" ipv4-node-sid index 122
router "Base" isis 0 interface "to-sr1b" interface-type point-to-point
router "Base" isis 0 interface "to-sr1b" level 2 metric 100
router "Base" bgp admin-state enable
router "Base" bgp connect-retry 5
router "Base" bgp rapid-withdrawal true
router "Base" bgp rapid-update evpn true
router "Base" bgp group "ibgp-rr" peer-as 65000
router "Base" bgp group "ibgp-rr" type internal
router "Base" bgp group "ibgp-rr" local-address 10.0.0.22
router "Base" bgp group "ibgp-rr" peer-ip-tracking true
router "Base" bgp group "ibgp-rr" keepalive 5
router "Base" bgp group "ibgp-rr" hold-time seconds 15
router "Base" bgp group "ibgp-rr" family evpn true
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend PE & RR)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ixr-b2 <-> sr1b)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20222"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c2/1 description "Cust-B Site 2 CE untagged access (ce-b2:eth1)"
service epipe "CUST-B-SITE2" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

### Step 5 — Configure Customer B EVPN-VPWS Epipes on `sr1b`

Connect via `ssh admin@clab-lab03-sr-mpls-evpn-vpws-sr1b` (`admin` / `admin`). Underlay IS-IS/SR-ISIS, iBGP RR, and port `1/1/c3/1` (`dot1q` to `custB-colo`) are already up. Add `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (sr1b <-> ixr-b1 via sr1a)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 description "Cust-B Colo VLAN 11 (custB-colo:eth1.11 -> ixr-b1)"
service epipe "CUST-B-SITE1" sap 1/1/c3/1:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (sr1b <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 description "Cust-B Colo VLAN 12 (custB-colo:eth1.12 -> ixr-b2)"
service epipe "CUST-B-SITE2" sap 1/1/c3/1:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

Verify Epipes `201` & `202`, EVPN-MPLS SR-ISIS bindings, and Type-1 AD routes on `sr1b`:

```text
show service service-using
show service sap-using
show service id 201 evpn-mpls
show service id 202 evpn-mpls
show router bgp routes evpn auto-disc
```

### Step 6 — Verify Customer B end-to-end

On `ce-b1`:

```sh
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

On `ce-b2`:

```sh
ping -c 3 -W 2 -I 10.20.12.1 10.20.11.1
```

Finally, run the full automated verification suite from a host terminal:

```bash
./scripts/verify.sh
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab03-sr-mpls-evpn-vpws.clab.yml --cleanup`.
