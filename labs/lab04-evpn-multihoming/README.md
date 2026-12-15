# Lab 4 — EVPN Multihoming (All-Active ESI, LACP & Aliasing)

A 13-node Nokia Containerlab topology demonstrating **RFC 7432 / RFC 8214 EVPN All-Active Multihoming** across a redundant pair of **Nokia 7750 SR-1** headend PEs (`sr1a` and `sr1b`), four remote **Nokia 7250 IXR-e2n** access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`), a **Nokia SR Linux** underlay aggregation switch (`agg1`), and dual-homed colocated customer routers (`custA-colo`, `custB-colo`) running standard **IEEE 802.3ad LACP (`bond0`)**.

By assigning identical LACP parameters (`system-id`, `system-priority`, `administrative-key`) and a shared 10-byte **Ethernet Segment Identifier (ESI)** on both `sr1a` and `sr1b`, the dual-homed customer router sees a single logical switch without MC-LAG proprietary signaling. Both headend PEs advertise **EVPN Type-1 (EAD/ES & EAD/EVI)** and **Type-4 (ES)** routes over iBGP EVPN, allowing every remote `7250 IXR-e2n` to perform **All-Active ECMP aliasing (`ecmp 2`)** across both SR-ISIS tunnels (`16101` and `16102`) and seamlessly survive a headend PE or link failure with zero packet loss.

**Hands-on design**: The entire SR-MPLS underlay (IS-IS L2 + SR-ISIS Node-SIDs), iBGP EVPN Route Reflection (`AS 65000`), `CORE-EVPN` oper-group protection, `agg1`, all FRR routers, and **all of Customer A** (`lag-1`, `ESI-CUSTA-COLO`, and Epipes `101`/`102`) start pre-configured and working out of the box as a live reference. **Customer B** starts with underlay and iBGP EVPN up, but without `lag-2`, `ESI-CUSTB-COLO`, or EVPN-VPWS Epipes `201`/`202` — so you can build EVPN multihoming step-by-step on `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2`. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Guides**:
> - **Standalone Browser Guide**: Open [`guide.html`](guide.html) in any browser for interactive topology inspection, packet-flow diagrams, progress tracking, and one-click CLI copy.
> - **VS Code Lab Guide**: Open [`lab04-evpn-multihoming.clab.md`](lab04-evpn-multihoming.clab.md) in the VS Code Containerlab extension for paginated steps and clickable node/command controls.

---

## Learning Objectives

1. **Build Multi-Chassis 802.3ad LACP Without Proprietary MC-LAG**: Configure matching `lag-2` (`system-id 00:00:00:00:00:22`, `system-priority 32768`, `administrative-key 200`, `lacp-xmit-interval fast`) on `sr1a` and `sr1b`, protected by `monitor-oper-group "CORE-EVPN"` and `standby-signaling lacp`.
2. **Provision All-Active EVPN Ethernet Segments (ESI)**: Bind `lag-2` to `ethernet-segment "ESI-CUSTB-COLO"` (`01:00:00:00:00:02:00:00:02:00`, `multi-homing-mode all-active`) on both headend PEs and inspect **EVPN Type-4 (ES)** and **Type-1 (EAD/ES)** route exchange.
3. **Deploy Multihomed RFC 8214 EVPN-VPWS with Dual-PE Aliasing**: Configure `CUST-B-SITE1` (`201`) and `CUST-B-SITE2` (`202`) on `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2` with `ecmp 2` over `sr-isis` auto-bind tunnels and verify Type-1 **EAD/EVI** aliasing to both `10.0.0.1` and `10.0.0.2`.
4. **Prove Fast Failover & SR-MPLS Transit Reroute**: Shut `sr1a`'s colo port `1/1/c4/1`, observe immediate EVPN Type-1 withdrawal shifting remote PEs to `sr1b` (with `ixr-b1` transiting `sr1a` as an SR-MPLS LSR toward `sr1b` Node-SID `16102`) at 0% packet loss, then restore and verify full recovery.

---

## Topology

![Lab 4 Topology](images/topology.svg)

---

## Addressing, SR-MPLS, ESI & EVPN-VPWS Mapping

Management network: `lab04-evpn-multihoming-mgmt` (`172.20.44.0/24`).

### SP Underlay & Control Plane (Pre-configured Across All 6 SP Routers)

| Node | Platform | System IP / Router-ID | SR Node-SID (Label) | Underlay Interfaces | iBGP EVPN Role (`AS 65000`) | Starting State |
|---|---|---|---|---|---|---|
| `sr1a` | `7750 SR-1` | `10.0.0.1/32` | `101` (`16101`) | `c1/1` (`10.0.11.0/31`, `mtu 9000`) · `c2/1:101` (`10.0.101.0/31`) · `c2/1:201` (`10.0.201.0/31`, `mtu 9004`) | RR (`ibgp-clients`, `cluster-id 10.0.0.1`) + `ibgp-headend` | **Ref (Cust-A) / Build (Cust-B)** |
| `sr1b` | `7750 SR-1` | `10.0.0.2/32` | `102` (`16102`) | `c1/1` (`10.0.11.1/31`, `mtu 9000`) · `c2/1:102` (`10.0.102.0/31`) · `c2/1:202` (`10.0.202.0/31`, `mtu 9004`) | RR (`ibgp-clients`, `cluster-id 10.0.0.2`) + `ibgp-headend` | **Ref (Cust-A) / Build (Cust-B)** |
| `agg1` | `IXR-D2L` (SR Linux) | L2 transport only | — | `e1-1` (`sr1a`: V101, V201) · `e1-2` (`sr1b`: V102, V202) · `e1-3..6` (`ixr-*`, `mtu 9212`) | Pure L2 P2P MAC-VRFs (`mac-vrf-ixr-*`) | Pre-configured |
| `ixr-a1` | `7250 IXR-e2n` | `10.0.0.11/32` | `111` (`16111`) | `c1/1` (`10.0.101.1/31` -> `sr1a`, `mtu 9000`) | RR Client (`ibgp-rr` -> `sr1a`, `sr1b`) | Pre-configured (Reference) |
| `ixr-a2` | `7250 IXR-e2n` | `10.0.0.12/32` | `112` (`16112`) | `c1/1` (`10.0.102.1/31` -> `sr1b`, `mtu 9000`) | RR Client (`ibgp-rr` -> `sr1a`, `sr1b`) | Pre-configured (Reference) |
| `ixr-b1` | `7250 IXR-e2n` | `10.0.0.21/32` | `121` (`16121`) | `c1/1` (`10.0.201.1/31` -> `sr1a`, `mtu 9000`) | RR Client (`ibgp-rr` -> `sr1a`, `sr1b`) | **Hands-on (Epipe 201)** |
| `ixr-b2` | `7250 IXR-e2n` | `10.0.0.22/32` | `122` (`16122`) | `c1/1` (`10.0.202.1/31` -> `sr1b`, `mtu 9000`) | RR Client (`ibgp-rr` -> `sr1a`, `sr1b`) | **Hands-on (Epipe 202)** |

### Customer All-Active ESIs & EVPN-VPWS Services

| Customer | Colo ESI & LACP Parameters | Service (ID / EVI / RT) | Headend SAP (`sr1a` & `sr1b`) | Headend Eth-Tags (Local -> Remote) | Remote Access PE & SAP | Remote CE IP / Loopback | Starting State |
|---|---|---|---|---|---|---|---|
| **Cust-A** | `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`) · `lag-1` · sys-id `00:00:00:00:00:11` · key `100` | `CUST-A-SITE1` (`101` / `101` / `65000:101`) | `lag-1:11` -> `custA-colo:bond0.11` (`10.10.1.1/30`) | `11` -> `101` | `ixr-a1` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-a1` (`10.10.1.2/30` · `10.10.11.1/32`) | Pre-configured |
| **Cust-A** | `ESI-CUSTA-COLO` (shared `lag-1`) | `CUST-A-SITE2` (`102` / `102` / `65000:102`) | `lag-1:12` -> `custA-colo:bond0.12` (`10.10.2.1/30`) | `12` -> `102` | `ixr-a2` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-a2` (`10.10.2.2/30` · `10.10.12.1/32`) | Pre-configured |
| **Cust-B** | `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`) · `lag-2` · sys-id `00:00:00:00:00:22` · key `200` | `CUST-B-SITE1` (`201` / `201` / `65000:201`) | `lag-2:11` -> `custB-colo:bond0.11` (`10.20.1.1/30`) | `11` -> `201` | `ixr-b1` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-b1` (`10.20.1.2/30` · `10.20.11.1/32`) | **Hands-on** |
| **Cust-B** | `ESI-CUSTB-COLO` (shared `lag-2`) | `CUST-B-SITE2` (`202` / `202` / `65000:202`) | `lag-2:12` -> `custB-colo:bond0.12` (`10.20.2.1/30`) | `12` -> `202` | `ixr-b2` (`sap 1/1/c2/1`, `ecmp 2`) | `ce-b2` (`10.20.2.2/30` · `10.20.12.1/32`) | **Hands-on** |

Colo loopbacks: `custA-colo` `10.10.10.1/32`, `custB-colo` `10.20.10.1/32`.

---

## Quickstart

**Option A — VS Code Containerlab TopoViewer (Recommended):** Open [`lab04-evpn-multihoming.clab.yml`](lab04-evpn-multihoming.clab.yml) in VS Code and click the **▶ Play (Deploy)** button on the TopoViewer toolbar (see [`../../getting-started.html`](../../getting-started.html) for setup). When finished, click **■ Stop / Destroy (with cleanup)** on the toolbar.

**Option B — Standard Containerlab CLI:**

```bash
cd labs/lab04-evpn-multihoming

# 1. Deploy the 13-node Containerlab topology
sudo containerlab deploy -t lab04-evpn-multihoming.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab04-evpn-multihoming.clab.yml

# 3. Verify the baseline starting state (Cust-A ESI & aliasing live, Cust-B unconfigured)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below to build Cust-B All-Active ESI, LACP & EVPN-VPWS

# 5. Run the full completion verification suite
./scripts/verify.sh

# 6. Run full verification including automated PE colo ESI failover & guaranteed port recovery
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab04-evpn-multihoming.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`, `make verify-failover`) are also available in this directory. Complete reference configs for `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2` are saved in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia SR OS routers** (`sr1a`, `sr1b`, `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`): Connect via SSH (`admin` / `admin`), e.g. `ssh admin@clab-lab04-evpn-multihoming-sr1a`.
- **Nokia SR Linux** (`agg1`): Connect via SSH (`admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab04-evpn-multihoming-agg1`.
- **FRR customer routers** (`custA-colo`, `custB-colo`, `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2`): Open via right-click -> **Shell** in VS Code Containerlab (or open a container shell from your host terminal).

### Step 1 — Verify Customer A as a working reference

Confirm Customer A has full hub-and-spoke reachability over All-Active `ESI-CUSTA-COLO`.

On `ce-a1`:

```sh
ping -c 3 -W 2 -I 10.10.11.1 10.10.10.1
ping -c 3 -W 2 -I 10.10.11.1 10.10.12.1
```

On `custA-colo`, inspect 802.3ad LACP `bond0` (`Number of ports: 2` and `Partner Mac Address: 00:00:00:00:00:11`):

```sh
cat /proc/net/bonding/bond0
```

On `sr1a`, inspect the working `lag-1`, `ESI-CUSTA-COLO`, `CORE-EVPN` oper-group, and EVPN Type-4 ES route from `sr1b` (`10.0.0.2`):

```text
show lag 1
show service oper-group "CORE-EVPN"
show service system bgp-evpn ethernet-segment name "ESI-CUSTA-COLO"
show router bgp routes evpn eth-seg
```

On `ixr-a1`, confirm dual-PE ECMP aliasing across both `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`) over `isis:` SR-MPLS tunnels:

```text
show service id 101 evpn-mpls esi 01:00:00:00:00:01:00:00:01:00
show router bgp routes evpn auto-disc
```

### Step 2 — Confirm Customer B baseline state

On `custB-colo`, confirm `bond0` has no active LACP partner (`00:00:00:00:00:22`) yet:

```sh
cat /proc/net/bonding/bond0
```

On `ce-b1`, confirm pings to `custB-colo` fail (`100% packet loss`):

```sh
ping -c 2 -W 1 -I 10.20.11.1 10.20.10.1
```

On `ixr-b1`, verify IS-IS/SR-ISIS and iBGP EVPN are already up while no `epipe` service exists yet:

```text
show router isis prefix-sids
show router bgp summary family evpn
show service service-using
```

### Step 3 — Configure All-Active `lag-2` and `ESI-CUSTB-COLO` on `sr1a` and `sr1b`

On `sr1a` (`port 1/1/c4/1` is already `mode access`, `encap-type dot1q`, `admin-state enable`):

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 32768
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 100
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:02:00:00:02:00
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

On `sr1b` (identical `system-id`, `system-priority`, `administrative-key`, and ESI; `priority 200` on `1/1/c4/1`):

```text
configure global
lag "lag-2" description "EVPN All-Active ESI-CUSTB-COLO LAG to custB-colo:bond0"
lag "lag-2" mode access
lag "lag-2" encap-type dot1q
lag "lag-2" lacp-xmit-interval fast
lag "lag-2" standby-signaling lacp
lag "lag-2" monitor-oper-group "CORE-EVPN"
lag "lag-2" lacp mode active
lag "lag-2" lacp system-priority 32768
lag "lag-2" lacp system-id 00:00:00:00:00:22
lag "lag-2" lacp administrative-key 200
lag "lag-2" port 1/1/c4/1 priority 200
lag "lag-2" admin-state enable
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" esi 01:00:00:00:00:02:00:00:02:00
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" multi-homing-mode all-active
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" df-election service-carving-mode auto
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" association lag "lag-2"
top
service system bgp evpn ethernet-segment "ESI-CUSTB-COLO" admin-state enable
commit
exit all
```

Verify `custB-colo` `bond0` converges to `Number of ports: 2` with `Partner Mac Address: 00:00:00:00:00:22`, and check `ESI-CUSTB-COLO` + EVPN Type-4 ES routes on `sr1a`:

```text
show lag 2
show service system bgp-evpn ethernet-segment name "ESI-CUSTB-COLO"
show router bgp routes evpn eth-seg
```

### Step 4 — Configure Customer B EVPN-VPWS Epipes on `sr1a` and `sr1b`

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

On `sr1b` (same service config with unique per-PE Route Distinguishers `65000:20102` and `65000:20202`):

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

### Step 5 — Configure Customer B EVPN-VPWS Epipes on `ixr-b1` and `ixr-b2`

On `ixr-b1`:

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

On `ixr-b2`:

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

On `ixr-b1`, verify dual-PE ECMP aliasing over SR-ISIS tunnels to BOTH `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`):

```text
show service id 201 evpn-mpls esi 01:00:00:00:00:02:00:00:02:00
show router bgp routes evpn auto-disc
```

On `ce-b1`, verify hub-and-spoke reachability and strict isolation from Customer A:

```sh
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

Test live PE failover by shutting `sr1a`'s Customer B colo port (`1/1/c4/1`), confirming `ixr-b1` withdraws `10.0.0.1` and forwards 100% via `sr1b` (`10.0.0.2`) with 0% loss, then restoring `1/1/c4/1`:

```text
configure global
port 1/1/c4/1 admin-state disable
commit
exit all
```

Restore after verifying failover:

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

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code TopoViewer or run `sudo containerlab destroy -t lab04-evpn-multihoming.clab.yml --cleanup`.
