# Nokia SR OS Learning Labs

Learn Nokia SR OS service provider networking by building real customer services in progressive Containerlab topologies—starting with plain Layer 2 virtual wires (`epipe`) and double-tagged QinQ services, with upcoming labs expanding into SR-MPLS, EVPN, L3VPNs, and a Managed Internet Gateway. Every lab boots **Customer A** working end to end as a live reference so you can configure **Customer B** step by step and verify your work automatically.

> **Start Here — Open [`getting-started.html`](getting-started.html) or [Lab 1 (`guide.html`)](labs/lab01-vpws-basic/guide.html)**
>
> - **Setting up VS Code + Containerlab?** Follow the 9-step visual walkthrough in [`getting-started.html`](getting-started.html) for Remote-SSH, the VS Code Containerlab Topology View, SSH/Shell access, Wireshark captures, and lab cleanup.
> - **Already set up?** Jump straight into [Lab 1: Basic L2 VPWS (`guide.html`)](labs/lab01-vpws-basic/guide.html) to deploy and build your first SR OS services.
> - **Reading inside VS Code:** Right-click any `.html` guide → **Open in Integrated Browser** (over Remote-SSH, enable `"workbench.browser.enableRemoteProxy": true` in VS Code Settings).

---

## Available Labs

| Lab | What You Build | Nodes & RAM | Links |
| :--- | :--- | :--- | :--- |
| **Lab 1: Basic L2 VPWS (`epipe`) & VLAN Translation** | Point-to-point Layer 2 circuits (`epipe`) with SP-to-customer VLAN swap (`201`/`202` → `11`/`12`) — no MPLS or BGP | 12 · ~10 GiB | [HTML Guide](labs/lab01-vpws-basic/guide.html) · [README](labs/lab01-vpws-basic/README.md) · [.clab.md](labs/lab01-vpws-basic/lab01-vpws-basic.clab.md) |
| **Lab 2: QinQ L2 VPWS (Double-Tagging)** | End-to-end 802.1Q-in-802.1Q (`0x8100`) double-tagged circuits carrying overlapping branch VLANs intact (`S.C` SAPs) | 12 · ~10 GiB | [HTML Guide](labs/lab02-vpws-qinq/guide.html) · [README](labs/lab02-vpws-qinq/README.md) · [.clab.md](labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.md) |

*Each published lab runs a Nokia 7750 SR-1 headend (`sr1a`), four Nokia 7250 IXR-e2n access PEs (`ixr-*`), a Nokia SR Linux aggregation switch (`agg1`), and FRR customer routers on its own isolated management subnet (`172.20.41.0/24` and `172.20.42.0/24`). See [`labs/README.md`](labs/README.md) for the curriculum map and plain-English glossary.*

### Roadmap

Upcoming labs will build directly on this topology to cover:

- **Dual-Headend Active/Active Multihoming**: Dual `7750 SR-1` headends with LACP + All-Active EVPN ESIs and hairpin failover while remote access PEs remain pure Layer 2.
- **SR-MPLS & EVPN-VPWS on Remote PEs**: End-to-end SR-ISIS Node-SIDs, iBGP EVPN Route Reflectors, and RFC 8214 EVPN-VPWS with `ecmp 2` dual-headend aliasing.
- **EVPN-MPLS E-LAN (Multipoint `vpls`)**: Multipoint flat `/24` LAN with EVPN Type-2 MAC learning, Type-3 IMET flooding, and Designated Forwarder (DF) election.
- **EVPN-IRB & Multi-Tenant Customer VPRNs**: Distributed Anycast IRB gateways (`routed-vpls`), `EvL[I]` ARP sync, and isolated MP-BGP `vpn-ipv4` L3VPNs.
- **Managed Internet Gateway & Stateful Firewall**: Dedicated Internet VPRN (`0` Internet routes in `Base`), upstream eBGP transit, stateful SNAT firewall, and `cpe-check` health failover.

---

## Prerequisites

| Requirement | Details |
| :--- | :--- |
| **Containerlab & Docker** | Containerlab and Docker running on a Linux host (sudo-less `clab_admins`/`docker` group access assumed; prefix `sudo` if required on your host) |
| **Host RAM** | **16 GiB minimum** (**24–32 GiB comfortable**). Each lab uses **~10 GiB** (`5× srsim`, 12 nodes). Larger hosts can run multiple labs concurrently, though we recommend destroying one lab before starting the next to keep host RAM free. |
| **Nokia SR SIM Image** | `localhost/nokia/srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | Valid license staged at `~/licenses/srsim26.lic` (kept outside this repository) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **FRR Image** | `quay.io/frrouting/frr:10.7.1` |

**Recommended VS Code extensions:** [Remote Development](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.vscode-remote-extensionpack) (`ms-vscode-remote.vscode-remote-extensionpack`), [Containerlab](https://marketplace.visualstudio.com/items?itemName=srl-labs.vscode-containerlab) (`srl-labs.vscode-containerlab`), and optionally [Nokia SR OS / SR Linux](https://marketplace.visualstudio.com/items?itemName=srl-labs.sr-vscode) (`srl-labs.sr-vscode`) for `.sros.cfg` / `.srl.cfg` syntax highlighting.

---

## Quick Start

Both labs launch with zero custom Docker builds. We recommend running **one lab at a time** (destroying with cleanup before switching) to keep host RAM free.

1. **Deploy a lab** (wait ~15–30 seconds after start for SR OS routers to finish booting):
   - **VS Code Containerlab extension**: Open a lab's `.clab.yml` in the VS Code Containerlab Topology View and click **▶ Deploy**.
   - **Command line**:

     ```bash
     cd labs/lab01-vpws-basic
     containerlab deploy -t lab01-vpws-basic.clab.yml --reconfigure
     ```

2. **Follow the guide and verify**: Open `guide.html` in your browser (or open the `.clab.md` **Guide** tab inside the VS Code Containerlab Topology View), build Customer B, and run the custom automated test suite shipped with each lab:

   ```bash
   ./scripts/verify.sh --baseline   # Confirm Customer A is up & Customer B is clean
   ./scripts/verify.sh              # Automated control-plane, data-plane, and isolation checks
   ```

3. **Tear down before switching labs**: Click **■ Stop (Cleanup)** in the VS Code Containerlab Topology View (or right-click the lab → **Destroy (cleanup)**), or run:

   ```bash
   containerlab destroy -t lab01-vpws-basic.clab.yml --cleanup
   ```

---

## Repository Layout

```text
sros-learning-labs/
├── README.md                          # Overview, prerequisites, available labs, roadmap, and quick start
├── getting-started.html               # 9-step visual VS Code + Containerlab onboarding guide
└── labs/
    ├── README.md                      # Curriculum map, plain-English glossary, and lab CLI reference
    ├── lab01-vpws-basic/              # Lab 1: Basic L2 VPWS (epipe) & VLAN Translation
    │   ├── guide.html                 # 8-step interactive browser guide (start here)
    │   ├── README.md                  # Lab overview & quick start
    │   └── lab01-vpws-basic.clab.md   # VS Code Containerlab Topology View Guide tab walkthrough
    └── lab02-vpws-qinq/               # Lab 2: QinQ L2 VPWS (Double-Tagging)
```

*Every lab directory follows the same self-contained layout: `guide.html`, `README.md`, `<lab>.clab.md`, `<lab>.clab.yml`, `configs/`, `solutions/`, `scripts/verify.sh`, and `images/topology.svg`.*
