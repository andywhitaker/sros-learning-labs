# Nokia SR OS Learning Labs

Learn Nokia SR OS service provider networking by building real customer services across eight progressive Containerlab topologies (Labs 0–7)—from hands-on MD-CLI fundamentals and your first `vprn` service to plain Layer 2 virtual wires (`epipe`), redundant EVPN-MPLS, distributed Anycast IRB VPRNs, and a stateful Internet firewall. Every lab boots a live working reference (`sr2` in Lab 0; **Customer A** in Labs 1–7) so you can configure your side step by step and verify your work automatically.

> **Start Here — Open [`getting-started.html`](getting-started.html) or [Lab 0 (`guide.html`)](labs/lab00-sros-intro/guide.html)**
>
> - **Setting up VS Code + Containerlab?** Follow the 9-step visual walkthrough in [`getting-started.html`](getting-started.html) for Remote-SSH, the VS Code Containerlab Topology View, SSH/Shell access, Wireshark captures, and lab cleanup.
> - **New to Nokia SR OS (MD-CLI)?** Start with [Lab 0: Introduction to Nokia SR OS (`guide.html`)](labs/lab00-sros-intro/guide.html) — a fast 3-node (`sr1`, `sr2` + FRR `ce1`, `~4 GiB`) hands-on walkthrough of MD-CLI, candidate/rollback, ports, IS-IS, and your first dual-homed VPRN.
> - **Already fluent in SR OS?** Jump straight into [Lab 1: Basic L2 VPWS (`guide.html`)](labs/lab01-vpws-basic/guide.html) to deploy and build customer Layer 2 services.
> - **Reading HTML guides inside VS Code (Remote-SSH):** VS Code includes an experimental **Integrated Browser** remote proxy that lets you right-click any remote `.html` guide (`getting-started.html` or `labs/<lab>/guide.html`) and choose **Open in Integrated Browser** with no extra extensions or port forwarding. To enable it over Remote-SSH, open VS Code Settings (`Ctrl+,` / `Cmd+,`), search for `enableRemoteProxy`, and check **Workbench › Browser: Enable Remote Proxy** (or add `"workbench.browser.enableRemoteProxy": true` to `settings.json`). *On an older VS Code build?* Use the Containerlab Topology View's built-in **Guide** tab (`.clab.md`) or open any `.html` file in a local browser.

---

## Learning Curriculum (8 Labs)

| Lab | What You Build | Nodes & RAM | Links |
| :--- | :--- | :--- | :--- |
| **Lab 0: Introduction to Nokia SR OS (MD-CLI)** | MD-CLI navigation, candidate/rollback (`commit confirmed`), ports & `router "Base"`, Static → IS-IS L2, and your first `vprn` (Static → eBGP to dual-homed `ce1`) | 3 · ~4 GiB | [HTML Guide](labs/lab00-sros-intro/guide.html) · [README](labs/lab00-sros-intro/README.md) · [.clab.md](labs/lab00-sros-intro/lab00-sros-intro.clab.md) |
| **Lab 1: Basic L2 VPWS (`epipe`) & VLAN Translation** | Point-to-point Layer 2 circuits (`epipe`) with SP-to-customer VLAN swap (`201`/`202` → `11`/`12`) — no MPLS or BGP | 12 · ~10 GiB | [HTML Guide](labs/lab01-vpws-basic/guide.html) · [README](labs/lab01-vpws-basic/README.md) · [.clab.md](labs/lab01-vpws-basic/lab01-vpws-basic.clab.md) |
| **Lab 2: QinQ L2 VPWS (Double-Tagging)** | End-to-end 802.1Q-in-802.1Q (`0x8100`) double-tagged circuits carrying overlapping branch VLANs intact (`S.C` SAPs) | 12 · ~10 GiB | [HTML Guide](labs/lab02-vpws-qinq/guide.html) · [README](labs/lab02-vpws-qinq/README.md) · [.clab.md](labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.md) |
| **Lab 3: Dual-Headend Active/Active Multihoming** | Dual `7750 SR-1` headends (`sr1a`/`sr1b`) with LACP + All-Active EVPN ESIs and hairpin failover while remote IXRs stay pure L2 | 13 · ~12–15 GiB | [HTML Guide](labs/lab03-headend-evpn-mh/guide.html) · [README](labs/lab03-headend-evpn-mh/README.md) · [.clab.md](labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.md) |
| **Lab 4: SR-MPLS & EVPN-VPWS on Remote PEs** | End-to-end SR-ISIS Node-SIDs, iBGP EVPN Route Reflectors, and RFC 8214 EVPN-VPWS with `ecmp 2` dual-headend aliasing | 13 · ~12–15 GiB | [HTML Guide](labs/lab04-sr-mpls-remote-pe/guide.html) · [README](labs/lab04-sr-mpls-remote-pe/README.md) · [.clab.md](labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) |
| **Lab 5: EVPN-MPLS E-LAN (Multipoint `vpls`)** | Multipoint flat `/24` LAN (`VPLS-200`) with EVPN Type-2 MAC learning, Type-3 IMET flooding, and DF election | 13 · ~12–15 GiB | [HTML Guide](labs/lab05-evpn-elan/guide.html) · [README](labs/lab05-evpn-elan/README.md) · [.clab.md](labs/lab05-evpn-elan/lab05-evpn-elan.clab.md) |
| **Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs** | Distributed Anycast IRB gateways (`routed-vpls`), `EvL[I]` ARP sync, and isolated MP-BGP `vpn-ipv4` L3VPNs (`VPRN-100`/`VPRN-200`) | 13 · ~12–15 GiB | [HTML Guide](labs/lab06-evpn-irb-vprn/guide.html) · [README](labs/lab06-evpn-irb-vprn/README.md) · [.clab.md](labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.md) |
| **Lab 7: Managed Internet Gateway & Stateful Firewall** | Dedicated Internet `VPRN-999` (0 Internet routes in `Base`), upstream eBGP to `isp1`, stateful `nftables` SNAT firewall `fw1`, and `cpe-check` failover | 15 · ~12–15 GiB | [HTML Guide](labs/lab07-internet-gw-fw/guide.html) · [README](labs/lab07-internet-gw-fw/README.md) · [.clab.md](labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.md) |

*Lab 0 runs a lightweight 3-node topology (2× Nokia `7750 SR-1` PEs `sr1`/`sr2` + 1× dual-homed FRR customer CE `ce1`, `172.20.40.0/24`); Labs 1–7 run Nokia 7750 SR-1 headends, Nokia 7250 IXR-e2n access PEs, a Nokia SR Linux aggregation switch (`agg1`), and FRR customer routers on dedicated management subnets (`172.20.40.0/24`–`172.20.47.0/24`). See [`labs/README.md`](labs/README.md) for the curriculum map and plain-English glossary.*

---

## Prerequisites

| Requirement | Details |
| :--- | :--- |
| **Containerlab & Docker** | Containerlab and Docker running on a Linux host (sudo-less `clab_admins`/`docker` group access assumed; prefix `sudo` if required on your host) |
| **Host Verification Tools** | `sshpass` installed on the Linux host (used by `scripts/verify.sh` to query SR OS over SSH; e.g., `sudo apt install -y sshpass`). Labs 1–2 `verify.sh` wire-capture checks also use host `tcpdump` + `sudo nsenter` |
| **Host RAM** | **16 GiB minimum** for the full series (**24–32 GiB comfortable**). Lab 0 uses **~4 GiB** (`2× srsim`); Labs 1–2 use **~10 GiB** (`5× srsim`); Labs 3–7 use **~12–15 GiB** (`6× srsim`). Run one lab at a time and clean up before switching. |
| **Nokia SR SIM Image** | `localhost/nokia/srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | Valid license staged at `~/licenses/srsim26.lic` (kept outside this repository) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **FRR Image** | `quay.io/frrouting/frr:10.7.1` |
| **Firewall Image (Lab 7)** | `ghcr.io/nicolaka/netshoot:v0.17` (`nftables` + `conntrack`), auto-pulled by Containerlab — zero custom Docker build required |

**Recommended VS Code extensions:** [Remote Development](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.vscode-remote-extensionpack) (`ms-vscode-remote.vscode-remote-extensionpack`), [Containerlab](https://marketplace.visualstudio.com/items?itemName=srl-labs.vscode-containerlab) (`srl-labs.vscode-containerlab`), and optionally [Nokia SR OS / SR Linux](https://marketplace.visualstudio.com/items?itemName=srl-labs.sr-vscode) (`srl-labs.sr-vscode`) for `.sros.cfg` / `.srl.cfg` syntax highlighting.

---

## Quick Start

All 8 labs launch with zero custom Docker builds. We recommend running **one lab at a time** (destroying with cleanup before switching) to keep host RAM free.

1. **Deploy a lab** (wait ~15–30 seconds after start for SR OS routers to finish booting):
   - **VS Code Containerlab extension**: Open any lab's `.clab.yml` in the VS Code Containerlab Topology View and click **▶ Deploy**.
   - **Command line** (from the repository root, `sros-learning-labs`):

     ```bash
     containerlab deploy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --reconfigure
     ```

2. **Follow the guide and verify**: Open `guide.html` in your browser (or open the `.clab.md` **Guide** tab inside the VS Code Containerlab Topology View), complete the hands-on tasks, and run the custom lab verification helper included with each lab from the repository root:

   ```bash
   ./labs/lab00-sros-intro/scripts/verify.sh --baseline   # Confirm the reference is up & your router(s) are clean
   ./labs/lab00-sros-intro/scripts/verify.sh --static     # Lab 0: intermediate checkpoint after Static routing
   ./labs/lab00-sros-intro/scripts/verify.sh              # Automated control-plane, data-plane, and isolation checks
   ./labs/<lab>/scripts/verify.sh --failover              # Labs 3–7: live PE, link, or firewall failover & recovery
   ```

3. **Tear down before switching labs**: Click **■ Stop (Cleanup)** in the VS Code Containerlab Topology View (or right-click the lab → **Destroy (cleanup)**), or run:

   ```bash
   containerlab destroy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --cleanup
   ```

---

## Repository Layout

```text
sros-learning-labs/
├── README.md                          # Overview, prerequisites, curriculum table, and quick start
├── getting-started.html               # 9-step visual VS Code + Containerlab onboarding guide
└── labs/
    ├── README.md                      # Curriculum map, plain-English glossary, and lab CLI reference
    ├── lab00-sros-intro/              # Lab 0: Introduction to Nokia SR OS (MD-CLI)
    │   ├── guide.html                 # 15-step interactive browser guide (start here)
    │   ├── README.md                  # Lab overview & quick start
    │   └── lab00-sros-intro.clab.md   # VS Code Containerlab Topology View Guide tab walkthrough
    ├── lab01-vpws-basic/              # Lab 1: Basic L2 VPWS (epipe) & VLAN Translation
    ├── lab02-vpws-qinq/               # Lab 2: QinQ L2 VPWS (Double-Tagging)
    ├── lab03-headend-evpn-mh/         # Lab 3: Dual-Headend Active/Active Multihoming
    ├── lab04-sr-mpls-remote-pe/       # Lab 4: SR-MPLS & EVPN-VPWS on Remote PEs
    ├── lab05-evpn-elan/               # Lab 5: EVPN-MPLS E-LAN (Multipoint vpls)
    ├── lab06-evpn-irb-vprn/           # Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs
    └── lab07-internet-gw-fw/          # Lab 7: Managed Internet Gateway & Stateful Firewall
```

*Every lab directory (`lab00`–`lab07`) follows the same self-contained layout: `guide.html`, `README.md`, `<lab>.clab.md`, `<lab>.clab.yml`, `configs/`, `solutions/`, `scripts/verify.sh`, and `images/topology.svg`.*
