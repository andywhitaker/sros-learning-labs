# Nokia SR OS Learning Labs (`sros-learning-labs`)

A 7-lab hands-on Containerlab progression introducing **Nokia SR OS** service provider networking from the ground up. Start with MPLS-free Layer 2 virtual wires (`epipe`) and end-to-end QinQ double-tagging, add dual-headend Active/Active EVPN multihoming while keeping remote access routers pure Layer 2, then extend SR-MPLS & EVPN-VPWS with ECMP aliasing out to those remote PEs, advance to multipoint EVPN-MPLS E-LAN, layer on distributed EVPN-IRB with multi-tenant customer VPRNs, and finish with a dedicated Managed Internet Gateway & Stateful Firewall (`VPRN-999`).

Each lab pairs **Nokia 7750 SR-1** headend PEs (`sr1a` in Labs 1–2; redundant `sr1a` + `sr1b` pair in Labs 3–7) and **Nokia 7250 IXR-e2n** access PEs (running SR OS `srsim`) with a **Nokia SR Linux** (`7220 IXR-D2L`) aggregation switch (`agg1`) and **FRR** customer routers—expanding in Lab 7 with an upstream `isp1` FRR router and a stateful `nftables` SNAT firewall (`fw1` running `ghcr.io/nicolaka/netshoot:v0.17`).

Every lab is self-contained: its own Containerlab topology, TopoViewer layout annotations, standalone `guide.html` and interactive `.clab.md` guides, startup configs, `solutions/` reference configs, `Makefile`, and automated `scripts/verify.sh` test suite, with an isolated management subnet (`172.20.41.0/24` – `172.20.47.0/24`).

> **New to VS Code + Containerlab?** Open the visual [**Getting Started Walkthrough (`getting-started.html`)**](getting-started.html) in any browser—or directly inside VS Code using Microsoft's **Live Preview** extension (`ms-vscode.live-server`)—for a step-by-step guide covering Remote-SSH, Containerlab, SSH/Shell access, Wireshark packet captures, and the lab lifecycle.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **Containerlab & Docker** | Containerlab installed with Docker running on a Linux host |
| **Host RAM** | **16 GiB minimum** (**24–32 GiB comfortable**). Labs 1–2 use **~10 GiB** (`5× srsim`); Labs 3–7 use **~12–15 GiB** (`6× srsim`). Run one lab at a time and click **■ Stop (Cleanup)** in TopoViewer (or run `sudo containerlab destroy -t <lab>.clab.yml --cleanup`) before switching. |
| **Nokia SR SIM Image** | `localhost/nokia/srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | Valid license placed at `~/licenses/srsim26.lic` (kept outside this repository) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **FRR Image** | `quay.io/frrouting/frr:10.7.1` |
| **Firewall Image (Lab 7)** | `ghcr.io/nicolaka/netshoot:v0.17` (`nftables` + `conntrack`), auto-pulled by Containerlab on Lab 7 — zero custom Docker build required |

### Recommended VS Code Extensions (Optional)

- **[Remote Development (`ms-vscode-remote.vscode-remote-extensionpack`)](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.vscode-remote-extensionpack)** — connects VS Code over **Remote-SSH** directly to your Linux Containerlab host.
- **[Live Preview (`ms-vscode.live-server`)](https://marketplace.visualstudio.com/items?itemName=ms-vscode.live-server)** — opens [`getting-started.html`](getting-started.html) and each lab's standalone `guide.html` inside a VS Code tab alongside your terminal and TopoViewer canvas.
- **[Containerlab (`srl-labs.vscode-containerlab`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.vscode-containerlab)** — opens any `.clab.yml` in the interactive **TopoViewer** canvas with the built-in `.clab.md` **Guide** tab (paginated walkthroughs, canvas node highlighting, and one-click commands).
- **[Nokia SR OS / SR Linux (`srl-labs.sr-vscode`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.sr-vscode)** — provides automatic syntax highlighting, validation, and LSP schema awareness for all `.sros.cfg` and `.srl.cfg` startup configs via the `# version=...` headers at the top of each file.

---

## Learning Curriculum (7 Labs)

> **Consistent Hands-On Model (All 7 Labs):** Every lab boots **Customer A** pre-configured as a live working reference alongside `agg1` and all customer FRR endpoints. **Customer B** starts unconfigured for that lab's target services so you can inspect Customer A, build Customer B step by step, and verify your work automatically. Complete working reference configs live in each lab's `solutions/` directory.

| Lab | Directory & Links | Nodes & RAM | Mgmt Subnet | Core Protocols & Concepts |
|---|---|---|---|---|
| **Lab 1: Basic L2 VPWS (`epipe`) & VLAN Translation** | [`labs/lab01-vpws-basic/`](labs/lab01-vpws-basic/) · [README](labs/lab01-vpws-basic/README.md) · [HTML Guide](labs/lab01-vpws-basic/guide.html) · [Interactive Guide](labs/lab01-vpws-basic/lab01-vpws-basic.clab.md) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~10 GiB | `172.20.41.0/24` | Single headend `sr1a`, pure L2 remote PEs, local `epipe` (`101`, `102`, `201`, `202`), SR Linux P2P MAC-VRFs, outer SP VLANs (`101`/`102`/`201`/`202`) swapped to customer trunk VLANs (`11`/`12`) — no MPLS or BGP |
| **Lab 2: QinQ L2 VPWS (Double-Tagging)** | [`labs/lab02-vpws-qinq/`](labs/lab02-vpws-qinq/) · [README](labs/lab02-vpws-qinq/README.md) · [HTML Guide](labs/lab02-vpws-qinq/guide.html) · [Interactive Guide](labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.md) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~10 GiB | `172.20.42.0/24` | Single headend `sr1a`, pure L2 remote PEs, end-to-end 802.1Q-in-802.1Q (`0x8100`), transparent IXR-e2n pass-through, SR Linux S-Tag stacking, 8 SR OS `encap-type qinq` `S.C` `epipe`s (`1010`–`2040`) — no MPLS or BGP |
| **Lab 3: Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)** | [`labs/lab03-headend-evpn-mh/`](labs/lab03-headend-evpn-mh/) · [README](labs/lab03-headend-evpn-mh/README.md) · [HTML Guide](labs/lab03-headend-evpn-mh/guide.html) · [Interactive Guide](labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.md) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~12–15 GiB | `172.20.43.0/24` | Adds `sr1b`, 802.3ad LACP LAGs (`agg1` + colo `bond0`), All-Active EVPN ESIs (`ESI-AGG1`, `ESI-CUSTB-COLO`), 2-node `sr1a ↔ sr1b` EVPN-MPLS hairpin failover, `CORE-EVPN` oper-group — remote IXRs stay 100% pure L2 |
| **Lab 4: Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)** | [`labs/lab04-sr-mpls-remote-pe/`](labs/lab04-sr-mpls-remote-pe/) · [README](labs/lab04-sr-mpls-remote-pe/README.md) · [HTML Guide](labs/lab04-sr-mpls-remote-pe/guide.html) · [Interactive Guide](labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~12–15 GiB | `172.20.44.0/24` | Extends IS-IS Level-2, SR-ISIS Node-SIDs, iBGP EVPN Route Reflectors (`sr1a`/`sr1b`), and RFC 8214 EVPN-VPWS with `ecmp 2` aliasing (Type-1 EAD routes) out to `ixr-a1`–`ixr-b2`, plus live PE failover |
| **Lab 5: EVPN-MPLS E-LAN (Multipoint `vpls`)** | [`labs/lab05-evpn-elan/`](labs/lab05-evpn-elan/) · [README](labs/lab05-evpn-elan/README.md) · [HTML Guide](labs/lab05-evpn-elan/guide.html) · [Interactive Guide](labs/lab05-evpn-elan/lab05-evpn-elan.clab.md) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~12–15 GiB | `172.20.45.0/24` | Multipoint `vpls` (`VPLS-100`/`VPLS-200`), EVPN Type-2 MAC learning, Type-3 IMET BUM flooding, Designated Forwarder (DF) election, flat `/24` site-to-site L2 switching |
| **Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs** | [`labs/lab06-evpn-irb-vprn/`](labs/lab06-evpn-irb-vprn/) · [README](labs/lab06-evpn-irb-vprn/README.md) · [HTML Guide](labs/lab06-evpn-irb-vprn/guide.html) · [Interactive Guide](labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.md) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) · ~12–15 GiB | `172.20.46.0/24` | `routed-vpls`, distributed Anycast IRB gateways with `EvL[I]` local-ES ARP sync, MP-BGP `vpn-ipv4` L3VPNs (`VPRN-100` & `VPRN-200`) |
| **Lab 7: Managed Internet Gateway & Stateful Firewall (`VPRN-999`)** | [`labs/lab07-internet-gw-fw/`](labs/lab07-internet-gw-fw/) · [README](labs/lab07-internet-gw-fw/README.md) · [HTML Guide](labs/lab07-internet-gw-fw/guide.html) · [Interactive Guide](labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.md) | 15 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `7× FRR`, `1× netshoot fw1`) · ~12–15 GiB | `172.20.47.0/24` | Dedicated Internet `VPRN-999` (0 Internet routes in `Base`), upstream eBGP to `isp1`, stateful `nftables` SNAT firewall `fw1`, `cpe-check` failover |

See [`labs/README.md`](labs/README.md) for a plain-English glossary, detailed per-lab walkthrough summaries, and a quickstart command reference.

---

## Quickstart Workflow

All **7 labs** launch identically with zero custom Docker builds. Run **one lab at a time** and destroy it with cleanup before moving to the next to keep host memory free (~10 GiB for Labs 1–2; ~12–15 GiB for Labs 3–7).

### Option A: VS Code Containerlab TopoViewer (Recommended)

1. Open the **Containerlab** explorer in VS Code (`srl-labs.vscode-containerlab`), expand any lab folder (e.g., `labs/lab01-vpws-basic/`), and left-click its `.clab.yml` file to open **TopoViewer**.
2. Click the **▶ Play (Deploy)** button on the top TopoViewer toolbar (or right-click the lab in the Containerlab sidebar → **Deploy**) and wait **~60–90 seconds** for the Nokia SR OS (`srsim`) routers to finish booting.
3. Follow the built-in **Guide** tab (`.clab.md`) right beside the canvas—or open `labs/<lab>/guide.html` in a browser or VS Code **Live Preview**—to inspect Customer A and configure Customer B.
4. When finished, click **■ Stop (Cleanup)** on the TopoViewer toolbar (or right-click the lab → **Destroy (cleanup)**) to remove containers and `clab-<lab>/` runtime state before switching labs.

### Option B: Standard Containerlab CLI

```bash
cd labs/lab01-vpws-basic
sudo containerlab deploy -t lab01-vpws-basic.clab.yml
# Wait ~60–90 seconds for SR OS routers to finish booting...

# Clean up before switching labs:
sudo containerlab destroy -t lab01-vpws-basic.clab.yml --cleanup
```

### Automated Verification & Optional `Makefile` Shortcuts

Every lab includes an automated verification script (`./scripts/verify.sh`) and an optional convenience `Makefile`:

```bash
cd labs/lab01-vpws-basic
./scripts/verify.sh --baseline   # (or: make verify-baseline) Confirm Customer A is up & Customer B is clean
./scripts/verify.sh              # (or: make verify) Automated control-plane, data-plane, and isolation checks
./scripts/verify.sh --failover   # (or: make verify-failover) Labs 3–7: live PE/link failover & recovery tests
```

*(Optional `make deploy` and `make destroy` convenience targets are also provided as thin wrappers around `sudo containerlab deploy` and `sudo containerlab destroy --cleanup`.)*

---

## Repository Layout

```text
sros-learning-labs/
├── README.md                          # Repository overview, curriculum table, and quickstart
├── getting-started.html               # Visual VS Code + Containerlab onboarding walkthrough
└── labs/
    ├── README.md                      # Plain-English glossary, lab summaries, and command cheatsheet
    ├── lab01-vpws-basic/              # Lab 1: Basic L2 VPWS (epipe) & VLAN Translation
    │   ├── README.md
    │   ├── guide.html                 # Standalone HTML lab guide
    │   └── lab01-vpws-basic.clab.md   # Interactive TopoViewer Guide
    ├── lab02-vpws-qinq/               # Lab 2: QinQ L2 VPWS (Double-Tagging)
    │   ├── README.md
    │   ├── guide.html
    │   └── lab02-vpws-qinq.clab.md
    ├── lab03-headend-evpn-mh/         # Lab 3: Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)
    │   ├── README.md
    │   ├── guide.html
    │   └── lab03-headend-evpn-mh.clab.md
    ├── lab04-sr-mpls-remote-pe/       # Lab 4: Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)
    │   ├── README.md
    │   ├── guide.html
    │   └── lab04-sr-mpls-remote-pe.clab.md
    ├── lab05-evpn-elan/               # Lab 5: EVPN-MPLS E-LAN (Multipoint vpls)
    │   ├── README.md
    │   ├── guide.html
    │   └── lab05-evpn-elan.clab.md
    ├── lab06-evpn-irb-vprn/           # Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs
    │   ├── README.md
    │   ├── guide.html
    │   └── lab06-evpn-irb-vprn.clab.md
    └── lab07-internet-gw-fw/          # Lab 7: Managed Internet Gateway & Stateful Firewall (VPRN-999)
        ├── README.md
        ├── guide.html
        └── lab07-internet-gw-fw.clab.md
```
