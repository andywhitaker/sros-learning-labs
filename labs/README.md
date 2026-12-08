# Incremental Nokia SR OS & SR Linux Learning Labs

A progressive, hands-on Containerlab series that builds modern Service Provider networking skills step by step — starting with MPLS-free Layer 2 VPWS (`epipe`) and full QinQ double-tagging into colocated customer routers.

Built on **Nokia 7750 SR-1 (`srsim:26.10.R1`)**, **Nokia SR Linux (`ixrd2l`, `26.7.2`)**, **Nokia 7250 IXR-e2n (`srsim:26.10.R1`)**, and **FRR `10.7.1`** (customer CEs and colocated hub routers).

> **Interactive Containerlab GUI Lab Guides (`.clab.md`)**: Every lab ships with a native **TopoViewer** `.clab.md` interactive guide alongside its `.clab.yml` and `.annotations.json`. Open any lab in the VS Code Containerlab extension (`srl-labs.vscode-containerlab`) to follow paginated `##` walkthroughs, highlight nodes directly on the canvas, and run live one-click verification commands. All `.sros.cfg` and `.srl.cfg` files also include `# version=...` headers for the Nokia `srl-labs.sr-vscode` LSP extension.

Each lab is completely self-contained with its own Containerlab topology, TopoViewer layout annotations, native `.clab.md` guide, startup configs, `solutions/` reference configs, `Makefile`, and automated end-to-end `scripts/verify.sh` suite (using isolated management subnets `172.20.41.0/24` – `172.20.42.0/24` so labs never collide).

---

## Lab Series Comparison

| Lab | Directory & GUI Guide | Mode | Nodes | Mgmt Subnet | Access Encap | Transport / Control Plane | Key Learning Outcomes |
|---|---|---|---|---|---|---|---|
| **Lab 1: Basic L2 VPWS** | [`lab01-vpws-basic/`](lab01-vpws-basic/README.md) · [Lab Guide](lab01-vpws-basic/lab01-vpws-basic.clab.md) | Hands-on (Cust-B build) | 12 (`1x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.41.0/24` | Outer 802.1Q VLAN (`101/102`, `201/202`) pushed by `agg1` -> swapped to customer trunk VLANs `11`/`12` on `custA/B-colo` | Local single-PE SAP-to-SAP `epipe` (`101`, `102`, `201`, `202`) — **no MPLS/BGP** | Outer SP VLAN tagging on SR Linux P2P MAC-VRFs, SR OS `dot1q` SAP tag swap (`101/102 -> 11/12`), hub-and-spoke L3 over pure SP L2 VPWS, strict tenant isolation |
| **Lab 2: QinQ L2 VPWS** | [`lab02-vpws-qinq/`](lab02-vpws-qinq/README.md) · [Lab Guide](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) | Hands-on (Cust-B build) | 12 (`1x SR-1`, `1x SR Linux`, `4x IXR-e2n`, `6x FRR`) | `172.20.42.0/24` | Full double-tagged **QinQ** (outer S-tag `101/102/201/202` + preserved inner C-tags `10`/`20`) end-to-end to `custA/B-colo` | 8 local single-PE QinQ `epipe`s (`1010`–`2040`) — **no MPLS/BGP** | Transparent IXR-e2n pass-through, SR Linux QinQ S-tag stacking (`0x8100`), SR OS `encap-type qinq` `S.C` SAP discrimination, double-tagged QinQ subinterfaces on Linux colo routers |

---

## How Labs 1 & 2 Build Together

- **Lab 1 (MPLS-Free L2 VPWS & VLAN Translation)**: Every remote `7250 IXR-e2n` runs a local untagged L2 `epipe`, `agg1` tags each site with a unique outer SP VLAN (`101/102/201/202`) inside strict 1-to-1 P2P MAC-VRFs, and `sr1a` terminates all four circuits onto per-customer colo trunks while translating SP outer VLANs to customer-chosen trunk VLANs (`11`/`12`). Customer A is pre-configured as a live reference; you build Customer B on `ixr-b1`, `ixr-b2`, and `sr1a`.
- **Lab 2 (End-to-End QinQ Double-Tagging)**: Preserves overlapping inner customer VLANs (`10` and `20`) untouched through `mtu 9212` `encap-type null` `7250 IXR-e2n` access PEs, stacks outer SP S-tags (`101/102/201/202`, TPID `0x8100`) on `agg1`, and switches eight explicit `S-Tag.C-Tag` QinQ `epipe`s (`1010`–`2040`) on `sr1a` directly to double-tagged QinQ subinterfaces on `custA-colo` and `custB-colo`. Again, Customer A starts working and you provision Customer B step-by-step.

---

## Quickstart Commands

Deploy and verify one lab at a time (destroy each lab before moving to the next to keep host RAM tidy):

### Lab 1 — Basic L2 VPWS
```bash
cd labs/lab01-vpws-basic
make deploy
make verify-baseline   # Verify Customer A reference is up & Customer B PEs are unconfigured
# Complete the Customer B exercise in README.md or lab01-vpws-basic.clab.md
make verify            # Run full completion verification (Customer A + Customer B + isolation + tcpdump)
make destroy
```

### Lab 2 — QinQ L2 VPWS
```bash
cd labs/lab02-vpws-qinq
make deploy
make verify-baseline   # Verify Customer A QinQ reference is up & Customer B PEs are unconfigured
# Complete the Customer B QinQ exercise in README.md or lab02-vpws-qinq.clab.md
make verify            # Run full completion verification (all 8 QinQ Epipes + toggle + tcpdump)
make destroy
```

---

## Roadmap / Upcoming Labs

Additional labs extending this architecture are in development and coming soon:

- **Lab 3 — EVPN-VPWS + 1-Sided vs. 2-Sided All-Active ESI**: IS-IS L2 + SR-ISIS (TI-LFA) + RFC 8214 EVPN-VPWS across four `7750 SR-1` routers comparing Virtual ES vs. LACP All-Active ESI multihoming.
- **Lab 4 — End-to-End SR-MPLS to Remote `7250 IXR-e2n` Access PEs**: Extending IS-IS/SR-ISIS and EVPN-VPWS out to remote access PEs with inline iBGP EVPN Route Reflectors and dual-PE ECMP aliasing.
- **Lab 5 — Pure L2 EVPN-MPLS E-LAN**: Upgrading point-to-point VPWS to multipoint `VPLS-100`/`VPLS-200` E-LAN with EVPN Type-1/2/3/4 routes.
- **Lab 6 — EVPN-IRB + Customer VPRNs + FW NAT Hairpin + Internet VPRN**: Distributed Anycast IRB gateways, MP-BGP VPN-IPv4 multi-tenant VPRNs, stateful SNAT firewall hairpinning, and an isolated Internet VPRN with automated failover.
