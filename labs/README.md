# Curriculum Map & Plain-English Glossary

This lab sequence starts with plain Layer 2 circuits with zero MPLS or BGP and progresses into double-tagged QinQ services, with upcoming roadmap labs expanding into dual-headend EVPN-MPLS, SR-MPLS, multipoint E-LAN, distributed Anycast IRB L3VPNs, and a Managed Internet Gateway with a stateful firewall. See the [root README](../README.md) for prerequisites and Docker images, or open [`getting-started.html`](../getting-started.html) for VS Code and Containerlab setup.

**How every lab works:** Each topology boots **Customer A** fully configured as a live reference alongside `agg1` and all customer FRR endpoints. Your job is to configure **Customer B** on the Nokia PE routers and verify your build automatically with the custom `./scripts/verify.sh` script shipped with each lab (complete reference configs live in each lab's `solutions/` folder). Diagrams use a consistent 3-color legend: **Amber** (configure), **Green** (working reference), and **Gray dashed** (pre-configured infrastructure and endpoints).

---

## Available Labs

### Lab 1 — Basic L2 VPWS (`epipe`) & VLAN Translation
*Problem solved: Connect two branch offices across a shared provider network to a customer hub without overlapping VLAN IDs between tenants.*

You build MPLS-free Layer 2 virtual wires (`epipe`) on `ixr-b1`, `ixr-b2`, and `sr1a`, translating provider aggregation VLANs (`201`/`202`) into Customer B's hub VLANs (`11`/`12`). Even though Customer A uses the exact same hub VLANs (`11`/`12`), both tenants stay completely isolated.

- **Links:** [HTML Guide](lab01-vpws-basic/guide.html) · [README](lab01-vpws-basic/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab01-vpws-basic/lab01-vpws-basic.clab.md) · [`solutions/`](lab01-vpws-basic/solutions/)

### Lab 2 — QinQ L2 VPWS (Double-Tagging)
*Problem solved: Carry multiple internal branch VLANs (`10` and `20`) transparently across the provider network without tag collisions between sites.*

You configure `ixr-b1` and `ixr-b2` as jumbo-MTU transparent access PEs (`mtu 9212`) so customer C-Tags pass untouched while `agg1` stacks outer provider S-Tags (`201`/`202`). On `sr1a`, you build four double-tagged QinQ `epipe` services (`2010`–`2040`) matching `S.C` SAPs end to end.

- **Links:** [HTML Guide](lab02-vpws-qinq/guide.html) · [README](lab02-vpws-qinq/README.md) · [VS Code Containerlab Topology View `.clab.md`](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) · [`solutions/`](lab02-vpws-qinq/solutions/)

---

## Roadmap

Upcoming labs will expand this topology step by step into full MPLS, EVPN, L3VPN, and managed Internet edge architectures:

- **Dual-Headend Active/Active Multihoming**: Dual `7750 SR-1` headends with LACP + All-Active EVPN ESIs, `oper-group` protection, and hairpin failover while remote access PEs stay pure Layer 2.
- **SR-MPLS & EVPN-VPWS on Remote PEs**: End-to-end IS-IS Level-2 with SR-ISIS Node-SIDs, iBGP EVPN Route Reflectors, and RFC 8214 EVPN-VPWS with `ecmp 2` dual-headend aliasing.
- **EVPN-MPLS E-LAN (Multipoint `vpls`)**: Flat `/24` multipoint switching with EVPN Type-2 MAC learning, Type-3 IMET flooding, and Designated Forwarder (DF) election.
- **EVPN-IRB & Multi-Tenant Customer VPRNs**: Distributed Anycast IRB gateways (`routed-vpls`), `EvL[I]` ARP sync, and isolated MP-BGP `vpn-ipv4` L3VPNs.
- **Managed Internet Gateway & Stateful Firewall**: Dedicated Internet VPRN (`0` Internet routes in `Base`), upstream eBGP transit, stateful SNAT firewall, and `cpe-check` health failover.

---

## Plain-English Glossary

| Term | What It Means |
| :--- | :--- |
| **PE vs. CE** | **PE** (*Provider Edge*) is a service provider router you configure (`ixr-*`, `sr1a`). **CE** (*Customer Edge*) is the customer's router at a branch or data center (`ce-*`, `cust*-colo`). |
| **Epipe / VPWS** | A point-to-point Layer 2 virtual Ethernet cable across the provider network. *VPWS* is the industry term; `epipe` is Nokia SR OS's name for it. |
| **SAP** | *Service Access Point* — the port (and optional VLAN tag) where customer frames enter or leave an SR OS service, such as `1/1/c3/1:11`. |
| **VLAN Translation** | Swapping one 802.1Q VLAN tag for another as frames pass through a service so provider internal VLANs stay decoupled from each customer's hub VLANs. |
| **QinQ (S-Tag & C-Tag)** | Double VLAN tagging ("VLAN inside a VLAN"): an outer provider **S-Tag** wraps the customer's inner **C-Tag** so branches can reuse overlapping inner VLANs without clashing. |
| **MAC-VRF** | A virtual Layer 2 switch on Nokia SR Linux. Here, `agg1` uses isolated point-to-point MAC-VRFs to bridge traffic between remote `ixr-*` PEs and the headend router. |
| **SR-MPLS & EVPN (Roadmap)** | *Segment Routing over MPLS* + *Ethernet VPN* (MP-BGP control plane) used in upcoming labs for Active/Active multihoming, EVPN-VPWS, multipoint E-LAN (`vpls`), and distributed Anycast IRB. |
| **VPRN (Roadmap)** | *Virtual Private Routed Network* — Nokia SR OS's MPLS Layer 3 VPN (VRF) signaled via MP-BGP `vpn-ipv4` for isolated multi-tenant routing and managed Internet breakout. |

---

## Lifecycle & Verification Reference

Each published lab uses **~10 GiB RAM** (`5× srsim`, 12 nodes). Larger hosts can run multiple labs concurrently (each uses its own isolated management subnet), though we recommend destroying one lab before starting the next to keep host RAM free. Commands below assume sudo-less `containerlab` (prefix `sudo` if your host requires it).

```bash
cd labs/<lab-folder>
containerlab deploy -t <lab>.clab.yml --reconfigure     # Deploy topology (~15–30s SR OS boot)
./scripts/verify.sh --baseline                          # Confirm Customer A works & Customer B is clean
./scripts/verify.sh                                     # Verify Customer B config, pings, and isolation
containerlab destroy -t <lab>.clab.yml --cleanup        # Tear down containers & delete clab-<lab>/ state
```

| Lab | Directory | Topology File | Mgmt Subnet | Approx. RAM |
| :--- | :--- | :--- | :--- | :--- |
| **Lab 1** | `labs/lab01-vpws-basic` | `lab01-vpws-basic.clab.yml` | `172.20.41.0/24` | ~10 GiB |
| **Lab 2** | `labs/lab02-vpws-qinq` | `lab02-vpws-qinq.clab.yml` | `172.20.42.0/24` | ~10 GiB |
