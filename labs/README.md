# Curriculum Map & Plain-English Glossary

This series progresses from hands-on Nokia SR OS MD-CLI fundamentals and your first local VPRN (Lab 0) through plain Layer 2 circuits with zero MPLS or BGP (Labs 1–2), with upcoming roadmap labs expanding into dual-headend EVPN-MPLS, multipoint E-LAN, distributed Anycast IRB L3VPNs, and a dedicated Managed Internet Gateway with a stateful firewall. See the [root README](../README.md) for prerequisites and Docker images, or open [`getting-started.html`](../getting-started.html) for VS Code and Containerlab setup.

**How every lab works:** Each topology boots a live working reference (`sr2` in Lab 0; **Customer A**, `agg1`, and all customer FRR endpoints in Labs 1–2). Your job is to configure the hands-on router(s) (`sr1` in Lab 0; **Customer B** on the Nokia PE routers in Labs 1–2) and verify your build with the included `./scripts/verify.sh` helper script (complete reference configs live in each lab's `solutions/` folder). Diagrams use a consistent 3-color legend: **Blue** (configure), **Green** (working reference), and **Gray dashed** (pre-configured infrastructure and endpoints).

---

## Published Labs

### Lab 0 — Introduction to Nokia SR OS (MD-CLI)
*Problem solved: Build core Nokia SR OS mental models—hardware/port addressing, MD-CLI trees, transactional commits & rollback, routing, and service isolation—on a fast 3-node lab before diving into multi-tenant service provider topologies.*

Using two `7750 SR-1` routers (`sr1` hands-on, `sr2` live reference) and a dual-homed FRR customer edge (`ce1`, ~4 GiB RAM), you explore `chassis → card → mda → connector → port`, navigate `/configure`, `/state`, and `/show`, practice `commit confirmed` and `rollback`, and build `router "Base"` (`Static → IS-IS L2`) alongside your first isolated `vprn "CUST-A"` service (`mode access`, untagged `sap 1/2/c1/1`, `Static → eBGP` with a minimal `policy-statement`). Everyday operator diagnostics (`monitor port`, `log-id 99`/`100`, `show router fib 1`) bridge directly into Lab 1.

- **Links:** [HTML Guide](lab00-sros-intro/guide.html) · [README](lab00-sros-intro/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab00-sros-intro/lab00-sros-intro.clab.md) · [`solutions/`](lab00-sros-intro/solutions/)

### Lab 1 — Basic L2 VPWS (`epipe`) & VLAN Translation
*Problem solved: Connect two branch offices across a shared provider network to a customer hub without overlapping VLAN IDs between tenants.*

You build MPLS-free Layer 2 virtual wires (`epipe`) on `ixr-b1`, `ixr-b2`, and `sr1a`, translating provider aggregation VLANs (`201`/`202`) into Customer B's hub VLANs (`11`/`12`). Even though Customer A uses the exact same hub VLANs (`11`/`12`), both tenants stay completely isolated.

- **Links:** [HTML Guide](lab01-vpws-basic/guide.html) · [README](lab01-vpws-basic/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab01-vpws-basic/lab01-vpws-basic.clab.md) · [`solutions/`](lab01-vpws-basic/solutions/)

### Lab 2 — QinQ L2 VPWS (Double-Tagging)
*Problem solved: Carry multiple internal branch VLANs (`10` and `20`) transparently across the provider network without tag collisions between sites.*

You configure `ixr-b1` and `ixr-b2` as jumbo-MTU transparent access PEs (`mtu 9212`) so customer C-Tags pass untouched while `agg1` stacks outer provider S-Tags (`201`/`202`). On `sr1a`, you build four double-tagged QinQ `epipe` services (`2010`–`2040`) matching `S.C` SAPs end to end.

- **Links:** [HTML Guide](lab02-vpws-qinq/guide.html) · [README](lab02-vpws-qinq/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) · [`solutions/`](lab02-vpws-qinq/solutions/)

*Upcoming roadmap labs (Dual-Headend EVPN Multihoming, SR-MPLS & EVPN-VPWS, EVPN-MPLS E-LAN, EVPN-IRB & VPRNs, and Managed Internet Gateway & Firewall) are listed in the [root README](../README.md#roadmap).*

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
| **VPRN** | *Virtual Private Routed Network* — Nokia SR OS's isolated Layer 3 routing instance (VRF), introduced locally in Lab 0 and extended with MP-BGP `vpn-ipv4` in upcoming labs. |

---

## Lifecycle & Verification Reference

Lab 0 uses **~4 GiB RAM** (`2× srsim` + `1× FRR CE`, 3 nodes); Labs 1–2 use **~10 GiB RAM** (`5× srsim`, 12 nodes). Larger hosts can run multiple labs concurrently (each uses its own isolated management subnet), though we recommend destroying one lab before starting the next to keep host RAM free. Commands below run directly from the repository root (`sros-learning-labs`) and assume sudo-less `containerlab` (prefix `sudo` if your host requires it).

```bash
containerlab deploy -t labs/<lab>/<lab>.clab.yml --reconfigure  # Deploy topology (~15–30s SR OS boot)
./labs/<lab>/scripts/verify.sh --baseline                       # Confirm reference works & hands-on side is clean
./labs/<lab>/scripts/verify.sh --static                         # Lab 0: intermediate checkpoint after Static routing
./labs/<lab>/scripts/verify.sh                                  # Verify config, data plane, and isolation
containerlab destroy -t labs/<lab>/<lab>.clab.yml --cleanup     # Tear down containers & delete clab-<lab>/ state
```

| Lab | Directory | Topology File | Mgmt Subnet | Approx. RAM | Extra Verify |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lab 0** | `labs/lab00-sros-intro` | `lab00-sros-intro.clab.yml` | `172.20.40.0/24` | ~4 GiB | `./labs/lab00-sros-intro/scripts/verify.sh --static` |
| **Lab 1** | `labs/lab01-vpws-basic` | `lab01-vpws-basic.clab.yml` | `172.20.41.0/24` | ~10 GiB | — |
| **Lab 2** | `labs/lab02-vpws-qinq` | `lab02-vpws-qinq.clab.yml` | `172.20.42.0/24` | ~10 GiB | — |
