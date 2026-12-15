# Lab 7 — Managed Internet Gateway & Stateful Firewall (`VPRN-999`)

A 15-node Nokia Containerlab capstone topology adding a **Managed Internet Gateway (`VPRN-999`)** and a dual-homed **stateful `nftables` SNAT firewall (`fw1`)** onto the EVPN-IRB and multi-tenant L3VPN (`VPRN-100`/`VPRN-200`) fabric.

Upstream eBGP transit to `isp1` (`AS 65501`) terminates exclusively inside a dedicated Internet Gateway VPRN (`VPRN-999`) on `sr1a` and `sr1b`, keeping `router "Base"` across all six SP routers completely free of Internet prefixes (`0` Internet routes in `Base`) and keeping `VPRN-999` strictly isolated from private RFC1918 customer address space. Customer VPRNs break out to the Internet through dedicated per-tenant 802.1Q firewall sub-interfaces (`1/1/c5/1:1000` for Customer A, `1/1/c5/1:2000` for Customer B), where `fw1` enforces lateral tenant isolation and performs per-tenant stateful SNAT (`10.10.0.0/16 -> 198.51.100.10`, `10.20.0.0/16 -> 198.51.100.20`) before returning packets into `VPRN-999` on dedicated outside links (`1/1/c6/1`).

**Hands-on design**: The entire underlay (`agg1`, IS-IS L2, SR-ISIS), all four access PEs (`ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`), `fw1`, `isp1`, all six customer FRR routers, `VPRN-999`, and **Customer A's complete Internet path (`VPRN-100 -> fw1 -> VPRN-999 -> isp1`)** start pre-configured and live as your working reference. **Customer B's internal `VPRN-200`** (Anycast IRB & site-to-site routing) also works out of the box, **without** Customer B's firewall attachment, `cpe-check` health probe, or conditional `0.0.0.0/0` default route on `sr1a` and `sr1b`. You will inspect `VPRN-999` and Customer A's blueprint, attach Customer B's `VPRN-200` to `fw1` on both headend PEs, and verify stateful SNAT, multi-tenant isolation, and live `cpe-check` failover. Complete reference configs live in [`solutions/`](solutions/).

> **Interactive Lab Guides**:
> - **Standalone Browser Guide**: Open [`guide.html`](guide.html) in any browser for an interactive step-by-step walkthrough with clickable device inspection, packet flow diagram, progress tracking, and copy-ready commands.
> - **VS Code Containerlab Guide**: Open [`lab07-internet-gw-fw.clab.md`](lab07-internet-gw-fw.clab.md) in the VS Code Containerlab extension for paginated steps with canvas highlighting and one-click Linux/FRR commands.

---

## Learning Objectives

1. **Isolate Internet Transit from the SP Core (`VPRN-999`)**: Inspect how `sr1a` and `sr1b` peer eBGP (`AS 65501`) with `isp1` inside `VPRN-999` using explicit import/export policies (`import-isp-routes`, `export-nat-pool`), leaving `router "Base"` with zero Internet routes and `VPRN-999` with zero private customer routes.
2. **Attach a Tenant VPRN to a Dual-Homed Stateful Firewall**: Configure Customer B's inside firewall sub-interface (`to-fw-custB` on `sap 1/1/c5/1:2000`) inside `VPRN-200` on both `sr1a` (`10.20.250.1/30`) and `sr1b` (`10.20.250.5/30`).
3. **Originate Health-Monitored Conditional Default Routes (`cpe-check`)**: Configure `0.0.0.0/0` static routes in `VPRN-200` targeting `fw1` (`10.20.250.2` / `10.20.250.6`) with ICMP `cpe-check` (`interval 1`, `drop-count 2`) so SR OS automatically advertises `0.0.0.0/0` via MP-BGP `vpn-ipv4` over SR-ISIS to `ixr-b1`/`ixr-b2` and withdraws it immediately on link or firewall failure.
4. **Verify Stateful SNAT, Tenant Isolation & Automated Failover**: Validate per-tenant SNAT translations (`198.51.100.20`) and `conntrack` state on `fw1`, prove `VPRN-100 <-> VPRN-200` lateral blocking, and trigger a live `sr1a` firewall outage to observe zero-loss shift to `sr1b`.

### Key Concepts in This Lab

- **Why a separate `VPRN-999` Internet VRF exists**: Carrying public Internet eBGP routes inside `router "Base"` would expose the MPLS underlay/core to external BGP churn, huge routing tables, and outside attack surfaces. Terminating `isp1` eBGP inside a dedicated **`VPRN-999`** keeps `router "Base"` lean and protected (underlay routes only) AND completely separated from private RFC1918 customer VPRNs (`VPRN-100`, `VPRN-200`).
- **The Stateful Firewall SNAT Hairpin (3 plain steps)**:
  1. **Private exit (`VPRN-200` -> `fw1` on VLAN `2000`)**: Outbound Internet traffic leaves Customer B's `VPRN-200` on `sr1a`/`sr1b` via `sap 1/1/c5/1:2000` into `fw1`.
  2. **Stateful SNAT & filtering on `fw1`**: `nftables` enforces lateral isolation (blocking VLAN `2000` <-> VLAN `1000`), translates private `10.20.x.x` sources to public `198.51.100.20`, and records the flow in `conntrack`.
  3. **Public return (`fw1` -> `VPRN-999` -> `isp1`)**: The translated packet returns to `sr1a`/`sr1b` on outside port `1/1/c6/1` inside `VPRN-999` and leaves to `isp1`. Reply packets reverse the hairpin so `fw1` un-NATs `198.51.100.20` back to the private host.
- **Why `cpe-check` matters**: A normal static `0.0.0.0/0` route stays installed as long as the local router port is up—even if the firewall behind it has crashed or stopped responding, silently blackholing traffic. Adding **`cpe-check`** (`interval 1`, `drop-count 2`) makes SR OS continuously ping the firewall next-hop (`10.20.250.2`/`10.20.250.6`) and automatically withdraw `0.0.0.0/0` if 2 probes fail, shifting all Customer B Internet traffic cleanly to `sr1b`.

---

## Topology

![Lab 7 Topology](images/topology.svg)

---

## Addressing, VPRN, Firewall & NAT Mapping

Management network: `lab07-internet-gw-fw-mgmt` (`172.20.47.0/24`).

| Layer / Scope | Node | Platform / Image | Mgmt IP | System IP / SID | Role & Key Addressing |
|---|---|---|---|---|---|
| **Upstream ISP** (Fixed) | `isp1` | FRR `10.7.1` (`AS 65501`) | `172.20.47.19` | `192.0.2.251/32` | eBGP to `sr1a`/`sr1b` `VPRN-999` (`192.0.2.{2,6}/30`); advertises `0.0.0.0/0`, `1.1.1.1/32`, `8.8.8.8/32`, `198.18.10.0/24` |
| **Stateful Firewall** (Fixed) | `fw1` | `ghcr.io/nicolaka/netshoot:v0.17` | `172.20.47.18` | `198.51.100.{10,20}/32` | Inside `eth1`/`eth2` (`V1000`: `10.10.250.{2,6}/30`, `V2000`: `10.20.250.{2,6}/30`); outside `eth3`/`eth4` (`198.51.100.{2,6}/30`); SNAT `.10` (Cust-A) / `.20` (Cust-B) |
| **SP Headend PE/IGW** (**Configure**) | `sr1a` | Nokia `7750 SR-1` (`26.10.R1`) | `172.20.47.11` | `10.255.0.11/32` (`16011`) | Pre-configured `VPRN-100` & `VPRN-999`; **hands-on**: add `to-fw-custB` (`10.20.250.1/30`, `c5/1:2000`) + `0.0.0.0/0` `cpe-check` in `VPRN-200` |
| **SP Headend PE/IGW** (**Configure**) | `sr1b` | Nokia `7750 SR-1` (`26.10.R1`) | `172.20.47.12` | `10.255.0.12/32` (`16012`) | Pre-configured `VPRN-100` & `VPRN-999`; **hands-on**: add `to-fw-custB` (`10.20.250.5/30`, `c5/1:2000`) + `0.0.0.0/0` `cpe-check` in `VPRN-200` |
| **Underlay Switch** (Fixed) | `agg1` | Nokia SR Linux `ixrd2l` (`26.7.2`) | `172.20.47.15` | L2 only (`mtu 9212`) | 4 P2P MPLS underlay MAC-VRFs (`VLAN 101`/`201` -> `sr1a`, `102`/`202` -> `sr1b`) |
| **Access PEs** (Reference) | `ixr-a1`, `ixr-a2` | Nokia `7250 IXR-e2n` (`26.10.R1`) | `172.20.47.31`/`.32` | `10.255.0.31`/`.32` (`16031`/`16032`) | `VPLS-100` -> `VPRN-100` Anycast IRB (`10.10.0.1/24`), learns `0.0.0.0/0` via SR-ISIS |
| **Access PEs** (Reference) | `ixr-b1`, `ixr-b2` | Nokia `7250 IXR-e2n` (`26.10.R1`) | `172.20.47.41`/`.42` | `10.255.0.41`/`.42` (`16041`/`16042`) | `VPLS-200` -> `VPRN-200` Anycast IRB (`10.20.0.1/24`), receives `0.0.0.0/0` once you configure `sr1a`/`sr1b` |
| **Customer A FRR** (Fixed) | `custA-colo`, `ce-a1`, `ce-a2` | FRR `10.7.1` | `172.20.47.51`, `.61`, `.62` | `10.10.{10,11,12}.1/32` | `10.10.0.{10,11,12}/24`, single default route `0.0.0.0/0 -> 10.10.0.1` |
| **Customer B FRR** (Fixed) | `custB-colo`, `ce-b1`, `ce-b2` | FRR `10.7.1` | `172.20.47.52`, `.63`, `.64` | `10.20.{10,11,12}.1/32` | `10.20.0.{10,11,12}/24`, single default route `0.0.0.0/0 -> 10.20.0.1` |

### Standardized 7750 SR-1 Headend Port Map (`sr1a` & `sr1b`)

| Port | Peer | Mode / Encap | Function |
|---|---|---|---|
| `1/1/c1/1` | `sr1b` / `sr1a` | `network` (`null`, `mtu 9000`) | Intra-headend IS-IS L2 (metric `10`), SR-ISIS, `CORE-EVPN` |
| `1/1/c2/1` | `agg1:e1-1` / `e1-2` | `network` (`dot1q`, `mtu 9004`) | MPLS underlay to remote IXR-e2n PEs (VLANs `101`/`201`, `102`/`202`), `CORE-EVPN` |
| `1/1/c3/1` | `custA-colo:eth1` / `eth2` | `access` (`null`, `lag-1`) | Dual-homed LACP `ESI-CUSTA-COLO` (`VPLS-100` -> `VPRN-100` IRB) |
| `1/1/c4/1` | `custB-colo:eth1` / `eth2` | `access` (`null`, `lag-2`) | Dual-homed LACP `ESI-CUSTB-COLO` (`VPLS-200` -> `VPRN-200` IRB) |
| `1/1/c5/1` | `fw1:eth1` / `eth2` | `access` (`dot1q`) | **FW Inside Trunk**: `:1000` `VPRN-100` (Reference), **`:2000` `VPRN-200` (Your Build)** |
| `1/1/c6/1` | `fw1:eth3` / `eth4` | `access` (`null`) | **FW Outside Port** in `VPRN-999` (`198.51.100.{1,5}/30`, static `198.51.100.0/24` + `cpe-check`) |
| `1/1/c7/1` | `isp1:eth1` / `eth2` | `access` (`null`) | Upstream Internet `VPRN-999` eBGP (`192.0.2.{1,5}/30`, AS `65501`) |

---

## Quickstart

### Option A — VS Code Containerlab TopoViewer (Recommended)

Open `labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml` in the **VS Code Containerlab** explorer and click the **▶ Play (Deploy)** button on the top toolbar (no custom Docker builds needed — `fw1` uses pinned `ghcr.io/nicolaka/netshoot:v0.17`). When finished, click **■ Stop / Destroy (with cleanup)**. See [`../../getting-started.html`](../../getting-started.html) for the full visual walkthrough.

### Option B — Standard Containerlab CLI

```bash
cd labs/lab07-internet-gw-fw

# 1. Deploy all 15 nodes (mgmt 172.20.47.0/24; pulls ghcr.io/nicolaka/netshoot:v0.17 automatically)
sudo containerlab deploy -t lab07-internet-gw-fw.clab.yml

# 2. Inspect running containers & management IPs
sudo containerlab inspect -t lab07-internet-gw-fw.clab.yml

# 3. Verify the baseline starting state (Cust-A Internet live, Cust-B VPRN-200 internal only)
./scripts/verify.sh --baseline

# 4. Complete the Lab Instructions below (or open guide.html / lab07-internet-gw-fw.clab.md)

# 5. Run the full completion verification suite (Cust-A + Cust-B Internet, SNAT & isolation)
./scripts/verify.sh

# 6. Run live cpe-check failover & automatic recovery verification
./scripts/verify.sh --failover

# 7. Tear down cleanly when finished
sudo containerlab destroy -t lab07-internet-gw-fw.clab.yml --cleanup
```

Optional `Makefile` shortcuts (`make verify-baseline`, `make verify`, `make verify-failover`, `make deploy`, `make destroy`) are also available in this directory. Reference solution configs for `sr1a` and `sr1b` are available in [`solutions/`](solutions/).

---

## Lab Instructions

- **Nokia SR OS routers (`sr1a`, `sr1b`, `ixr-*`)**: Connect via SSH (`admin` / `admin`), e.g. `ssh admin@clab-lab07-internet-gw-fw-sr1a` (or `ssh admin@172.20.47.11`).
- **Nokia SR Linux (`agg1`)**: Connect via SSH (`admin` / `NokiaSrl1!`), e.g. `ssh admin@clab-lab07-internet-gw-fw-agg1`.
- **FRR routers & Firewall (`ce-*`, `cust*-colo`, `isp1`, `fw1`)**: Open a shell in VS Code Containerlab (right-click -> **Shell**) or attach from your host terminal.

### Step 1 — Inspect the live Managed Internet Gateway (`VPRN-999`) & Customer A reference

On `isp1`, confirm eBGP is Established to both `sr1a` (`192.0.2.1`) and `sr1b` (`192.0.2.5`) and receiving the public NAT pool `198.51.100.0/24` over both paths:

```sh
vtysh -c "show ip bgp summary" -c "show ip bgp 198.51.100.0/24"
```

On `sr1a`, inspect `VPRN-999` (eBGP + routes) and confirm why keeping Internet transit in a dedicated VRF matters: `router "Base"` stays completely free of Internet routes (protecting the MPLS underlay/core) while `VPRN-999` stays free of private customer routes. Also inspect Customer A's working firewall attachment in `VPRN-100`:

```text
show router 999 bgp summary family ipv4
show router 999 route-table
show router route-table 1.1.1.1/32
show router 999 route-table 10.10.0.0/16 longer
show service id 100 sap
show router 100 route-table 0.0.0.0/0
show router 100 static-route 0.0.0.0/0 detail
```

On `ce-a1`, confirm Customer A reaches the Internet (`8.8.8.8` and `1.1.1.1`):

```sh
ping -c 3 -W 2 -I 10.10.11.1 8.8.8.8
ping -c 3 -W 2 -I 10.10.11.1 1.1.1.1
```

On `fw1`, view the stateful `nftables` policy and Customer A's live SNAT translation (`198.51.100.10`):

```sh
nft list ruleset
conntrack -L 2>/dev/null | head -n 15
```

### Step 2 — Confirm Customer B baseline (internal VPRN works, no Internet yet)

On `ce-b1`, confirm internal `VPRN-200` loopback routing works (`ce-b1 -> custB-colo` & `ce-b2`), while Internet traffic fails (`100% packet loss`):

```sh
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1
ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
ping -c 2 -W 1 -I 10.20.11.1 8.8.8.8
```

On `sr1a` and `ixr-b1`, confirm `VPRN-200` has no firewall SAP (`1/1/c5/1:2000`) and no `0.0.0.0/0` default route yet:

```text
show service id 200 sap
show router 200 route-table 0.0.0.0/0
```

### Step 3 — Attach Customer B (`VPRN-200`) to `fw1` on primary headend `sr1a`

Connect via SSH to `sr1a` (`admin` / `admin`). Port `1/1/c5/1` (dot1q inside trunk to `fw1:eth1`) is already up, and `VPRN-999` already routes the entire `198.51.100.0/24` public NAT pool (which includes Customer B's SNAT IP `198.51.100.20`) back to `fw1`. Add Customer B's inside firewall sub-interface (`to-fw-custB` on VLAN `2000`) and conditional default route with `cpe-check` inside `VPRN-200`—because a plain static `0.0.0.0/0` would stay installed even if `fw1` stopped responding behind an up port, `cpe-check` continuously pings `10.20.250.2` every second and withdraws the route after 2 missed probes so traffic fails over cleanly to `sr1b`:

```text
configure global
service vprn "VPRN-200" interface "to-fw-custB" admin-state enable
service vprn "VPRN-200" interface "to-fw-custB" ipv4 primary address 10.20.250.1 prefix-length 30
service vprn "VPRN-200" interface "to-fw-custB" sap 1/1/c5/1:2000 admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" cpe-check 10.20.250.2 interval 1
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" cpe-check 10.20.250.2 drop-count 2
commit
exit all
```

Verify on `sr1a`:

```text
show service id 200 sap
show router 200 route-table 0.0.0.0/0
show router 200 static-route 0.0.0.0/0 detail
```

### Step 4 — Attach Customer B (`VPRN-200`) to `fw1` on redundant headend `sr1b`

Connect via SSH to `sr1b` (`admin` / `admin`) and add the redundant firewall attachment on `1/1/c5/1:2000` (`10.20.250.5/30` -> `10.20.250.6`):

```text
configure global
service vprn "VPRN-200" interface "to-fw-custB" admin-state enable
service vprn "VPRN-200" interface "to-fw-custB" ipv4 primary address 10.20.250.5 prefix-length 30
service vprn "VPRN-200" interface "to-fw-custB" sap 1/1/c5/1:2000 admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" cpe-check 10.20.250.6 interval 1
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" cpe-check 10.20.250.6 drop-count 2
commit
exit all
```

Verify on `sr1b` and on remote access PE `ixr-b1` (confirming `0.0.0.0/0` was automatically reflected via MP-BGP `vpn-ipv4` over SR-ISIS):

```text
show router 200 route-table 0.0.0.0/0
show router 200 static-route 0.0.0.0/0 detail
```

### Step 5 — Verify Customer B Internet, stateful SNAT & strict multi-tenant isolation

On `ce-b1`, `ce-b2`, and `custB-colo`, verify Internet reachability and confirm lateral isolation from Customer A (`10.10.11.1` -> 100% loss):

```sh
# On ce-b1:
ping -c 3 -W 2 -I 10.20.11.1 8.8.8.8
ping -c 3 -W 2 -I 10.20.11.1 1.1.1.1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1
```

On `fw1`, inspect Customer B's stateful SNAT entry (`198.51.100.20`) and `nftables` packet counters:

```sh
conntrack -L 2>/dev/null | grep 198.51.100.20
nft list ruleset
```

Run the automated verification suite from your host terminal (or `make verify`):

```bash
./scripts/verify.sh
```

### Step 6 — Test `cpe-check` health monitoring & active PE failover (`sr1a` -> `sr1b`)

On `sr1a`, shut both firewall ports (`1/1/c5/1` inside trunk and `1/1/c6/1` outside port):

```text
configure global
port 1/1/c5/1 admin-state disable
port 1/1/c6/1 admin-state disable
commit
exit all
```

Within ~3 seconds, SR OS `cpe-check` withdraws `sr1a`'s `0.0.0.0/0` in `VPRN-100`/`VPRN-200` and `198.51.100.0/24` from `isp1`, while `fw1` flips primary routes to `sr1b` (`eth2`/`eth4`). Verify on `isp1` (`vtysh -c "show ip bgp 198.51.100.0/24"` shows only `192.0.2.5`) and confirm `ce-b1` (`ping -c 3 -W 2 -I 10.20.11.1 8.8.8.8`) stays at `0% packet loss`.

Re-enable both firewall ports on `sr1a`:

```text
configure global
port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable
commit
exit all
```

Finally, run the automated failover verification suite from your host terminal (or `make verify-failover`):

```bash
./scripts/verify.sh --failover
```

When finished, click **■ Stop / Destroy (with cleanup)** in VS Code Containerlab TopoViewer or run `sudo containerlab destroy -t lab07-internet-gw-fw.clab.yml --cleanup`.
