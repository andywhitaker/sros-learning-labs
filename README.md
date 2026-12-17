# Nokia SR OS Learning Labs (`sros-learning-labs`)

A hands-on Containerlab series introducing **Nokia SR OS** service provider networking from the ground up. Start with MPLS-free Layer 2 virtual wires (`epipe`) and end-to-end QinQ double-tagging on a single PE, with upcoming labs progressing through SR-MPLS, EVPN-VPWS multihoming, EVPN-MPLS E-LAN, and EVPN-IRB with multi-tenant VPRNs.

Each lab combines a **Nokia 7750 SR-1** PE router and **Nokia 7250 IXR-e2n** access demarcation PEs (running SR OS `srsim`) with a **Nokia SR Linux** (`7220 IXR-D2L`) aggregation switch and **FRR** customer-managed CEs and colocated hub routers.

Every lab is self-contained: its own Containerlab topology, TopoViewer layout annotations, standalone `guide.html` and interactive `.clab.md` guides, startup configs, `solutions/` reference configs, and automated `scripts/verify.sh` test suite, with an isolated management subnet (`172.20.41.0/24` – `172.20.42.0/24`).

> **New to VS Code + Containerlab?** Open the visual [**Getting Started Walkthrough (`getting-started.html`)**](getting-started.html) in any browser—or right-click it in VS Code and select **Open in Integrated Browser** (over Remote-SSH, enable `"workbench.browser.enableRemoteProxy": true` in VS Code Settings)—for a step-by-step guide covering Remote-SSH, Containerlab, SSH/Shell access, Wireshark packet captures, and the lab lifecycle.

---

## Prerequisites

| Requirement | Details |
|---|---|
| **Containerlab & Docker** | Containerlab installed with Docker running on a Linux host |
| **Host RAM** | **16 GiB minimum** (**24–32 GiB comfortable**). Each lab uses **~10 GiB** (`5× srsim`). Run one lab at a time and click **■ Stop (Cleanup)** in TopoViewer (or run `sudo containerlab destroy -t <lab>.clab.yml --cleanup`) before switching. |
| **Nokia SR SIM Image** | `localhost/nokia/srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | Valid license placed at `~/licenses/srsim26.lic` (kept outside this repository) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **FRR Image** | `quay.io/frrouting/frr:10.7.1` |

### Recommended VS Code Extensions (Optional)

- **[Remote Development (`ms-vscode-remote.vscode-remote-extensionpack`)](https://marketplace.visualstudio.com/items?itemName=ms-vscode-remote.vscode-remote-extensionpack)** — connects VS Code over **Remote-SSH** directly to your Linux Containerlab host.
- **[Containerlab (`srl-labs.vscode-containerlab`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.vscode-containerlab)** — opens any `.clab.yml` in the interactive **TopoViewer** canvas with the built-in `.clab.md` **Guide** tab (paginated walkthroughs, canvas node highlighting, and one-click commands).
- **[Nokia SR OS / SR Linux (`srl-labs.sr-vscode`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.sr-vscode)** — provides automatic syntax highlighting, validation, and LSP schema awareness for all `.sros.cfg` and `.srl.cfg` startup configs via the `# version=...` headers at the top of each file.

> **Reading HTML guides inside VS Code (zero extra extensions):** Right-click [`getting-started.html`](getting-started.html) or any lab's `guide.html` → **Open in Integrated Browser**. Over Remote-SSH, enable `"workbench.browser.enableRemoteProxy": true` in VS Code Settings (`Ctrl+,` → search `enableRemoteProxy`).

---

## Available Labs

> **Hands-on structure:** In both **Lab 1** and **Lab 2**, Customer A boots pre-configured as a live working reference alongside `agg1` and all FRR customer routers. **Customer B** starts unconfigured on its PE routers (`ixr-b1`, `ixr-b2`, and `sr1a`) so you can build and verify its services step-by-step. Complete reference configs live in each lab's `solutions/` directory.

| Lab | Directory & Links | Mode | Nodes | Mgmt Subnet | Core Protocols & Concepts |
|---|---|---|---|---|---|
| **Lab 1: Basic L2 VPWS** | [`labs/lab01-vpws-basic/`](labs/lab01-vpws-basic/) · [README](labs/lab01-vpws-basic/README.md) · [HTML Guide](labs/lab01-vpws-basic/guide.html) · [Interactive Guide](labs/lab01-vpws-basic/lab01-vpws-basic.clab.md) | Hands-on (Cust-B build) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.41.0/24` | Local single-PE `epipe` (`101`, `102`, `201`, `202`), SR Linux P2P MAC-VRFs, outer SP VLANs (`101/102/201/202`) swapped to customer trunk VLANs (`11`/`12`) — no MPLS or BGP |
| **Lab 2: QinQ L2 VPWS** | [`labs/lab02-vpws-qinq/`](labs/lab02-vpws-qinq/) · [README](labs/lab02-vpws-qinq/README.md) · [HTML Guide](labs/lab02-vpws-qinq/guide.html) · [Interactive Guide](labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.md) | Hands-on (Cust-B build) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.42.0/24` | End-to-end 802.1Q-in-802.1Q (`0x8100`), transparent IXR-e2n pass-through, SR Linux S-tag stacking, 8 SR OS `encap-type qinq` `S.C` `epipe`s (`1010`–`2040`) — no MPLS or BGP |

See [`labs/README.md`](labs/README.md) for a side-by-side comparison matrix and per-lab command cheatsheet.

---

## Quickstart Workflow

Run **one lab at a time** and destroy it with cleanup before moving to the next to keep host memory free (~10 GiB per lab).

### Option A: VS Code Containerlab TopoViewer (Recommended)

1. Open the **Containerlab** explorer in VS Code (`srl-labs.vscode-containerlab`), expand a lab folder (e.g., `labs/lab01-vpws-basic/`), and left-click its `.clab.yml` file to open **TopoViewer**.
2. Click the **▶ Play (Deploy)** button on the top TopoViewer toolbar (or right-click the lab in the Containerlab sidebar → **Deploy**) and wait **~60–90 seconds** for the Nokia SR OS (`srsim`) routers to finish booting.
3. Follow the built-in **Guide** tab (`.clab.md`) right beside the canvas—or right-click `labs/<lab>/guide.html` → **Open in Integrated Browser** in VS Code (or open it in any external browser)—to inspect Customer A and configure Customer B.
4. When finished, click **■ Stop (Cleanup)** on the TopoViewer toolbar (or right-click the lab → **Destroy (cleanup)**) to remove containers and `clab-<lab>/` runtime state before switching labs.

### Option B: Standard Containerlab CLI

```bash
cd labs/lab01-vpws-basic
sudo containerlab deploy -t lab01-vpws-basic.clab.yml
# Wait ~60–90 seconds for SR OS routers to finish booting...

# Clean up before switching labs:
sudo containerlab destroy -t lab01-vpws-basic.clab.yml --cleanup
```

### Automated Verification

Every lab includes an automated verification script (`./scripts/verify.sh`):

```bash
cd labs/lab01-vpws-basic
./scripts/verify.sh --baseline   # Confirm Customer A is up and Customer B PE routers are ready to configure
./scripts/verify.sh              # Automated control-plane, data-plane, isolation, and wire-level checks
```

---

## Roadmap / Upcoming Labs

The series continues on top of these Layer 2 foundations with four additional labs coming soon:

- **Lab 3 — EVPN-VPWS + 1-Sided vs. 2-Sided All-Active ESI Multihoming**: IS-IS Level-2, SR-ISIS with TI-LFA, iBGP EVPN, RFC 8214 EVPN-VPWS, and Virtual ES vs. LACP All-Active ESI failover.
- **Lab 4 — End-to-End SR-MPLS to Remote `7250 IXR-e2n` Access PEs**: Extending IS-IS/SR-ISIS and EVPN-VPWS out to remote access PEs with inline BGP EVPN Route Reflectors and dual-PE ECMP aliasing.
- **Lab 5 — Pure L2 EVPN-MPLS E-LAN**: Multipoint `vpls` E-LAN services with EVPN Type-1/2/3/4 routes and flat customer broadcast domains.
- **Lab 6 — EVPN-IRB + Customer VPRNs + Firewall NAT Hairpin + Internet VPRN**: Distributed Anycast IRB gateways, MP-BGP VPN-IPv4 multi-tenant VPRNs, stateful SNAT firewall hairpinning, and an isolated Internet VPRN with automated failover.

---

## Repository Layout

```text
sros-learning-labs/
├── README.md                          # Repository overview, quickstart, and roadmap
├── getting-started.html               # Visual VS Code + Containerlab onboarding walkthrough
└── labs/
    ├── README.md                      # Lab comparison matrix and quickstart commands
    ├── lab01-vpws-basic/              # Lab 1: Basic L2 VPWS (single-PE epipe, dot1q tag swap)
    │   └── guide.html                 # Standalone HTML lab guide
    └── lab02-vpws-qinq/               # Lab 2: End-to-end QinQ L2 VPWS (S.C epipe)
        └── guide.html                 # Standalone HTML lab guide
```
