# Nokia 7750 SR-1 Service Provider Collapsed Core / PE / Internet Gateway Lab

A reproducible, 21-container Containerlab topology demonstrating a 3-site Service Provider architecture where **PE, Core, and Internet Gateway** roles are collapsed onto redundant pairs of **Nokia 7750 SR-1** routers (`srsim:26.10.R1`, booted with a single `me12-100gb-qsfp28` 12×100G MDA).

- **Architecture Diagram (Excalidraw)**: [`docs/topology.excalidraw`](docs/topology.excalidraw)
- **OSPF → IS-IS Migration Runbook**: [`docs/ospf-to-isis-migration.md`](docs/ospf-to-isis-migration.md)

---

## Key Architectural Highlights

- **Underlay & Transport**: Day-1 **OSPF Area 0 + SR-MPLS** (SRGB `16000–23999`, TI-LFA enabled), with a complete **OSPF → IS-IS migration runbook** covering both Ships-in-the-Night overlay cutover and Phased Dual-Border Mutual Redistribution.
- **Out-of-Data-Path Route Reflectors**: 2× dedicated `7750 SR-1` Route Reflectors (`rr1` at Site 1, `rr2` at Site 2) with OSPF overload set, reflecting **EVPN** and **VPN-IPv4** across AS `65000`.
- **Access & EVPN-MPLS All-Active Multi-Homing**: 6× **Nokia 7250 IXR-e2n** customer CE routers (Customer A & Customer B across 3 sites) connected through 3× **Nokia SR Linux** aggregation switches (`site{1,2,3}-agg`). Each agg switch tags per-remote-site VLANs (`101/102/103` for Cust-A; `201/202/203` for Cust-B) over an 802.3ad LACP LAG into EVPN-MPLS All-Active ESIs (`ESI-01/02/03`) with **EVPN-IRB Anycast Gateways** into `VPRN 100` & `VPRN 200`.
- **Collapsed Firewall Hairpin, Stateful NAT & Internet VPRN (`VPRN 999`)**: Sites 1 and 2 host stand-in Alpine `nftables` NAT firewalls (`site1-fw`, `site2-fw`). On the **same 7750 SR-1**, port `1/1/c6/1` hands off `VPRN 100` (VLAN `1000`) and `VPRN 200` (VLAN `2000`) to the firewall; the firewall enforces tenant isolation (dropping lateral VLAN `1000 ↔ 2000` traffic), performs stateful SNAT, and returns traffic to a **separate physical port (`1/1/c7/1`)** in **Internet VPRN `999`**, which peers via eBGP (`1/1/c8/1`) to simulated upstream ISPs (`isp1`, `isp2`). Site 3 breaks out to the Internet over SR-MPLS via Site 1 (primary) with automatic failover to Site 2. The **Base router stays 100% free of Internet routes**.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **Containerlab** | `0.83.0+` with Docker |
| **Nokia SR SIM Image** | `srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | `~/licenses/srsim26.lic` (referenced in-place; never copied into the repo) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **Upstream ISP Image** | `quay.io/frrouting/frr:10.7.1` |
| **Stand-In Firewall Image** | `sp-lab-fw:local` (built locally via `make build-fw` from `docker/firewall/Dockerfile`) |
| **Host Memory** | ~40–48 GiB free RAM (21 containers: 14× SR SIM, 3× SR Linux, 2× Alpine FW, 2× FRR) |

---

## Quickstart

```bash
# 1. Build the local Alpine nftables stand-in firewall image (sp-lab-fw:local)
make build-fw

# 2. Deploy all 21 containers in Containerlab
make deploy

# 3. Run the automated end-to-end verification suite
make verify
```

Useful lifecycle targets:

```bash
make status     # Inspect running lab containers & management IPs
make destroy    # Tear down the lab cleanly
```

---

## Addressing & Service Cheat Sheet

### Core Routers, SR-MPLS SIDs & Route Reflectors (AS `65000`, SRGB `16000–23999`)

| Node | Hardware | System IP (`/32`) | SR Node SID / Label | Role |
|---|---|---|---|---|
| `site1-sr1a` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.11/32` | `11` / `16011` | Site 1 PE / Core / FW / IGW |
| `site1-sr1b` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.12/32` | `12` / `16012` | Site 1 PE / Core / FW / IGW |
| `site2-sr1a` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.21/32` | `21` / `16021` | Site 2 PE / Core / FW / IGW |
| `site2-sr1b` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.22/32` | `22` / `16022` | Site 2 PE / Core / FW / IGW |
| `site3-sr1a` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.31/32` | `31` / `16031` | Site 3 PE / Core (Remote Internet) |
| `site3-sr1b` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.32/32` | `32` / `16032` | Site 3 PE / Core (Remote Internet) |
| `rr1` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.101/32` | `101` / `16101` | Dedicated RR #1 (OSPF overload) |
| `rr2` | `7750 SR-1` (`me12-100gb-qsfp28`) | `10.255.0.102/32` | `102` / `16102` | Dedicated RR #2 (OSPF overload) |

### Standardized `7750 SR-1` Port Map

| Port | Function | Encap / Mode | Sites |
|---|---|---|---|
| `1/1/c1/1` | Intra-site core (`sr1a ↔ sr1b`, cost `10`) | Network (`null`) | Sites 1, 2, 3 |
| `1/1/c2/1` | Inter-site WAN #1 (`S1↔S2` cost `100`; `S3↔S1` cost `100`) | Network (`null`) | Sites 1, 2, 3 |
| `1/1/c3/1` | Inter-site WAN #2 (`S1↔S3` cost `100`; `S2↔S3` cost `110`) | Network (`null`) | Sites 1, 2, 3 |
| `1/1/c4/1` | Dedicated Route Reflector uplink (`S1→rr1`, `S2→rr2`) | Network (`null`) | Sites 1, 2 |
| `1/1/c5/1` | Aggregation switch `lag-1` (EVPN All-Active ESI) | Access (`dot1q`) | Sites 1, 2, 3 |
| `1/1/c6/1` | Firewall inside trunk (VLAN `1000` VPRN 100, VLAN `2000` VPRN 200) | Access (`dot1q`) | Sites 1, 2 |
| `1/1/c7/1` | Firewall outside return link (**Internet VPRN 999**) | Access (`null`) | Sites 1, 2 |
| `1/1/c8/1` | Upstream Internet eBGP transit (`isp1` / `isp2`, **VPRN 999**) | Access (`null`) | Sites 1, 2 |

### Customer CE Routers (`7250 IXR-e2n`, Uplink `1/1/c1/1` Untagged) & Services

| Customer CE | Tenant / Service | Agg VLAN (on LAG) | Access IP (`/24`) | Anycast IRB GW | LAN Loopback (`system`) |
|---|---|---|---|---|---|
| `site1-custA` | Cust-A (`VPLS-100` id `10100` / `VPRN-100` id `100`, RT `65000:100`) | `101` | `10.10.0.11/24` | `10.10.0.1` (`00:00:5e:00:01:01`) | `10.10.11.1/32` |
| `site2-custA` | Cust-A (`VPLS-100` id `10100` / `VPRN-100` id `100`, RT `65000:100`) | `102` | `10.10.0.12/24` | `10.10.0.1` (`00:00:5e:00:01:01`) | `10.10.12.1/32` |
| `site3-custA` | Cust-A (`VPLS-100` id `10100` / `VPRN-100` id `100`, RT `65000:100`) | `103` | `10.10.0.13/24` | `10.10.0.1` (`00:00:5e:00:01:01`) | `10.10.13.1/32` |
| `site1-custB` | Cust-B (`VPLS-200` id `10200` / `VPRN-200` id `200`, RT `65000:200`) | `201` | `10.20.0.11/24` | `10.20.0.1` (`00:00:5e:00:02:01`) | `10.20.11.1/32` |
| `site2-custB` | Cust-B (`VPLS-200` id `10200` / `VPRN-200` id `200`, RT `65000:200`) | `202` | `10.20.0.12/24` | `10.20.0.1` (`00:00:5e:00:02:01`) | `10.20.12.1/32` |
| `site3-custB` | Cust-B (`VPLS-200` id `10200` / `VPRN-200` id `200`, RT `65000:200`) | `203` | `10.20.0.13/24` | `10.20.0.1` (`00:00:5e:00:02:01`) | `10.20.13.1/32` |

**EVPN All-Active ESI Values**:
- Site 1 (`lag-1`): `01:00:00:00:00:01:00:00:00:01` (`system-id 00:00:00:00:00:01`, `admin-key 100`)
- Site 2 (`lag-1`): `01:00:00:00:00:01:00:00:00:02` (`system-id 00:00:00:00:00:02`, `admin-key 200`)
- Site 3 (`lag-1`): `01:00:00:00:00:01:00:00:00:03` (`system-id 00:00:00:00:00:03`, `admin-key 300`)

### Firewall Hairpin, NAT Pools & Upstream Internet (`VPRN 999`, RT `65000:999`)

| Site | FW Inside Trunk (`c6/1` VLAN 1000 / 2000) | FW Outside (`c7/1` VPRN 999) | SNAT Pool (Cust-A / Cust-B) | Upstream ISP eBGP (`c8/1` VPRN 999) |
|---|---|---|---|---|
| **Site 1** | V1000: `10.10.250.{1,5}/30` ↔ `.{2,6}`<br/>V2000: `10.20.250.{1,5}/30` ↔ `.{2,6}` | `sr1a`: `198.51.100.1/30` ↔ `.2`<br/>`sr1b`: `198.51.100.5/30` ↔ `.6` | `198.51.100.10` (A)<br/>`198.51.100.20` (B) | `isp1` (AS `65501`): `192.0.2.{1,5}/30` ↔ `.{2,6}`<br/>Routes: `0.0.0.0/0`, `1.1.1.1/32`, `198.18.10.0/24` |
| **Site 2** | V1000: `10.10.251.{1,5}/30` ↔ `.{2,6}`<br/>V2000: `10.20.251.{1,5}/30` ↔ `.{2,6}` | `sr1a`: `203.0.113.1/30` ↔ `.2`<br/>`sr1b`: `203.0.113.5/30` ↔ `.6` | `203.0.113.10` (A)<br/>`203.0.113.20` (B) | `isp2` (AS `65502`): `192.0.2.{9,13}/30` ↔ `.{10,14}`<br/>Routes: `0.0.0.0/0`, `8.8.8.8/32`, `198.18.20.0/24` |

*(Inter-ISP eBGP link `isp1:eth3 ↔ isp2:eth3`: `192.0.2.101/30 ↔ 192.0.2.102/30`.)*

---

## Verification & Troubleshooting Commands

### Connect to Lab Nodes

```bash
# Nokia 7750 SR-1 / RR / 7250 IXR-e2n (default credentials: admin / admin)
ssh admin@clab-sp-collapsed-core-site1-sr1a
ssh admin@clab-sp-collapsed-core-site3-custA

# Nokia SR Linux Aggregation Switches
docker exec -it clab-sp-collapsed-core-site1-agg sr_cli

# Stand-In Firewalls & Simulated ISPs
docker exec -it clab-sp-collapsed-core-site1-fw sh
docker exec -it clab-sp-collapsed-core-isp1 vtysh
```

### SR OS (`7750 SR-1` & `RR`) Diagnostics

```text
# Hardware & MDA verification (me12-100gb-qsfp28)
show card
show mda
show port

# Underlay OSPF + SR-MPLS (verify SIDs 16011..16032 and RR overload)
show router ospf neighbor
show router ospf prefix-sids
show router tunnel-table protocol ospf

# Dedicated RR iBGP (EVPN + VPN-IPv4)
show router bgp summary

# Access LACP & EVPN All-Active ESI
show lag 1 detail
show service system bgp-evpn ethernet-segment
show service id 10100 bgp-evpn
show service id 10100 fdb detail

# Customer VPRNs & Internet VPRN isolation
show router 100 route-table
show router 200 route-table
show router 999 bgp summary
show router 999 route-table
show router route-table 1.1.1.1/32        # Must be empty in Base!
```

### Customer CE (`7250 IXR-e2n`) End-to-End Tests

```text
# From site3-custA (VLAN 103 -> EVPN -> VLAN 101/102 + SR-MPLS -> Site 1 FW -> VPRN 999 -> ISP):
ping 10.10.0.11 count 5                                 # L2 EVPN stretch to Site 1 Cust-A
ping 10.10.11.1 source-address 10.10.13.1 count 5       # L3 VPRN 100 to Site 1 Cust-A LAN
ping 1.1.1.1 source-address 10.10.13.1 count 5          # Remote Internet via Site 1 FW + isp1
ping 8.8.8.8 source-address 10.10.13.1 count 5          # Remote Internet via isp2
ping 10.20.11.1 source-address 10.10.13.1 count 3       # Must FAIL (Cust-A <-> Cust-B isolated)
```

### Firewall Hairpin & Stateful NAT Proof (`site1-fw` / `site2-fw`)

```bash
# Inspect live stateful NAT translations (expect src=10.10.x.x -> 198.51.100.10 / 203.0.113.10)
docker exec clab-sp-collapsed-core-site1-fw conntrack -L

# Verify nftables isolation & SNAT counters
docker exec clab-sp-collapsed-core-site1-fw nft list ruleset

# Capture inside VLAN 1000/2000 ingress and outside VPRN 999 egress
docker exec clab-sp-collapsed-core-site1-fw tcpdump -n -i any icmp
```

---

## Repository Structure

```text
.
├── sp-collapsed-core.clab.yml         # 21-node Containerlab topology
├── Makefile                           # build-fw, deploy, verify, status, destroy
├── docker/firewall/Dockerfile         # Minimal Alpine nftables + conntrack-tools image
├── configs/
│   ├── sros/                          # SR OS 26.10.R1 MD-CLI .partial.cfg files (SR-1, RR, IXR-e2n)
│   ├── agg/                           # Nokia SR Linux aggregation switch configs
│   ├── fw/                            # Stand-in firewall init & nftables scripts
│   └── isp/                           # FRR simulated upstream ISP configs
├── docs/
│   ├── topology.excalidraw            # Full architecture diagram
│   └── ospf-to-isis-migration.md      # SR OS MD-CLI OSPF -> IS-IS migration runbook
└── scripts/
    └── verify.sh                      # End-to-end automated verification suite
```
