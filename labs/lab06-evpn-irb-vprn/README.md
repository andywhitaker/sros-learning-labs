# Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs (`VPRN-100` & `VPRN-200`)

A 13-node Nokia Containerlab topology evolving Lab 5's Layer 2 EVPN-MPLS E-LAN fabric into **Layer 3 Integrated Routing and Bridging (EVPN-IRB)** with isolated **Multi-Tenant Customer VPRNs (`VPRN-100` & `VPRN-200`)**.

All four remote **Nokia 7250 IXR-e2n** access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`) remain pure Layer 2 EVPN-MPLS E-LAN bridges (`VPLS-100` and `VPLS-200`) over Segment Routing (SR-ISIS). At the Headend, redundant **Nokia 7750 SR-1** PEs (`sr1a` and `sr1b`) bind each `routed-vpls` to a dedicated tenant `vprn` using a **distributed Anycast IRB gateway** (`10.10.0.1/24` with MAC `00:00:5e:00:01:01` for Customer A; `10.20.0.1/24` with MAC `00:00:5e:00:02:01` for Customer B), synchronize dual-homed LACP ARP tables via **`EvL[I]` (`evpn-local-es`)**, and exchange per-PE VPRN prefixes over **MP-BGP `vpn-ipv4` over SR-ISIS**.

**Hands-on design**: All four remote access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`), `agg1`, all six customer FRR routers (`custA-colo`, `custB-colo`, `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2`), and Customer A's full Layer 3 stack (`VPLS-100` `routed-vpls` + `VPRN-100` on `sr1a` & `sr1b`) start pre-configured as a live working reference. Customer B starts with Layer 2 `VPLS-200` running across all PEs, **without `routed-vpls` or `VPRN-200`** on `sr1a` and `sr1b`, so you can build Customer B's distributed Anycast IRB and L3 VPRN step-by-step. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Lab Guides**: Open [`guide.html`](guide.html) in any browser for the standalone interactive walkthrough (with clickable topology inspection and progress tracking), or open [`lab06-evpn-irb-vprn.clab.md`](lab06-evpn-irb-vprn.clab.md) in the VS Code Containerlab extension.

---

## Learning Objectives

1. **Bind L2 EVPN-MPLS E-LAN to L3 VPRNs (`routed-vpls`)**: Upgrade Customer B's Layer 2 `VPLS-200` on `sr1a` and `sr1b` into a routed VPLS and attach an Anycast IRB interface inside `VPRN-200`.
2. **Deploy Distributed Anycast IRB Gateways**: Configure identical gateway IP (`10.20.0.1/24`) and Anycast MAC (`00:00:5e:00:02:01`) across `sr1a` and `sr1b` so remote access PEs automatically forward to the closest Headend PE by IGP metric.
3. **Verify `EvL[I]` ARP Synchronization on All-Active ESIs**: Inspect how `layer-3-neighbor-synchronization` and `evpn-local-es` keep dual-homed LACP ARP entries (`custB-colo` `10.20.0.10`) synchronized between `sr1a` and `sr1b`.
4. **Route Across MP-BGP `vpn-ipv4` Over SR-ISIS & Enforce VRF Isolation**: Exchange per-PE VPRN loopbacks (`10.20.254.1/32` & `10.20.254.2/32`) over MP-BGP `vpn-ipv4`, verify inter-site loopback routing (`ce-b1` <-> `ce-b2` <-> `custB-colo`), confirm strict `VPRN-100` <-> `VPRN-200` isolation, and test live Anycast IRB PE failover.

### Key Concepts in This Lab

- **What `routed-vpls` + IRB actually does**: In Lab 5, `VPLS-200` was a pure Layer 2 virtual switch—hosts could only communicate inside `10.20.0.0/24`. Enabling `routed-vpls` and binding an **IRB (Integrated Routing and Bridging)** interface inside `VPRN-200` connects that Layer 2 EVPN switch directly to a Layer 3 customer router internally on the PE—just like a virtual SVI/RVI on a Layer 3 switch.
- **Distributed Anycast Gateway (`anycast-mac`)**: Instead of active/standby VRRP or separate gateway IPs per PE, `sr1a` and `sr1b` share the **exact same gateway IP (`10.20.0.1/24`)** AND the **exact same virtual MAC (`00:00:5e:00:02:01`)**. Remote access PEs automatically forward to whichever headend is closest by IGP metric, and if `sr1a` fails, `sr1b` already owns the same IP and MAC—so hosts keep routing without ever needing to re-ARP.
- **`EvL[I]` ARP/ND Synchronization**: Because `custB-colo` is dual-homed Active/Active across `sr1a` and `sr1b` over LACP `bond0` (from Lab 3), an ARP reply from `custB-colo` may arrive on `sr1a` while the next return packet routes through `sr1b`. Enabling `evpn-local-es` ARP synchronization (`EvL[I]` in `show router 200 arp`) syncs ARP entries between `sr1a` and `sr1b` using **EVPN Type-2 MAC+IP routes**, so `sr1b` already knows the host's MAC immediately.
- **VPRN & MP-BGP `vpn-ipv4` — RD vs. RT in plain English**: A **VPRN** (Nokia's name for an MPLS L3VPN VRF) gives each tenant an isolated routing table. When PEs exchange customer routes over **MP-BGP `vpn-ipv4`**:
  - **Route Distinguisher (RD)** (`65000:20011` on `sr1a`, `65000:20012` on `sr1b`) is a per-PE prefix tag that makes overlapping customer IP ranges unique inside BGP so two tenants can safely use identical private subnets without colliding.
  - **Route Target (RT)** (`target:65000:100` vs. `target:65000:200`) is the BGP import/export policy tag that controls *which* VRFs share routes—keeping Customer A (`VPRN-100`) and Customer B (`VPRN-200`) strictly isolated.

---

## Topology

![Lab 6 Topology](images/topology.svg)

---

## Addressing, EVPN-IRB & VPRN Mapping

Management network: `lab06-evpn-irb-vprn-mgmt` (`172.20.46.0/24`).

### SP Underlay & Service Mapping (AS `65000`, SRGB `16000–23999`)

| Node | Platform | System IP / SID | Underlay Links | EVPN / VPRN Services | Starting State |
|---|---|---|---|---|---|
| `sr1a` | `7750 SR-1` | `10.255.0.11/32` (`16011`) | `c1/1` (`10.0.11.0/31` -> `sr1b`), `c2/1:101` (`10.0.101.0/31`), `c2/1:201` (`10.0.201.0/31`) | RR `.11`; `VPLS-100` + `VPRN-100` (`10.10.254.1/32`); `VPLS-200` -> **add `routed-vpls` + `VPRN-200` (`10.20.254.1/32`)** | **Hands-on** |
| `sr1b` | `7750 SR-1` | `10.255.0.12/32` (`16012`) | `c1/1` (`10.0.11.1/31` -> `sr1a`), `c2/1:102` (`10.0.102.0/31`), `c2/1:202` (`10.0.202.0/31`) | RR `.12`; `VPLS-100` + `VPRN-100` (`10.10.254.2/32`); `VPLS-200` -> **add `routed-vpls` + `VPRN-200` (`10.20.254.2/32`)** | **Hands-on** |
| `agg1` | SR Linux `ixrd2l` | L2 only (MTU `9212`) | `e1-1` (V101/201 -> `sr1a`), `e1-2` (V102/202 -> `sr1b`), `e1-3`..`e1-6` (untagged -> IXRs) | 4x P2P MPLS underlay `mac-vrf-ixr-*` | Pre-configured |
| `ixr-a1` | `7250 IXR-e2n` | `10.255.0.31/32` (`16031`) | `c1/1` (`10.0.101.1/31` -> `sr1a` via `agg1:e1-3`), `c2/1` -> `ce-a1` | L2 EVPN-MPLS `VPLS-100` (`10100`, EVI `100`) | Reference |
| `ixr-a2` | `7250 IXR-e2n` | `10.255.0.32/32` (`16032`) | `c1/1` (`10.0.102.1/31` -> `sr1b` via `agg1:e1-4`), `c2/1` -> `ce-a2` | L2 EVPN-MPLS `VPLS-100` (`10100`, EVI `100`) | Reference |
| `ixr-b1` | `7250 IXR-e2n` | `10.255.0.41/32` (`16041`) | `c1/1` (`10.0.201.1/31` -> `sr1a` via `agg1:e1-5`), `c2/1` -> `ce-b1` | L2 EVPN-MPLS `VPLS-200` (`10200`, EVI `200`) | Reference |
| `ixr-b2` | `7250 IXR-e2n` | `10.255.0.42/32` (`16042`) | `c1/1` (`10.0.202.1/31` -> `sr1b` via `agg1:e1-6`), `c2/1` -> `ce-b2` | L2 EVPN-MPLS `VPLS-200` (`10200`, EVI `200`) | Reference |

### Customer VPRN & Anycast IRB Parameters

| Tenant | VPRN / RT | VPRN RDs (`sr1a` / `sr1b`) | Anycast IRB IP & MAC | VPRN Loopbacks (`sr1a` / `sr1b`) | Customer Hosts & Site Loopbacks | Status |
|---|---|---|---|---|---|---|
| **Cust-A** | `VPRN-100` (`100`) / `target:65000:100` | `65000:10011` / `65000:10012` | `10.10.0.1/24` · `00:00:5e:00:01:01` | `10.10.254.1/32` / `10.10.254.2/32` | `custA-colo` `.0.10` (Lo `.10.1`), `ce-a1` `.0.11` (Lo `.11.1`), `ce-a2` `.0.12` (Lo `.12.1`) | Reference |
| **Cust-B** | `VPRN-200` (`200`) / `target:65000:200` | `65000:20011` / `65000:20012` | `10.20.0.1/24` · `00:00:5e:00:02:01` | `10.20.254.1/32` / `10.20.254.2/32` | `custB-colo` `.0.10` (Lo `.10.1`), `ce-b1` `.0.11` (Lo `.11.1`), `ce-b2` `.0.12` (Lo `.12.1`) | **Hands-on** |

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab06-evpn-irb-vprn.clab.yml`](lab06-evpn-irb-vprn.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab06-evpn-irb-vprn

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab06-evpn-irb-vprn.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab06-evpn-irb-vprn.clab.yml

# 3. Verify the baseline starting state (Cust-A VPRN-100 working, Cust-B L2-only)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to enable routed-vpls & build VPRN-200 on sr1a and sr1b

# 5. Run the full completion verification suite
./scripts/verify.sh

# 6. Run live Anycast IRB PE failover & automatic recovery verification
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab06-evpn-irb-vprn.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`, `make verify-failover`) are also available in this directory. Reference solution configs for `sr1a` and `sr1b` are saved in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia routers:** Connect via SSH to SR OS routers (`sr1a`, `sr1b`, `ixr-*` — `admin` / `admin`) and SR Linux (`agg1` — `admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab06-evpn-irb-vprn-sr1a`.
- **FRR customer routers:** Open `ce-*` and `cust*-colo` via right-click -> **Shell** in VS Code Containerlab (or `docker exec -it clab-lab06-evpn-irb-vprn-<node> sh`).

### Step 1 & Step 2 — Review Topology & Packet Walk

Every customer router has only a single default route (`0.0.0.0/0`) pointing to its tenant's SP Anycast IRB (`10.10.0.1` or `10.20.0.1`). When `ce-b1` (`10.20.11.1`) pings `sr1b`'s `VPRN-200` loopback (`10.20.254.2`):

1. `ce-b1` sends an untagged Ethernet frame with destination MAC `00:00:5e:00:02:01` (Anycast IRB MAC) into `ixr-b1:1/1/c2/1`.
2. `ixr-b1` (`VPLS-200`) resolves `00:00:5e:00:02:01` via EVPN Type-2 to the closest Headend PE (`sr1a`, IGP metric `100` vs `110` for `sr1b`) and pushes `[SR Node-SID 16011 | EVPN-MPLS VPLS-200 label]`.
3. `agg1` (`mac-vrf-ixr-b1`) bridges the MPLS frame onto underlay VLAN `201` toward `sr1a:1/1/c2/1:201`.
4. `sr1a` pops the EVPN-MPLS label, terminates MAC `00:00:5e:00:02:01` at `routed-vpls` -> `irb-custB`, and performs a Layer 3 FIB lookup inside `VPRN-200`.
5. `VPRN-200` matches `10.20.254.2/32` learned from `sr1b` via **MP-BGP `vpn-ipv4`**, pushes `[SR Node-SID 16012 | VPRN-200 VPN label]`, and forwards across `1/1/c1/1` to `sr1b`.
6. `sr1b` delivers the packet to `lo-vprn200` (`10.20.254.2/32`) and routes the Echo Reply back to `10.20.11.1` via `VPRN-200` -> `irb-custB` -> `VPLS-200` -> `ixr-b1` -> `ce-b1`.

### Step 3 — Verify Underlay & Customer A (`VPRN-100`) Reference

On `agg1` (`ssh admin@clab-lab06-evpn-irb-vprn-agg1`, `admin` / `NokiaSrl1!`), verify all four underlay MAC-VRFs are up:

```text
show network-instance summary
```

On `sr1a` (`ssh admin@clab-lab06-evpn-irb-vprn-sr1a`), verify SR-ISIS Prefix-SIDs, `evpn` + `vpn-ipv4` iBGP sessions, `ESI-CUSTA/B-COLO`, and Customer A's working `VPRN-100` reference:

```text
show router isis prefix-sids
show router bgp summary family evpn
show router bgp summary family vpn-ipv4
show service system bgp-evpn ethernet-segment
show service service-using
show router 100 route-table
show router 100 arp
```

On `ce-a1`, verify Customer A's Anycast IRB, cross-site loopback routing, and MP-BGP `vpn-ipv4` loopbacks all work:

```sh
ping -c 3 -W 2 10.10.0.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.254.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.254.2
```

### Step 4 — Confirm Customer B Baseline (`VPLS-200` L2-Only, No `VPRN-200`)

On `ce-b1`, confirm flat `/24` L2 switching across `VPLS-200` already works while L3 Anycast IRB (`10.20.0.1`) and loopback routing fail:

```sh
ping -c 3 -W 2 10.20.0.12
ping -c 2 -W 1 10.20.0.1
ping -c 2 -W 1 -I 10.20.11.1 10.20.12.1
```

On `sr1a`, confirm `VPLS-200` exists without `routed-vpls` and `VPRN-200` does not exist yet:

```text
show service service-using
configure read-only
info service vpls "VPLS-200"
exit all
```

Optionally run the baseline check from a host terminal:

```bash
./scripts/verify.sh --baseline
```

### Step 5 — Enable `routed-vpls` & Build `VPRN-200` on `sr1a`

Connect via `ssh admin@clab-lab06-evpn-irb-vprn-sr1a` (`admin` / `admin`) and enable `routed-vpls` on `VPLS-200` (allowing the L2 virtual switch to hand packets internally to an L3 router interface, like a virtual SVI/RVI). Then build `VPRN-200` with:
- **Unique RD (`65000:20011`)** so `sr1a`'s routes stay distinct in BGP, and **tenant RT (`target:65000:200`)** so only Customer B VRFs import/export them;
- **Distributed Anycast IRB (`10.20.0.1/24`, MAC `00:00:5e:00:02:01`)** plus `evpn-local-es` **`EvL[I]` ARP sync** (so ARP learned on `sr1a` over dual-homed LACP `bond0` is shared with `sr1b` via EVPN Type-2 MAC+IP routes);
- **VPRN loopback (`lo-vprn200`, `10.20.254.1/32`)** and Customer B site loopback static routes:

```text
configure global
service vpls "VPLS-200" description "Customer B Routed EVPN-MPLS VPLS (VPRN-200 IRB)"
service vpls "VPLS-200" routed-vpls
top
service vprn "VPRN-200" customer "1"
service vprn "VPRN-200" service-id 200
service vprn "VPRN-200" description "Customer B L3 VPRN (Distributed Anycast IRB + MP-BGP VPN-IPv4)"
service vprn "VPRN-200" autonomous-system 65000
service vprn "VPRN-200" ecmp 4
service vprn "VPRN-200" bgp-ipvpn mpls route-distinguisher "65000:20011"
service vprn "VPRN-200" bgp-ipvpn mpls vrf-target community "target:65000:200"
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution filter
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution-filter sr-isis true
service vprn "VPRN-200" bgp-ipvpn mpls admin-state enable
service vprn "VPRN-200" interface "irb-custB" mac 00:00:5e:00:02:01
service vprn "VPRN-200" interface "irb-custB" ipv4 primary address 10.20.0.1 prefix-length 24
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp learn-dynamic false
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp advertise dynamic
top
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp evpn-local-es entry-type evpn-local-es
service vprn "VPRN-200" interface "irb-custB" admin-state enable
service vprn "VPRN-200" interface "lo-vprn200" description "sr1a VPRN-200 Loopback (advertised via MP-BGP vpn-ipv4)"
service vprn "VPRN-200" interface "lo-vprn200" loopback true
service vprn "VPRN-200" interface "lo-vprn200" ipv4 primary address 10.20.254.1 prefix-length 32
service vprn "VPRN-200" interface "lo-vprn200" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.10.1/32 route-type unicast next-hop "10.20.0.10" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.11.1/32 route-type unicast next-hop "10.20.0.11" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.12.1/32 route-type unicast next-hop "10.20.0.12" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

Verify on `sr1a`:

```text
show service id 200 base
show router 200 interface
show router 200 route-table
```

### Step 6 — Enable `routed-vpls` & Build `VPRN-200` on `sr1b`

Connect via `ssh admin@clab-lab06-evpn-irb-vprn-sr1b` (`admin` / `admin`) and mirror the configuration with unique RD `65000:20012` (so `sr1b`'s BGP `vpn-ipv4` routes stay distinct from `sr1a`'s) and `lo-vprn200` `10.20.254.2/32`, while keeping the **exact same Anycast IRB IP (`10.20.0.1/24`) and MAC (`00:00:5e:00:02:01`)** so hosts never need to re-ARP if a PE fails:

```text
configure global
service vpls "VPLS-200" description "Customer B Routed EVPN-MPLS VPLS (VPRN-200 IRB)"
service vpls "VPLS-200" routed-vpls
top
service vprn "VPRN-200" customer "1"
service vprn "VPRN-200" service-id 200
service vprn "VPRN-200" description "Customer B L3 VPRN (Distributed Anycast IRB + MP-BGP VPN-IPv4)"
service vprn "VPRN-200" autonomous-system 65000
service vprn "VPRN-200" ecmp 4
service vprn "VPRN-200" bgp-ipvpn mpls route-distinguisher "65000:20012"
service vprn "VPRN-200" bgp-ipvpn mpls vrf-target community "target:65000:200"
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution filter
service vprn "VPRN-200" bgp-ipvpn mpls auto-bind-tunnel resolution-filter sr-isis true
service vprn "VPRN-200" bgp-ipvpn mpls admin-state enable
service vprn "VPRN-200" interface "irb-custB" mac 00:00:5e:00:02:01
service vprn "VPRN-200" interface "irb-custB" ipv4 primary address 10.20.0.1 prefix-length 24
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp learn-dynamic false
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp advertise dynamic
top
service vprn "VPRN-200" interface "irb-custB" vpls "VPLS-200" evpn arp evpn-local-es entry-type evpn-local-es
service vprn "VPRN-200" interface "irb-custB" admin-state enable
service vprn "VPRN-200" interface "lo-vprn200" description "sr1b VPRN-200 Loopback (advertised via MP-BGP vpn-ipv4)"
service vprn "VPRN-200" interface "lo-vprn200" loopback true
service vprn "VPRN-200" interface "lo-vprn200" ipv4 primary address 10.20.254.2 prefix-length 32
service vprn "VPRN-200" interface "lo-vprn200" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.10.1/32 route-type unicast next-hop "10.20.0.10" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.11.1/32 route-type unicast next-hop "10.20.0.11" admin-state enable
service vprn "VPRN-200" static-routes route 10.20.12.1/32 route-type unicast next-hop "10.20.0.12" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

Verify MP-BGP `vpn-ipv4` route exchange on `sr1b`:

```text
show service id 200 base
show router 200 route-table
show router bgp routes vpn-ipv4
```

### Step 7 — Verify Customer B L3 Routing, `EvL[I]` ARP Sync & VRF Isolation

On `ce-b1`, test Customer B's Anycast IRB, loopback-to-loopback routing, MP-BGP `vpn-ipv4` VPRN loopbacks, and strict isolation from Customer A (`VPRN-100`):

```sh
ping -c 3 -W 2 10.20.0.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

On `custB-colo`, generate traffic to trigger `EvL[I]` ARP sync across `sr1a` and `sr1b`:

```sh
ping -c 3 -W 2 -I 10.20.10.1 10.20.11.1
ping -c 3 -W 2 -I 10.20.10.1 10.20.254.1
ping -c 3 -W 2 -I 10.20.10.1 10.20.254.2
```

On `sr1a` and `sr1b`, confirm `EvL[I]` ARP synchronization for `10.20.0.10` (`ESI-CUSTB-COLO`)—proving that even if `custB-colo`'s ARP arrives on one PE over LACP, the peer PE learns its MAC via EVPN Type-2 MAC+IP routes:

```text
show router 200 arp
```

Run the automated completion check from a host terminal:

```bash
./scripts/verify.sh
```

### Step 8 — Test Anycast IRB PE Failover & Recovery

Shut down `VPRN-200` on `sr1a` to simulate a Headend IRB gateway failure:

```text
configure exclusive
service vprn "VPRN-200" admin-state disable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state disable
service vpls "VPLS-200" admin-state disable
port 1/1/c4/1 admin-state disable
commit
exit all
```

On `ixr-b1`, verify the EVPN-MPLS FDB entry for Anycast IRB MAC `00:00:5e:00:02:01` shifted to `sr1b` (`10.255.0.12`):

```text
show service id 10200 fdb detail
```

On `ce-b1`, confirm `10.20.0.1`, `10.20.12.1`, `10.20.10.1`, and `10.20.254.2` stay at 0% packet loss via `sr1b`:

```sh
ping -c 3 -W 2 10.20.0.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.254.2
```

Restore `VPRN-200` on `sr1a`:

```text
configure exclusive
port 1/1/c4/1 admin-state enable
service vpls "VPLS-200" bgp-evpn mpls 1 admin-state enable
service vpls "VPLS-200" admin-state enable
service vprn "VPRN-200" admin-state enable
commit
exit all
```

Or run the full automated failover & recovery suite from a host terminal:

```bash
./scripts/verify.sh --failover
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab06-evpn-irb-vprn.clab.yml --cleanup`.
