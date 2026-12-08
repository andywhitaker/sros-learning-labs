# Lab 6 — EVPN-IRB + Customer VPRNs + Collapsed FW NAT Hairpin + Internet `VPRN-999`

Lab 6 completes the 6-lab progression by turning Lab 5's pure Layer 2 EVPN-MPLS E-LAN fabric into a full **Collapsed PE / Core / Internet Gateway (IGW)** architecture:

1. **SP Layer 3 EVPN-IRB + Customer VPRNs (`VPRN-100` & `VPRN-200`)**: Adds distributed **Anycast IRB** gateways (`10.10.0.1/24` / `10.20.0.1/24`), **`EvL[I]` EVPN local-ES ARP sync** across `ESI-CUSTA/B-COLO`, and **MP-BGP VPN-IPv4** over SR-ISIS across all six SP routers (`sr1a`, `sr1b`, `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2`). Every customer FRR router now needs only a single static default route pointing to the SP Anycast IRB (`10.10.0.1` / `10.20.0.1`).
2. **Dual-Homed Stateful NAT Firewall Hairpin (`fw1`)**: Customer VPRNs exit Headend ports `1/1/c5/1` (802.1Q VLAN `1000` / `2000`) into `fw1` (`sp-lab-fw:local`), get tenant-isolated and SNATed (`10.10.0.0/16 -> 198.51.100.10`, `10.20.0.0/16 -> 198.51.100.20`), and return on dedicated outside ports `1/1/c6/1`.
3. **Isolated Internet `VPRN-999` (`isp1`, `AS 65501`)**: Upstream eBGP transit (`1/1/c7/1`) terminates inside `VPRN-999` so `router "Base"` on all six SP routers carries **0 Internet routes**, while `cpe-check` (`1s` / `drop 2`) drives automatic zero-loss failover from `sr1a` to `sr1b`.

> **Interactive Containerlab GUI Lab Guide**: Open [`lab06-vprn-fw-internet.clab.md`](lab06-vprn-fw-internet.clab.md) in the VS Code Containerlab extension (TopoViewer 0.28.1) for a paginated walkthrough with canvas highlighting and live one-click commands on `agg1`, `fw1`, `isp1`, and all six FRR customer routers.

---

## Topology & Architecture (15 Nodes)

| Layer | Nodes | Platform / Image | Role & Addressing |
|---|---|---|---|
| **Upstream Internet** | `isp1` | FRR `10.7.1` (`AS 65501`) | eBGP to `sr1a`/`sr1b` `VPRN-999` (`192.0.2.{1,5}/30`), originates `0.0.0.0/0`, `1.1.1.1/32`, `8.8.8.8/32`, `198.18.10.0/24` |
| **Stateful NAT Firewall** | `fw1` | Alpine `sp-lab-fw:local` | Inside VLAN trunk `eth1`/`eth2` (`V1000`/`V2000`), outside `eth3`/`eth4` (`198.51.100.{2,6}/30`), SNAT `.10`/`.20` + lateral drop |
| **SP Headend PE/IGW/RR Pair** | `sr1a`, `sr1b` | Nokia `7750 SR-1` (`26.10.R1`) | `10.255.0.11`/`.12` (SIDs `16011`/`16012`), `VPLS-100/200` -> `VPRN-100/200` + `VPRN-999`, `ESI-CUSTA/B-COLO` + `EvL[I]` ARP sync |
| **SP Underlay Switch** | `agg1` | Nokia SR Linux `ixrd2l` (`26.7.2`) | Pure L2 MPLS underlay (`mtu 9212`), VLANs `101`/`102`/`201`/`202` |
| **Remote SP Access PEs** | `ixr-a1/a2`, `ixr-b1/b2` | Nokia `7250 IXR-e2n` (`26.10.R1`) | `10.255.0.31`/`.32`/`.41`/`.42` (SIDs `16031`–`16042`), Anycast IRB `VPRN-100`/`200`, SR-ISIS Internet backhaul |
| **Customer FRR Routers (6x)** | `custA/B-colo`, `ce-a1/a2`, `ce-b1/b2` | FRR `10.7.1` | Single static default route `0.0.0.0/0 -> 10.{10,20}.0.1` (SP Anycast IRB) + site loopbacks `10.{10,20}.{10,11,12}.1/32` |

### Standardized 7750 SR-1 Headend Port Map (`sr1a` & `sr1b`)

| Port | Peer | Mode / Encap | Function |
|---|---|---|---|
| `1/1/c1/1` | `sr1b` / `sr1a` | `network` (`null`) | Intra-Headend IS-IS L2 (metric 10), SR-ISIS, `CORE-EVPN` |
| `1/1/c2/1` | `agg1:e1-1` / `e1-2` | `network` (`dot1q`, `mtu 9004`) | MPLS underlay to remote IXR-e2n PEs (VLAN `101`/`201` & `102`/`202`), `CORE-EVPN` |
| `1/1/c3/1` | `custA-colo:eth1`/`eth2` | `access` (`null`, `lag-1`) | Dual-homed LACP `ESI-CUSTA-COLO` (`VPLS-100` -> `VPRN-100` IRB) |
| `1/1/c4/1` | `custB-colo:eth1`/`eth2` | `access` (`null`, `lag-2`) | Dual-homed LACP `ESI-CUSTB-COLO` (`VPLS-200` -> `VPRN-200` IRB) |
| `1/1/c5/1` | `fw1:eth1` / `eth2` | `access` (`dot1q`) | FW Inside Trunk: `:1000` `VPRN-100` (`10.10.250.{1,5}/30`), `:2000` `VPRN-200` (`10.20.250.{1,5}/30`) |
| `1/1/c6/1` | `fw1:eth3` / `eth4` | `access` (`null`) | Separate FW Outside Port in `VPRN-999` (`198.51.100.{1,5}/30`, static `/24` + `cpe-check`) |
| `1/1/c7/1` | `isp1:eth1` / `eth2` | `access` (`null`) | Upstream Internet `VPRN-999` eBGP (`192.0.2.{1,5}/30`, AS `65501`) |

---

## Quickstart

```bash
cd labs/lab06-vprn-fw-internet
make deploy            # Builds sp-lab-fw:local (if needed) and deploys all 15 nodes (mgmt 172.20.46.0/24)
make verify            # Verifies underlay, EVPN-IRB, VPRNs, SNAT, Base=0 & all 6 customer nodes -> Internet
make verify-failover   # Includes live sr1a FW link cpe-check failover & automatic recovery
make destroy           # Clean up containers and runtime state
```
