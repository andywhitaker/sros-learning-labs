# Lab 4 — Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)

A 13-node Nokia Containerlab topology that upgrades the remote **Nokia 7250 IXR-e2n** access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`) from pure Layer 2 switching (Labs 1–3) into full **Segment Routing MPLS (SR-MPLS)** and **RFC 8214 EVPN-VPWS** Provider Edge routers connected to the redundant **Nokia 7750 SR-1** headend ESI pair (`sr1a`, `sr1b`).

In Lab 3 (`lab03-headend-evpn-mh`), you built dual-homed Active/Active LACP Ethernet Segments (`lag-2` and `ESI-CUSTB-COLO`) on `sr1a` and `sr1b`, while the remote IXR access nodes stayed pure Layer 2 devices connected through an aggregation LAG. In Lab 4, **both headend Ethernet Segments (`lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO`) are already up from the start** — zero repetition and zero backwards steps. Instead, you extend **IS-IS Level-2 + SR-ISIS**, **iBGP EVPN Route Reflection**, and **RFC 8214 EVPN-VPWS with `ecmp 2` aliasing** all the way out to the remote access PEs so each remote IXR forwards traffic directly over MPLS across **both** headend PEs simultaneously.

**Hands-on design**: `agg1`, all six FRR routers, `sr1a`/`sr1b`'s underlay IS-IS/SR-ISIS, iBGP EVPN Route Reflectors, `CORE-EVPN` oper-group, **both `lag-1`/`ESI-CUSTA-COLO` and `lag-2`/`ESI-CUSTB-COLO`**, and **all of Customer A** (`ixr-a1`, `ixr-a2`, and Epipes `101`/`102`) are pre-configured and working out of the box as a live reference. On `ixr-b1` and `ixr-b2`, only base ports and `/31` underlay interfaces are ready — you will build IS-IS/SR-ISIS, iBGP EVPN, and EVPN-VPWS Epipes `201`/`202` (`ecmp 2`), then add Epipes `201`/`202` on `sr1a` and `sr1b` reusing the already-up `lag-2`. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Guides**:
> - **Standalone Browser Guide**: Open [`guide.html`](guide.html) in any browser for interactive topology inspection, a bottom-to-top SR-MPLS & ECMP aliasing packet-flow diagram, progress tracking, and one-click CLI copy.
> - **VS Code Lab Guide**: Open [`lab04-sr-mpls-remote-pe.clab.md`](lab04-sr-mpls-remote-pe.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Key Concepts in Plain English

- **Why move MPLS out to the remote IXR?** In Lab 3, `agg1` and the remote IXRs acted as a pure Layer 2 access ring carrying customer VLANs up to the headend pair. That works for a small footprint, but every new customer site requires manual VLAN provisioning across the aggregation layer and the remote PE cannot make its own MPLS load-balancing decisions. By running SR-MPLS and EVPN directly on `ixr-a1`..`ixr-b2`, each remote PE becomes a smart MPLS edge router that auto-discovers its headend peers via BGP and builds virtual wires dynamically.
- **Segment Routing (SR-ISIS), SRGB & Node-SIDs**: Instead of running a separate label-signaling protocol like LDP, Segment Routing piggybacks MPLS labels directly inside IS-IS. Every router shares the same **SRGB (Segment Routing Global Block)** label pool (`16000–23999`) and advertises a unique short **Node-SID index** (`101` for `sr1a`, `102` for `sr1b`, `121` for `ixr-b1`, `122` for `ixr-b2`). Every router simply adds `16000 + index` to compute the exact MPLS transport label (`16101`, `16102`, `16121`, `16122`) and automatically installs shortest-path `isis (0)` MPLS tunnels to every other PE.
- **iBGP EVPN Route Reflectors (`sr1a`, `sr1b`)**: Rather than configuring a full mesh of BGP sessions between all six SP routers, every remote IXR peers only with the two headend **Route Reflectors** (`10.0.0.1` and `10.0.0.2`) using its `/32` `system` loopback. The RRs reflect EVPN routes across `AS 65000` so every PE learns where every service lives.
- **RFC 8214 EVPN-VPWS (`local/remote-attachment-circuit` `eth-tag`)**: Replaces manual Layer 2 VLAN stitching across the core. Each PE advertises a BGP **EVPN Type-1** route carrying its local `eth-tag` (e.g., `201` on `ixr-b1`, `11` on `sr1a`/`sr1b`) and an inner EVPN service label. When both sides match on the same `route-target` (`target:65000:201`) and reciprocal `eth-tag`s, SR OS automatically binds the point-to-point Epipe over `sr-isis` tunnels.
- **ECMP Aliasing (`ecmp 2` via Type-1 EAD routes)**: Because both `sr1a` and `sr1b` share the already-up `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`), both headend PEs advertise **Type-1 EAD/ES** and **EAD/EVI** routes for that Ethernet Segment. Enabling `ecmp 2` on `ixr-b1` and `ixr-b2` lets each remote PE install **both** `sr1a` (`16101`) and `sr1b` (`16102`) as active forwarding paths at the same time — load-balancing flows across both headends and shifting 100% to the survivor in milliseconds if a headend colo link goes down.
- **Why `sr1a`/`sr1b` use dot1q underlay subinterfaces (`101`, `102`, `201`, `202`) through `agg1`**: `agg1` acts as a transparent Layer 2 fiber-aggregation mux (`mtu 9212`) with four isolated point-to-point bridges (`mac-vrf-ixr-a1..b2`). Using 802.1Q subinterfaces (`1/1/c2/1:101`, `:201` on `sr1a`; `:102`, `:202` on `sr1b`, port `mtu 9004` to cover the 4-byte VLAN tag so the auto-derived IP MTU matches `8986` on both ends) allows one physical headend trunk port to carry multiple independent `/31` IS-IS/SR-MPLS links to separate remote IXRs.

---

## Learning Objectives

1. **Extend IS-IS Level-2 & SR-ISIS to Remote Access PEs**: Configure the SRGB (`16000–23999`), IS-IS Level-2 wide metrics, and Node-SIDs (`121` -> `16121`, `122` -> `16122`) on `ixr-b1` and `ixr-b2`, verifying all six Prefix-SIDs and automatic `isis (0)` MPLS tunnels with zero LDP.
2. **Peer Remote PEs with Dual iBGP EVPN Route Reflectors**: Configure `group "ibgp-rr"` (`AS 65000`, `family evpn true`) on `ixr-b1` and `ixr-b2` toward `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`).
3. **Provision RFC 8214 EVPN-VPWS with Dual-PE ECMP Aliasing**: Build `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`) on `sr1a`/`sr1b` (reusing the pre-configured `lag-2` / `ESI-CUSTB-COLO`) and on `ixr-b1`/`ixr-b2` with `ecmp 2` over `sr-isis` tunnels, verifying Type-1 EAD routes and 2-way aliasing.
4. **Verify Multi-Tenant Isolation & Live Headend Failover**: Confirm Customer B hub-and-spoke reachability and strict isolation from Customer A, then shut `sr1a`'s colo port `1/1/c4/1` to prove EVPN Type-1 mass withdrawal shifts `ixr-b1` cleanly onto `sr1b` (transiting `sr1a` via Node-SID `16102`) with 0% packet loss.

---

## Topology

![Lab 4 Topology](images/topology.svg)

---

## Addressing, SR-MPLS, ESI & EVPN-VPWS Mapping

Management network: `lab04-sr-mpls-remote-pe-mgmt` (`172.20.44.0/24`, deterministic `.11`–`.36`).

### SP Underlay & Control Plane Plan (SRGB `16000–23999`, IS-IS Area `49.0001`, AS `65000`)

| Node | Platform | Mgmt IP | System IP (`/32`) | SR Node-SID (Index / Label) | Underlay Interfaces (`/31`, Auto IP MTU `8986`) | Starting State |
|---|---|---|---|---|---|---|
| `sr1a` | `7750 SR-1` | `172.20.44.11` | `10.0.0.1/32` | `101` / `16101` | `c1/1` (`10.0.11.0/31`, `mtu 9000`) · `c2/1:101` (`10.0.101.0/31`) · `c2/1:201` (`10.0.201.0/31`, `mtu 9004`) | **ESIs UP · Add Epipes 201/202** |
| `sr1b` | `7750 SR-1` | `172.20.44.12` | `10.0.0.2/32` | `102` / `16102` | `c1/1` (`10.0.11.1/31`, `mtu 9000`) · `c2/1:102` (`10.0.102.0/31`) · `c2/1:202` (`10.0.202.0/31`, `mtu 9004`) | **ESIs UP · Add Epipes 201/202** |
| `agg1` | `IXR-D2L` (SR Linux) | `172.20.44.15` | L2 transport only | — | `e1-1` (`sr1a`: V101, V201) · `e1-2` (`sr1b`: V102, V202) · `e1-3..6` (`ixr-*`, `mtu 9212`) | Pre-configured |
| `ixr-a1` | `7250 IXR-e2n` | `172.20.44.21` | `10.0.0.11/32` | `111` / `16111` | `c1/1` (`10.0.101.1/31` -> `sr1a`, `mtu 9000`) | Pre-configured (Reference) |
| `ixr-a2` | `7250 IXR-e2n` | `172.20.44.22` | `10.0.0.12/32` | `112` / `16112` | `c1/1` (`10.0.102.1/31` -> `sr1b`, `mtu 9000`) | Pre-configured (Reference) |
| `ixr-b1` | `7250 IXR-e2n` | `172.20.44.23` | `10.0.0.21/32` | `121` / `16121` | `c1/1` (`10.0.201.1/31` -> `sr1a`, `mtu 9000`) | **Hands-on (SR-ISIS + BGP + Epipe 201)** |
| `ixr-b2` | `7250 IXR-e2n` | `172.20.44.24` | `10.0.0.22/32` | `122` / `16122` | `c1/1` (`10.0.202.1/31` -> `sr1b`, `mtu 9000`) | **Hands-on (SR-ISIS + BGP + Epipe 202)** |

### Customer All-Active ESIs (Already UP) & EVPN-VPWS Services

| Customer | Pre-Configured Colo ESI & LAG (`sr1a` & `sr1b`) | Service (ID / EVI / RT) | Headend SAP (`sr1a` & `sr1b`) | Headend Eth-Tags (Local -> Remote) | Remote Access PE & SAP | Remote CE Mgmt / Transit / Loopback | Starting State |
|---|---|---|---|---|---|---|---|
| **Cust-A** | `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`) · `lag-1` (`:11`, key `100`) | `CUST-A-SITE1` (`101` / `101` / `65000:101`) | `lag-1:11` -> `custA-colo:bond0.11` (`10.10.1.1/30`) | `11` -> `101` | `ixr-a1` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-a1` (`.33` · `10.10.1.2/30` · `10.10.11.1/32`) | Pre-configured |
| **Cust-A** | `ESI-CUSTA-COLO` (shared `lag-1`) | `CUST-A-SITE2` (`102` / `102` / `65000:102`) | `lag-1:12` -> `custA-colo:bond0.12` (`10.10.2.1/30`) | `12` -> `102` | `ixr-a2` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-a2` (`.34` · `10.10.2.2/30` · `10.10.12.1/32`) | Pre-configured |
| **Cust-B** | `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`) · `lag-2` (`:22`, key `200`) **UP** | `CUST-B-SITE1` (`201` / `201` / `65000:201`) | `lag-2:11` -> `custB-colo:bond0.11` (`10.20.1.1/30`) | `11` -> `201` | `ixr-b1` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-b1` (`.35` · `10.20.1.2/30` · `10.20.11.1/32`) | **Hands-on** |
| **Cust-B** | `ESI-CUSTB-COLO` (shared `lag-2`) **UP** | `CUST-B-SITE2` (`202` / `202` / `65000:202`) | `lag-2:12` -> `custB-colo:bond0.12` (`10.20.2.1/30`) | `12` -> `202` | `ixr-b2` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-b2` (`.36` · `10.20.2.2/30` · `10.20.12.1/32`) | **Hands-on** |

Colo routers: `custA-colo` (`172.20.44.31`, loopback `10.10.10.1/32`), `custB-colo` (`172.20.44.32`, loopback `10.20.10.1/32`).

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab04-sr-mpls-remote-pe.clab.yml`](lab04-sr-mpls-remote-pe.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab04-sr-mpls-remote-pe

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab04-sr-mpls-remote-pe.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab04-sr-mpls-remote-pe.clab.yml

# 3. Verify the baseline starting state (Headend ESIs & Cust-A live; ixr-b1/b2 & Cust-B Epipes unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to extend SR-MPLS & EVPN-VPWS to ixr-b1/ixr-b2 and add Cust-B Epipes

# 5. Run the full completion verification suite
./scripts/verify.sh

# 6. Run full verification including automated PE colo ESI failover & guaranteed port recovery
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab04-sr-mpls-remote-pe.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`, `make verify-failover`) are also available in this directory. Complete reference configs for `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b` are saved in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia SR OS routers** (`sr1a`, `sr1b`, `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`): Connect via SSH (`admin` / `admin`), e.g. `ssh admin@clab-lab04-sr-mpls-remote-pe-ixr-b1`.
- **Nokia SR Linux** (`agg1`): Connect via SSH (`admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab04-sr-mpls-remote-pe-agg1`.
- **FRR customer routers** (`custA-colo`, `custB-colo`, `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2`): Open via right-click -> **Shell** in VS Code Containerlab (or open a container shell from your host terminal).

### Step 1 — Verify Customer A as a working reference

Confirm Customer A already operates end-to-end over SR-MPLS, iBGP EVPN, and dual-PE ECMP aliasing.

On `ce-a1`:

```sh
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

On `ixr-a1`, inspect the working remote PE blueprint — IS-IS adjacency, SR-ISIS Prefix-SIDs, `isis (0)` MPLS tunnels, iBGP EVPN RR sessions, and Epipe `101` dual-PE ECMP aliasing across both `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`):

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
show router bgp summary family evpn
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
```

On `sr1a`, verify BOTH `lag-1`/`ESI-CUSTA-COLO` AND `lag-2`/`ESI-CUSTB-COLO` are already up from Lab 3 alongside `CORE-EVPN` and Customer A's Epipes:

```text
show lag 1
show lag 2
show service oper-group "CORE-EVPN"
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

On `agg1`, confirm all four underlay `mac-vrf-ixr-*` bridges and `mtu 9212` ports are operational:

```text
show network-instance summary
info from state interface ethernet-1/* mtu
```

### Step 2 — Confirm Customer B baseline state

On `custB-colo`, confirm Lab 3's 802.3ad LACP `bond0` is ALREADY up with 2 active ports (`Partner Mac Address: 00:00:00:00:00:22`):

```sh
cat /proc/net/bonding/bond0
```

On `ce-b1`, confirm pings to `custB-colo` currently fail (`100% packet loss`) because `ixr-b1`/`ixr-b2` do not yet participate in SR-MPLS or EVPN-VPWS:

```sh
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

On `ixr-b1`, confirm base ports (`1/1/c1/1` `mtu 9000`, `1/1/c2/1` access) and base interfaces (`system` `10.0.0.21/32`, `to-sr1a` `10.0.201.1/31`) are ready while IS-IS, BGP, and Epipes are not yet configured:

```text
admin show configuration
show router interface
show router isis adjacency
show service service-using
```

### Step 3 — Build SR-MPLS underlay (IS-IS L2 & SR-ISIS) on `ixr-b1` and `ixr-b2`

Configure the shared SRGB (`16000–23999`), IS-IS Level-2 with wide metrics, and unique IPv4 Node-SIDs (`121` -> `16121` on `ixr-b1`, `122` -> `16122` on `ixr-b2`).

On `ixr-b1`:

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

On `ixr-b2`:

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
commit
exit all
```

Verify IS-IS L2 adjacencies, all 6 SR-ISIS Node-SIDs (`16101`–`16122`), and 5 remote `isis (0)` MPLS tunnels on `ixr-b1` (and optionally `ixr-b2`):

```text
show router isis adjacency
show router isis prefix-sids
show router tunnel-table protocol isis
```

### Step 4 — Establish iBGP EVPN Route Reflection on `ixr-b1` and `ixr-b2`

Peer each remote PE with both Route Reflectors (`sr1a` `10.0.0.1` and `sr1b` `10.0.0.2`) using `AS 65000` and `family evpn true`.

On `ixr-b1`:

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
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend RR & ESI PE-A)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend RR & ESI PE-B)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

On `ixr-b2`:

```text
configure global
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
router "Base" bgp neighbor "10.0.0.1" description "sr1a (Headend RR & ESI PE-A)"
router "Base" bgp neighbor "10.0.0.1" group "ibgp-rr"
router "Base" bgp neighbor "10.0.0.2" description "sr1b (Headend RR & ESI PE-B)"
router "Base" bgp neighbor "10.0.0.2" group "ibgp-rr"
commit
exit all
```

Verify both RR sessions are `Established` on `ixr-b1` (and check all 5 Established peers on `sr1a`):

```text
show router bgp summary family evpn
```

### Step 5 — Provision Customer B EVPN-VPWS Epipes (`201` & `202`) with `ecmp 2` aliasing

Bind the already-up headend `lag-2` VLANs (`lag-2:11` and `lag-2:12`) on `sr1a` & `sr1b` and the untagged remote access ports (`1/1/c2/1`) on `ixr-b1` & `ixr-b2` into RFC 8214 EVPN-VPWS Epipes `201` and `202`.

On `sr1a`:

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b1)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20101"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo VLAN 11 (ESI-CUSTB-COLO -> ixr-b1)"
service epipe "CUST-B-SITE1" sap lag-2:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20201"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo VLAN 12 (ESI-CUSTB-COLO -> ixr-b2)"
service epipe "CUST-B-SITE2" sap lag-2:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

On `sr1b` (same service definitions with `sr1b`'s unique per-PE Route Distinguishers `65000:20102` and `65000:20202`):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b1)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20102"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap lag-2:11 description "Cust-B Colo VLAN 11 (ESI-CUSTB-COLO -> ixr-b1)"
service epipe "CUST-B-SITE1" sap lag-2:11 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ESI-CUSTB-COLO <-> ixr-b2)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20202"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap lag-2:12 description "Cust-B Colo VLAN 12 (ESI-CUSTB-COLO -> ixr-b2)"
service epipe "CUST-B-SITE2" sap lag-2:12 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

On `ixr-b1` (`Epipe 201`, local `eth-tag 201` <-> remote `eth-tag 11`, `ecmp 2` aliasing):

```text
configure global
service epipe "CUST-B-SITE1" customer "1"
service epipe "CUST-B-SITE1" service-id 201
service epipe "CUST-B-SITE1" description "Cust-B Site 1 RFC 8214 EVPN-VPWS (ixr-b1 <-> ESI-CUSTB-COLO)"
service epipe "CUST-B-SITE1" bgp 1 route-distinguisher "65000:20121"
service epipe "CUST-B-SITE1" bgp 1 route-target export "target:65000:201"
service epipe "CUST-B-SITE1" bgp 1 route-target import "target:65000:201"
service epipe "CUST-B-SITE1" bgp-evpn evi 201
service epipe "CUST-B-SITE1" bgp-evpn local-attachment-circuit "site-b1" eth-tag 201
service epipe "CUST-B-SITE1" bgp-evpn remote-attachment-circuit "colo-b1" eth-tag 11
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE1" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE1" sap 1/1/c2/1 description "Cust-B Site 1 CE untagged access (ce-b1:eth1)"
service epipe "CUST-B-SITE1" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE1" admin-state enable
commit
exit all
```

On `ixr-b2` (`Epipe 202`, local `eth-tag 202` <-> remote `eth-tag 12`, `ecmp 2` aliasing):

```text
configure global
service epipe "CUST-B-SITE2" customer "1"
service epipe "CUST-B-SITE2" service-id 202
service epipe "CUST-B-SITE2" description "Cust-B Site 2 RFC 8214 EVPN-VPWS (ixr-b2 <-> ESI-CUSTB-COLO)"
service epipe "CUST-B-SITE2" bgp 1 route-distinguisher "65000:20222"
service epipe "CUST-B-SITE2" bgp 1 route-target export "target:65000:202"
service epipe "CUST-B-SITE2" bgp 1 route-target import "target:65000:202"
service epipe "CUST-B-SITE2" bgp-evpn evi 202
service epipe "CUST-B-SITE2" bgp-evpn local-attachment-circuit "site-b2" eth-tag 202
service epipe "CUST-B-SITE2" bgp-evpn remote-attachment-circuit "colo-b2" eth-tag 12
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 ecmp 2
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution filter
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 auto-bind-tunnel resolution-filter sr-isis true
service epipe "CUST-B-SITE2" bgp-evpn mpls 1 admin-state enable
service epipe "CUST-B-SITE2" sap 1/1/c2/1 description "Cust-B Site 2 CE untagged access (ce-b2:eth1)"
service epipe "CUST-B-SITE2" sap 1/1/c2/1 admin-state enable
service epipe "CUST-B-SITE2" admin-state enable
commit
exit all
```

### Step 6 — Verify ECMP Aliasing, End-to-End Traffic & Live PE Failover

On `ixr-b1` (and repeat with `202` on `ixr-b2`), confirm Type-1 EAD routes and 2-way SR-ISIS ECMP aliasing toward BOTH `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`):

```text
show service id 201 base
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
show router bgp routes evpn auto-disc
```

On `ce-b1`, verify hub-and-spoke reachability and strict isolation from Customer A:

```sh
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

Test live PE failover by shutting `sr1a`'s Customer B colo port (`1/1/c4/1`), confirming `ixr-b1` withdraws `10.0.0.1` and forwards 100% via `sr1b` (`10.0.0.2`, transiting `sr1a` as an SR-MPLS LSR via Node-SID `16102`) with 0% loss:

```text
configure global
port 1/1/c4/1 admin-state disable
commit
exit all
```

Restore `1/1/c4/1` on `sr1a` after verifying failover:

```text
configure global
port 1/1/c4/1 admin-state enable
commit
exit all
```

Finally, run the full automated verification suites from a host terminal:

```bash
./scripts/verify.sh
./scripts/verify.sh --failover
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab04-sr-mpls-remote-pe.clab.yml --cleanup`.
