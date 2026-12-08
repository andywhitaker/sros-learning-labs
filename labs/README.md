# Incremental Nokia SR OS & SR Linux Learning Labs

A progressive, hands-on **6-lab series** that builds modern Service Provider networking skills step by step — starting with MPLS-free Layer 2 VPWS (`epipe`) and full QinQ double-tagging into colocated customer routers, introducing IS-IS Level-2 + SR-ISIS + RFC 8214 EVPN-VPWS All-Active ESI multihoming (1-sided vs. 2-sided), extending SR-MPLS all the way out to remote `7250 IXR-e2n` Access PEs, upgrading to multipoint Pure L2 EVPN-MPLS E-LAN (`VPLS-100`/`200`), and finishing with a **Collapsed PE / Core / Internet Gateway (IGW)** featuring Anycast IRB, multi-tenant Customer VPRNs, dual-homed stateful NAT firewall hairpinning, and an isolated Internet `VPRN-999`.

Built on **Nokia 7750 SR-1 (`srsim:26.10.R1`)**, **Nokia SR Linux (`ixrd2l`, `26.7.2`)**, **Nokia 7250 IXR-e2n (`srsim:26.10.R1`)**, **FRR `10.7.1`** (customer CEs, dual-homed LACP colocated routers & upstream ISP), and **Alpine `nftables`/`conntrack`** (`sp-lab-fw:local`).

> **Interactive Containerlab GUI Lab Guides (`.clab.md`)**: Every lab ships with a native **TopoViewer 0.28.1** `.clab.md` interactive guide alongside its `.clab.yml` and `.annotations.json`. Open any lab in the VS Code Containerlab extension to follow paginated `##` walkthroughs, highlight nodes directly on the canvas, and run live one-click verification commands on `agg1`, `fw1`, `isp1`, and all FRR customer routers.

Each lab is completely self-contained with its own Containerlab topology, TopoViewer layout annotations, native `.clab.md` guide, startup configs, `Makefile`, and automated end-to-end `scripts/verify.sh` suite (using isolated management subnets `172.20.41.0/24` – `172.20.46.0/24` so labs never collide).

---

## Lab Series Comparison

| Lab | Directory & GUI Guide | Nodes | Mgmt Subnet | Access Encap | Transport / Control Plane | Redundancy & Failover | Key Learning Outcomes |
|---|---|---|---|---|---|---|---|
| **Lab 1: Basic L2 VPWS** | [`lab01-vpws-basic/`](lab01-vpws-basic/README.md) · [Lab Guide](lab01-vpws-basic/lab01-vpws-basic.clab.md) | 12 (`1x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.41.0/24` | Outer 802.1Q VLAN (`101/102`, `201/202`) pushed by `agg1` -> swapped to customer trunk VLANs `11`/`12` on `custA/B-colo` | Local single-PE SAP-to-SAP `epipe` (`101`, `102`, `201`, `202`) — **no MPLS/BGP** | Single-homed | Outer SP VLAN tagging on SR Linux P2P MAC-VRFs, SR OS `dot1q` SAP tag swap (`101/102 -> 11/12`), hub-and-spoke L3 over pure SP L2 VPWS, strict tenant isolation |
| **Lab 2: QinQ L2 VPWS** | [`lab02-vpws-qinq/`](lab02-vpws-qinq/README.md) · [Lab Guide](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) | 12 (`1x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.42.0/24` | Full double-tagged **QinQ** (outer S-tag `101/102/201/202` + preserved inner C-tags `10`/`20`) end-to-end to `custA/B-colo` | 8 local single-PE QinQ `epipe`s (`1010`–`2040`) — **no MPLS/BGP** | Single-homed | Transparent IXR-e2n pass-through, SR Linux QinQ S-tag stacking (`0x8100`), SR OS `encap-type qinq` `S.C` SAP discrimination, double-tagged QinQ subinterfaces on Linux colo routers |
| **Lab 3: EVPN-VPWS + 1-Sided vs. 2-Sided ESI** | [`lab03-vpws-esi-mh/`](lab03-vpws-esi-mh/README.md) · [Lab Guide](lab03-vpws-esi-mh/lab03-vpws-esi-mh.clab.md) | 13 (`4x SR-1`, `1x SR Linux`, `3x IXR-e2n`, `5x FRR`) | `172.20.43.0/24` | Cust-A: dual-uplink `ixr-a1` Virtual ES (`111`/`112`) -> single-homed `custA-colo`; Cust-B: LACP `agg1:lag1` (`ESI-CUSTB-ACC`) <-> LACP `custB-colo:bond0` (`ESI-CUSTB-COLO`) | **IS-IS L2 + SR-ISIS** (`16011/12/21/22`, TI-LFA) + **iBGP EVPN** (`AS 65000`) + **RFC 8214 EVPN-VPWS** | **1-Sided ESI (Cust-A)** vs. **2-Sided End-to-End ESI (Cust-B)** + `CORE-EVPN` + `--failover` | Contrasting 1-sided vs. 2-sided All-Active EVPN-VPWS multihoming, Virtual ES vs. LACP ES, Type-1 AD mass-withdrawal & ECMP aliasing, access + headend failover |
| **Lab 4: End-to-End SR-MPLS to Remote IXR-e2n PEs** | [`lab04-sr-mpls-remote-pe/`](lab04-sr-mpls-remote-pe/README.md) · [Lab Guide](lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) | 13 (`2x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.44.0/24` | `agg1` switches per-site MPLS underlay VLANs (`101/102/201/202`, `mtu 9212`); `custA/B-colo` dual-homed 802.3ad `bond0` (`11`/`12`) | **End-to-End IS-IS L2 + SR-ISIS** (`16011/12/31/32/41/42`) + **iBGP EVPN RRs** (`sr1a`/`sr1b`) + **RFC 8214 EVPN-VPWS** | **Headend All-Active `ESI-CUSTA/B-COLO`** + remote IXR-e2n dual-PE ECMP aliasing + `CORE-EVPN` + `--failover` | Extending SR-MPLS & EVPN all the way to `7250 IXR-e2n` Access PEs, inline BGP EVPN Route Reflection on `sr1a`/`sr1b`, remote PE aliasing & Headend colo failover |
| **Lab 5: Pure L2 EVPN-MPLS E-LAN** | [`lab05-evpn-elan/`](lab05-evpn-elan/README.md) · [Lab Guide](lab05-evpn-elan/lab05-evpn-elan.clab.md) | 13 (`2x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.45.0/24` | Flat untagged pure L2 access on all 6 customer routers (`bond0` on `custA/B-colo`, `eth1` on `ce-a1/a2`, `ce-b1/b2`) | Same end-to-end **IS-IS L2 + SR-ISIS** + **iBGP EVPN RRs** + multipoint **`VPLS-100` / `VPLS-200`** (**no SP IRB/VPRN**) | **All-Active `ESI-CUSTA/B-COLO`** + Type-1/2/3/4 EVPN + `CORE-EVPN` + `--failover` | Upgrading point-to-point VPWS to multipoint E-LAN (`10.10.0.0/24` & `10.20.0.0/24`), EVPN Type-2 MAC & Type-3 IMET (Ingress Replication), direct remote CE-to-CE forwarding |
| **Lab 6: EVPN-IRB + Customer VPRNs + FW NAT Hairpin + Internet `VPRN-999`** | [`lab06-vprn-fw-internet/`](lab06-vprn-fw-internet/README.md) · [Lab Guide](lab06-vprn-fw-internet/lab06-vprn-fw-internet.clab.md) | 15 (`2x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`, `1x FW`, `1x ISP`) | `172.20.46.0/24` | Lab 5 access + FW inside `dot1q` trunk (`1/1/c5/1`: V1000/2000) + separate FW outside (`1/1/c6/1`) & ISP (`1/1/c7/1`) ports | Lab 5 stack + **MP-BGP VPN-IPv4** + **Anycast IRB (`EvL[I]`)** + **`VPRN-100/200`** + **Internet `VPRN-999`** (`eBGP AS 65501`, **0 Internet routes in `Base`**) + **Stateful SNAT (`fw1`)** | Dual-homed FW + **`cpe-check` (`1s`/`drop 2`)** withdrawing `0.0.0.0/0` & NAT pool `/24` + `--failover` | Distributed Anycast IRB gateways, `EvL[I]` ARP sync, VPRN loopback routing, 2-port FW hairpin + `conntrack`/`tcpdump` SNAT, Base vs. Internet VPRN separation, 0%-loss Headend FW failover |

---

## How the Architecture Builds Across Labs 1–6

- **Labs 1 & 2 (MPLS-Free L2 Access & QinQ)**: Every remote `7250 IXR-e2n` runs a local L2 `epipe`, `agg1` adds per-site outer VLANs (`101/102/201/202`), and a single `7750 SR-1` (`sr1a`) terminates all circuits onto colocated customer router trunks — first translating single-tagged VLANs (`11`/`12` in Lab 1), then preserving double-tagged QinQ frames (`S.10`/`S.20` in Lab 2) all the way to `custA/B-colo`.
- **Lab 3 (SR-MPLS Core + 1-Sided vs. 2-Sided EVPN-VPWS ESI)**: Introduces **IS-IS Level-2 + SR-ISIS** (TI-LFA) and **RFC 8214 EVPN-VPWS** across four `7750 SR-1` routers, directly contrasting Customer A's **1-sided Virtual ESI** (dual-homed remote `ixr-a1` -> single-homed `custA-colo`) against Customer B's **2-sided end-to-end All-Active LACP ESI** (`ESI-CUSTB-ACC` <-> `ESI-CUSTB-COLO`).
- **Lab 4 (End-to-End SR-MPLS Out to Remote `7250 IXR-e2n` Access PEs)**: Moves IS-IS L2, SR-ISIS (`16031`–`16042`), and iBGP EVPN all the way out to the four remote `7250 IXR-e2n` Access PEs over `agg1`'s `mtu 9212` underlay VLANs, with `sr1a` & `sr1b` serving as both inline BGP EVPN Route Reflectors and the All-Active Headend ESI pair for `custA-colo` & `custB-colo`.
- **Lab 5 (Pure L2 EVPN-MPLS E-LAN)**: Replaces the four point-to-point `epipe`s with multipoint **EVPN-MPLS E-LAN (`VPLS-100` & `VPLS-200`)** on the exact same 13-node topology, placing all three routers per customer directly onto one flat L2 broadcast domain (`10.10.0.0/24` and `10.20.0.0/24`) using EVPN Type-2 MAC & Type-3 IMET routes with zero SP L3 routing yet.
- **Lab 6 (EVPN-IRB + Customer VPRNs + Collapsed FW NAT Hairpin + Internet `VPRN-999`)**: Enables `routed-vpls`, **Anycast IRB** (`10.10.0.1` / `10.20.0.1`), `EvL[I]` ARP sync, and **MP-BGP VPN-IPv4 (`VPRN-100`/`200`)** across all six SP routers, then attaches a dual-homed stateful NAT firewall (`fw1`) and upstream ISP (`isp1`, `AS 65501`) via dedicated **Internet `VPRN-999`** — keeping `router "Base"` 100% free of Internet routes while `cpe-check` drives automatic zero-loss failover.

---

## Quickstart Commands

Deploy and verify one lab at a time (destroy each lab before moving to the next to keep host RAM tidy):

### Lab 1 — Basic L2 VPWS
```bash
cd labs/lab01-vpws-basic
make deploy
make verify
make destroy
```

### Lab 2 — QinQ L2 VPWS
```bash
cd labs/lab02-vpws-qinq
make deploy
make verify
make destroy
```

### Lab 3 — EVPN-VPWS: 1-Sided vs. 2-Sided All-Active ESI Multihoming
```bash
cd labs/lab03-vpws-esi-mh
make deploy
make verify            # Baseline IS-IS/SR-ISIS, EVPN-VPWS & 1-sided vs. 2-sided ESI checks
make verify-failover   # Includes live access-side & headend colo-side failover tests
make destroy
```

### Lab 4 — End-to-End SR-MPLS to Remote `7250 IXR-e2n` Access PEs
```bash
cd labs/lab04-sr-mpls-remote-pe
make deploy
make verify            # Baseline 6-PE SR-ISIS, EVPN RR, ESI-CUSTA/B-COLO & ECMP aliasing checks
make verify-failover   # Includes live sr1a colo-port failover & recovery tests
make destroy
```

### Lab 5 — Pure L2 EVPN-MPLS E-LAN
```bash
cd labs/lab05-evpn-elan
make deploy
make verify            # Baseline IS-IS/SR-ISIS, VPLS-100/200 E-LAN, full-mesh L2 & isolation checks
make verify-failover   # Includes live sr1a colo-port ESI failover & recovery tests
make destroy
```

### Lab 6 — EVPN-IRB + Customer VPRNs + Collapsed FW NAT Hairpin + Internet `VPRN-999`
```bash
cd labs/lab06-vprn-fw-internet
make deploy            # Builds sp-lab-fw:local (if needed) and deploys all 15 nodes
make verify            # Baseline underlay, EVPN-IRB, VPRN-999, Base=0, SNAT & 6-node Internet checks
make verify-failover   # Includes live sr1a FW-link cpe-check failover & automatic recovery
make destroy
```
