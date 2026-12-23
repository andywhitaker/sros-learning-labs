# Curriculum Map & Plain-English Glossary

This 8-lab sequence (Labs 0–7) progresses from hands-on Nokia SR OS MD-CLI fundamentals and your first local VPRN (Lab 0) through plain Layer 2 circuits with zero MPLS or BGP, dual-headend EVPN-MPLS, multipoint E-LAN, distributed Anycast IRB L3VPNs, and a dedicated Managed Internet Gateway with a stateful firewall. See the [root README](../README.md) for prerequisites and Docker images, or open [`getting-started.html`](../getting-started.html) for VS Code and Containerlab setup.

**How every lab works:** Each topology boots a live working reference (`sr2` in Lab 0; **Customer A**, `agg1`, and all customer FRR endpoints in Labs 1–7). Your job is to configure the hands-on router(s) (`sr1` in Lab 0; **Customer B** on the Nokia PE routers in Labs 1–7) and verify your build with the included `./labs/<lab>/scripts/verify.sh` helper script (complete reference configs live in each lab's `solutions/` folder). Diagrams use a consistent 3-color legend: **Blue** (configure), **Green** (working reference), and **Gray dashed** (pre-configured infrastructure and endpoints).

---

## Lab-by-Lab Progression

### Lab 0 — Introduction to Nokia SR OS (MD-CLI)
*Problem solved: Build core Nokia SR OS mental models—hardware/port addressing, MD-CLI trees, transactional commits & rollback, routing, and service isolation—on a fast 3-node lab before diving into multi-tenant service provider topologies.*

Using two `7750 SR-1` PEs (`sr1` hands-on, `sr2` live reference) and one pre-configured dual-homed FRR customer router (`ce1`, ~4 GiB RAM), you explore `chassis → card → mda → connector → port`, navigate `/configure`, `/state`, and `/show`, practice `commit confirmed` and `rollback`, and build `router "Base"` (`Static → IS-IS L2`) alongside your first isolated `vprn "CUST-A"` service (`mode access`, untagged `sap 1/2/c1/1`, `Static → eBGP` to `ce1` with a minimal `policy-statement`). Everyday operator diagnostics (`monitor port`, `log-id 99`/`100`, `show router fib 1`) bridge directly into Lab 1.

- **Links:** [HTML Guide](lab00-sros-intro/guide.html) · [README](lab00-sros-intro/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab00-sros-intro/lab00-sros-intro.clab.md) · [`solutions/`](lab00-sros-intro/solutions/)

### Lab 1 — Basic L2 VPWS (`epipe`) & VLAN Translation
*Problem solved: Connect two branch offices across a shared provider network to a customer hub without overlapping VLAN IDs between tenants.*

You build MPLS-free Layer 2 virtual wires (`epipe`) on `ixr-b1`, `ixr-b2`, and `sr1a`, translating provider aggregation VLANs (`201`/`202`) into Customer B's hub VLANs (`11`/`12`). Even though Customer A uses the exact same hub VLANs (`11`/`12`), both tenants stay completely isolated.

- **Links:** [HTML Guide](lab01-vpws-basic/guide.html) · [README](lab01-vpws-basic/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab01-vpws-basic/lab01-vpws-basic.clab.md) · [`solutions/`](lab01-vpws-basic/solutions/)

### Lab 2 — QinQ L2 VPWS (Double-Tagging)
*Problem solved: Carry multiple internal branch VLANs (`10` and `20`) transparently across the provider network without tag collisions between sites.*

You configure `ixr-b1` and `ixr-b2` as jumbo-MTU transparent access PEs (`mtu 9212`) so customer C-Tags pass untouched while `agg1` stacks outer provider S-Tags (`201`/`202`). On `sr1a`, you build four double-tagged QinQ `epipe` services (`2010`–`2040`) matching `S.C` SAPs end to end.

- **Links:** [HTML Guide](lab02-vpws-qinq/guide.html) · [README](lab02-vpws-qinq/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) · [`solutions/`](lab02-vpws-qinq/solutions/)

### Lab 3 — Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)
*Problem solved: Eliminate the single headend router as a single point of failure without upgrading remote access PEs to MPLS yet.*

Adding a second `7750 SR-1` (`sr1b`), you configure Customer B's dual-homed LACP bundle (`lag-2`), All-Active EVPN Ethernet Segment (`ESI-CUSTB-COLO`), `CORE-EVPN` oper-group tracking, and 2-node EVPN-MPLS `vpls` services (`201`/`202`). Remote `ixr-*` routers remain 100% pure Layer 2, and shutting a single colo link fails over with 0% loss via the `sr1a ↔ sr1b` EVPN-MPLS hairpin.

- **Links:** [HTML Guide](lab03-headend-evpn-mh/guide.html) · [README](lab03-headend-evpn-mh/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.md) · [`solutions/`](lab03-headend-evpn-mh/solutions/)

### Lab 4 — Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)
*Problem solved: Replace manual hop-by-hop VLAN stitching with an automated, load-balanced MPLS fabric all the way to the access edge.*

With Lab 3's dual-homed `lag-2` and ESI already staged, you enable IS-IS Level-2 with SR-ISIS Node-SIDs and iBGP EVPN Route Reflector peering on `ixr-b1` and `ixr-b2`, then signal RFC 8214 EVPN-VPWS circuits (`201`/`202`) across all four Customer B PEs. EVPN Type-1 EAD routes let the remote IXRs load-balance (`ecmp 2`) across both `sr1a` and `sr1b` automatically.

- **Links:** [HTML Guide](lab04-sr-mpls-remote-pe/guide.html) · [README](lab04-sr-mpls-remote-pe/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) · [`solutions/`](lab04-sr-mpls-remote-pe/solutions/)

### Lab 5 — EVPN-MPLS E-LAN (Multipoint `vpls`)
*Problem solved: Let branch sites talk directly to one another on a single flat Layer 2 subnet instead of hairpining every packet through the hub.*

You build multipoint `VPLS-200` (`service-id 10200`, `evi 200`) across `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b` so every branch and the dual-homed hub share one `/24` broadcast domain. You inspect BGP EVPN Type-2 MAC routes, Type-3 IMET flood lists, and Designated Forwarder (DF) election on `ESI-CUSTB-COLO`.

- **Links:** [HTML Guide](lab05-evpn-elan/guide.html) · [README](lab05-evpn-elan/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab05-evpn-elan/lab05-evpn-elan.clab.md) · [`solutions/`](lab05-evpn-elan/solutions/)

### Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs
*Problem solved: Provide redundant Layer 3 default gateways at the dual headend PEs while keeping remote access PEs pure Layer 2 and isolating each customer's routing table.*

You bind Customer B's `routed-vpls` (`VPLS-200`) into `VPRN-200` on `sr1a` and `sr1b` using a distributed Anycast IRB gateway (`10.20.0.1/24` with a shared virtual MAC across both headend PEs) and `EvL[I]` local-ES ARP sync between `sr1a` and `sr1b` (while remote IXRs stay L2-only). MP-BGP `vpn-ipv4` Route Distinguishers and Route Targets keep `VPRN-200` completely isolated from Customer A's `VPRN-100`.

- **Links:** [HTML Guide](lab06-evpn-irb-vprn/guide.html) · [README](lab06-evpn-irb-vprn/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.md) · [`solutions/`](lab06-evpn-irb-vprn/solutions/)

### Lab 7 — Managed Internet Gateway & Stateful Firewall (`VPRN-999`)
*Problem solved: Deliver redundant, NAT-secured Internet breakout without exposing the provider core (`Base`) to Internet prefixes or leaking routes between tenants.*

Upstream eBGP transit to `isp1` terminates inside a dedicated `VPRN-999` (`0` Internet routes in `Base`). You wire Customer B's `VPRN-200` on `sr1a` and `sr1b` through a dual-homed stateful `nftables` SNAT firewall (`fw1`) with `cpe-check` health probes that withdraw `0.0.0.0/0` automatically if a firewall path fails.

- **Links:** [HTML Guide](lab07-internet-gw-fw/guide.html) · [README](lab07-internet-gw-fw/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab07-internet-gw-fw/lab07-internet-gw-fw.clab.md) · [`solutions/`](lab07-internet-gw-fw/solutions/)

---

## Plain-English Glossary

| Term | What It Means |
| :--- | :--- |
| **MD-CLI, Candidate & `commit confirmed`** | Nokia SR OS's YANG-backed transactional CLI. Edits stage in a private candidate buffer (`compare`, `validate`) until committed; `commit confirmed` automatically rolls back if you don't run `commit confirmed accept` in time. |
| **PE vs. CE** | **PE** (*Provider Edge*) is a service provider router you configure (`ixr-*`, `sr1a`, `sr1b`). **CE** (*Customer Edge*) is the customer's router at a branch or data center (`ce-*`, `cust*-colo`). |
| **Epipe / VPWS** | A point-to-point Layer 2 virtual Ethernet cable across the provider network. *VPWS* is the industry term; `epipe` is Nokia SR OS's name for it. |
| **SAP** | *Service Access Point* — the port (and optional VLAN tag) where customer frames enter or leave an SR OS service, such as `1/1/c3/1:11`. |
| **VLAN Translation** | Swapping one 802.1Q VLAN tag for another as frames pass through a service so provider internal VLANs stay decoupled from each customer's hub VLANs. |
| **QinQ (S-Tag & C-Tag)** | Double VLAN tagging ("VLAN inside a VLAN"): an outer provider **S-Tag** wraps the customer's inner **C-Tag** so branches can reuse overlapping inner VLANs without clashing. |
| **MAC-VRF** | A virtual Layer 2 switch on Nokia SR Linux. Here, `agg1` uses isolated point-to-point MAC-VRFs to bridge traffic between remote `ixr-*` PEs and the headend routers. |
| **All-Active Multihoming (LACP & ESI)** | Dual-homing a site across `sr1a` and `sr1b` with an 802.3ad LACP bundle (`bond0`/`lag1`) so both links forward simultaneously. Matching LACP `system-id` and **Ethernet Segment Identifier (ESI)** values make both PEs look like one switch. |
| **EVPN-MPLS Hairpin & `oper-group`** | In Lab 3, a direct EVPN-MPLS link between `sr1a` and `sr1b` lets frames bounce ("hairpin") to the partner PE if one access link fails. An **`oper-group`** (`CORE-EVPN`) monitors that core link and shuts local LAG ports if fabric connectivity is lost, preventing blackholing. |
| **SR-MPLS & Node-SID** | *Segment Routing over MPLS* distributes MPLS labels inside IS-IS without LDP. Each PE advertises a unique **Node-SID** from a shared label block (SRGB) so any router can steer MPLS packets straight to it. |
| **EVPN-VPWS & ECMP Aliasing** | *RFC 8214 EVPN-VPWS* uses MP-BGP Route Reflectors (`sr1a`/`sr1b`) to signal point-to-point L2 circuits over MPLS automatically. **ECMP Aliasing** (Type-1 EAD routes) lets remote PEs load-balance (`ecmp 2`) across both headends reaching the same ESI. |
| **EVPN-MPLS E-LAN (`vpls`), Type-2/3 & DF Election** | A multipoint virtual switch (`vpls`) sharing one flat `/24` LAN. **Type-2** routes advertise MAC addresses over BGP, **Type-3 (IMET)** builds the broadcast/ARP flood list, and **Designated Forwarder (DF) election** + split-horizon ensure only one headend floods BUM traffic down a dual-homed LAG. |
| **EVPN-IRB (Anycast Gateway) & `EvL[I]` ARP Sync** | *Integrated Routing and Bridging* links a Layer 2 `routed-vpls` into a Layer 3 **VPRN** (like a virtual SVI). Both headend IRB PEs (`sr1a` and `sr1b`) share the exact same gateway IP and virtual MAC (**Anycast Gateway**), while **`EvL[I]` ARP sync** exchanges host ARP entries over BGP so failover needs zero re-ARP. |
| **VPRN (`vpn-ipv4`), RD & RT** | *Virtual Private Routed Network* — Nokia SR OS's MPLS Layer 3 VPN (VRF) signaled via MP-BGP `vpn-ipv4`. A **Route Distinguisher (RD)** keeps overlapping IP space unique in BGP; **Route Targets (RT)** control which VRFs import and export each other's routes. |
| **Managed Internet Gateway (`VPRN-999`), SNAT & `cpe-check`** | Terminates upstream Internet eBGP (`isp1`) in a dedicated `VPRN-999` so `router "Base"` holds `0` Internet routes. Customer VPRNs hairpin through a stateful `nftables` SNAT firewall (`fw1`) before entering `VPRN-999`, while **`cpe-check`** pings the firewall and withdraws `0.0.0.0/0` if probes fail. |

---

## Lifecycle & Verification Reference

Lab 0 uses **~4 GiB RAM** (`2× srsim` + `1× FRR CE`, 3 nodes); Labs 1–2 use **~10 GiB RAM** (`5× srsim`, 12 nodes); Labs 3–7 use **~12–15 GiB RAM** (`6× srsim`, 13–15 nodes). Larger hosts can run multiple labs concurrently (each uses its own isolated management subnet `172.20.40.0/24`–`172.20.47.0/24`), though we recommend destroying one lab before starting the next to keep host RAM free. Commands below run directly from the repository root (`sros-learning-labs`) and assume sudo-less `containerlab` (prefix `sudo` if your host requires it) plus `sshpass` installed on the host for `verify.sh`.

```bash
containerlab deploy -t labs/<lab>/<lab>.clab.yml --reconfigure  # Deploy topology (~15–30s SR OS boot)
./labs/<lab>/scripts/verify.sh --baseline                       # Confirm reference works & hands-on side is clean
./labs/<lab>/scripts/verify.sh --static                         # Lab 0: intermediate checkpoint after Static routing
./labs/<lab>/scripts/verify.sh                                  # Verify config, data plane, and isolation
./labs/<lab>/scripts/verify.sh --failover                       # Labs 3–7: live PE, link, or firewall failover test
containerlab destroy -t labs/<lab>/<lab>.clab.yml --cleanup     # Tear down containers & delete clab-<lab>/ state
```

| Lab | Directory | Topology File | Mgmt Subnet | Approx. RAM | Extra Verify |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lab 0** | `labs/lab00-sros-intro` | `lab00-sros-intro.clab.yml` | `172.20.40.0/24` | ~4 GiB | `./labs/lab00-sros-intro/scripts/verify.sh --static` |
| **Lab 1** | `labs/lab01-vpws-basic` | `lab01-vpws-basic.clab.yml` | `172.20.41.0/24` | ~10 GiB | — |
| **Lab 2** | `labs/lab02-vpws-qinq` | `lab02-vpws-qinq.clab.yml` | `172.20.42.0/24` | ~10 GiB | — |
| **Lab 3** | `labs/lab03-headend-evpn-mh` | `lab03-headend-evpn-mh.clab.yml` | `172.20.43.0/24` | ~12–15 GiB | `./labs/lab03-headend-evpn-mh/scripts/verify.sh --failover` |
| **Lab 4** | `labs/lab04-sr-mpls-remote-pe` | `lab04-sr-mpls-remote-pe.clab.yml` | `172.20.44.0/24` | ~12–15 GiB | `./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --failover` |
| **Lab 5** | `labs/lab05-evpn-elan` | `lab05-evpn-elan.clab.yml` | `172.20.45.0/24` | ~12–15 GiB | `./labs/lab05-evpn-elan/scripts/verify.sh --failover` |
| **Lab 6** | `labs/lab06-evpn-irb-vprn` | `lab06-evpn-irb-vprn.clab.yml` | `172.20.46.0/24` | ~12–15 GiB | `./labs/lab06-evpn-irb-vprn/scripts/verify.sh --failover` |
| **Lab 7** | `labs/lab07-internet-gw-fw` | `lab07-internet-gw-fw.clab.yml` | `172.20.47.0/24` | ~12–15 GiB | `./labs/lab07-internet-gw-fw/scripts/verify.sh --failover` |
