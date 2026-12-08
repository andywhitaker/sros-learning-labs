# Nokia SR OS Step-by-Step Learning Lab Series

A hands-on, six-lab Containerlab series introducing **Nokia SR OS** service provider networking from the ground up. You start with MPLS-free Layer 2 virtual wires on a single PE and work up to a dual-PE SR-MPLS fabric with EVPN-IRB, multi-tenant VPRNs, stateful NAT firewall hairpinning, and an isolated Internet VPRN.

Each lab combines **Nokia 7750 SR-1** core/edge routers and **Nokia 7250 IXR-e2n** access PEs (running SR OS `srsim`) with a **Nokia SR Linux** (`7220 IXR-D2L`) aggregation switch and **FRR** customer-managed CEs and colocated hub routers. Lab 6 adds an Alpine `nftables`/`conntrack` firewall and an FRR upstream ISP.

Every lab is self-contained: its own Containerlab topology, TopoViewer layout annotations, interactive `.clab.md` guide, startup configs, `Makefile`, and automated `scripts/verify.sh` test suite, with a dedicated management subnet (`172.20.41.0/24` – `172.20.46.0/24`).

---

## Prerequisites

| Requirement | Details |
|---|---|
| **Containerlab & Docker** | Containerlab installed with Docker running on a Linux host |
| **Nokia SR SIM Image** | `srsim:26.10.R1` loaded locally in Docker |
| **SR SIM License** | Valid license placed at `~/licenses/srsim26.lic` (kept outside this repository) |
| **Nokia SR Linux Image** | `ghcr.io/nokia/srlinux:26.7.2` |
| **FRR Image** | `quay.io/frrouting/frr:10.7.1` |
| **Stand-In Firewall Image (Lab 6)** | `sp-lab-fw:local` — built locally from [`docker/firewall/`](docker/firewall/Dockerfile) via `make build-fw` (also runs automatically during `make deploy` in Lab 6) |

### Recommended VS Code Extensions (Optional)

- **[Containerlab (`srl-labs.vscode-containerlab`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.vscode-containerlab)** — opens any `.clab.yml` in the interactive **TopoViewer** canvas with the built-in `.clab.md` **Guide** tab (paginated walkthroughs, canvas node highlighting, and one-click commands).
- **[Nokia SR OS / SR Linux (`srl-labs.sr-vscode`)](https://marketplace.visualstudio.com/items?itemName=srl-labs.sr-vscode)** — provides automatic syntax highlighting and schema awareness for all `.sros.cfg` and `.srl.cfg` startup configs via the `# version=...` headers at the top of each file.

---

## Lab Progression

> **How the labs are structured:** **Labs 1 and 2** include guided, hands-on Customer B configuration exercises (building Customer B's services yourself alongside a working Customer A reference). **Labs 3 through 6** boot pre-built so you can focus on live control-plane inspection, packet-walk verification, and failover testing.

| Lab | Directory & Links | Mode | Nodes | Mgmt Subnet | Core Protocols & Concepts |
|---|---|---|---|---|---|
| **Lab 1: Basic L2 VPWS** | [`labs/lab01-vpws-basic/`](labs/lab01-vpws-basic/) · [README](labs/lab01-vpws-basic/README.md) · [Guide](labs/lab01-vpws-basic/lab01-vpws-basic.clab.md) | Hands-on (Cust-B build) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.41.0/24` | Local single-PE `epipe` (`101`, `102`, `201`, `202`), SR Linux P2P MAC-VRFs, outer SP VLANs (`101/102/201/202`) swapped to customer trunk VLANs (`11`/`12`) — no MPLS or BGP |
| **Lab 2: QinQ L2 VPWS** | [`labs/lab02-vpws-qinq/`](labs/lab02-vpws-qinq/) · [README](labs/lab02-vpws-qinq/README.md) · [Guide](labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.md) | Hands-on (Cust-B build) | 12 (`1× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.42.0/24` | End-to-end 802.1Q-in-802.1Q (`0x8100`), transparent IXR-e2n pass-through, SR Linux S-tag stacking, 8 SR OS `encap-type qinq` `S.C` `epipe`s (`1010`–`2040`) — no MPLS or BGP |
| **Lab 3: EVPN-VPWS + 1-Sided vs. 2-Sided ESI** | [`labs/lab03-vpws-esi-mh/`](labs/lab03-vpws-esi-mh/) · [README](labs/lab03-vpws-esi-mh/README.md) · [Guide](labs/lab03-vpws-esi-mh/lab03-vpws-esi-mh.clab.md) | Pre-built (inspect & failover) | 13 (`4× SR-1`, `1× SR Linux`, `3× IXR-e2n`, `5× FRR`) | `172.20.43.0/24` | IS-IS L2 + SR-ISIS (`16011/12/21/22`, TI-LFA), iBGP EVPN (`AS 65000`), RFC 8214 EVPN-VPWS, 1-sided Virtual ESI (Cust-A) vs. 2-sided All-Active LACP ESI (Cust-B) |
| **Lab 4: End-to-End SR-MPLS to Remote IXR-e2n PEs** | [`labs/lab04-sr-mpls-remote-pe/`](labs/lab04-sr-mpls-remote-pe/) · [README](labs/lab04-sr-mpls-remote-pe/README.md) · [Guide](labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) | Pre-built (inspect & failover) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.44.0/24` | End-to-end IS-IS L2 + SR-ISIS (`16011`–`16042`) out to `7250 IXR-e2n` Access PEs, inline iBGP EVPN Route Reflectors (`sr1a`/`sr1b`), RFC 8214 EVPN-VPWS, Headend All-Active ESI (`ESI-CUSTA/B-COLO`) |
| **Lab 5: Pure L2 EVPN-MPLS E-LAN** | [`labs/lab05-evpn-elan/`](labs/lab05-evpn-elan/) · [README](labs/lab05-evpn-elan/README.md) · [Guide](labs/lab05-evpn-elan/lab05-evpn-elan.clab.md) | Pre-built (inspect & failover) | 13 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`) | `172.20.45.0/24` | Same end-to-end SR-ISIS + EVPN RR underlay upgraded to multipoint Pure L2 EVPN-MPLS E-LAN (`VPLS-100` / `VPLS-200`), EVPN Type-1/2/3/4, flat `10.10.0.0/24` & `10.20.0.0/24` domains |
| **Lab 6: EVPN-IRB + Customer VPRNs + FW NAT Hairpin + Internet `VPRN-999`** | [`labs/lab06-vprn-fw-internet/`](labs/lab06-vprn-fw-internet/) · [README](labs/lab06-vprn-fw-internet/README.md) · [Guide](labs/lab06-vprn-fw-internet/lab06-vprn-fw-internet.clab.md) | Pre-built (inspect & failover) | 15 (`2× SR-1`, `1× SR Linux`, `4× IXR-e2n`, `6× FRR`, `1× FW`, `1× ISP`) | `172.20.46.0/24` | MP-BGP VPN-IPv4, Anycast IRB (`EvL[I]`), `VPRN-100`/`200`, dual-homed stateful SNAT firewall (`fw1`), isolated Internet `VPRN-999` (`eBGP AS 65501`, zero Internet routes in `Base`), `cpe-check` failover |

See [`labs/README.md`](labs/README.md) for a side-by-side comparison matrix and per-lab command cheatsheet.

---

## Quickstart Workflow

Run one lab at a time and destroy it before moving to the next to keep host memory free:

```bash
cd labs/lab01-vpws-basic
make deploy
```

1. **Follow the interactive guide**: Open `labs/<lab>/<lab>.clab.yml` in VS Code with the Containerlab extension and switch to the **Guide** tab in TopoViewer (or read the `.clab.md` file directly).
2. **Verify end-to-end**:
   ```bash
   make verify            # Run automated control-plane and data-plane checks
   make verify-failover   # Available in Labs 3–6 for live link/node failover tests
   ```
3. **Clean up before switching labs**:
   ```bash
   make destroy
   ```

> **Note for Lab 6 (`lab06-vprn-fw-internet`)**: Lab 6 uses the lightweight Alpine `nftables`/`conntrack` firewall container defined in [`docker/firewall/`](docker/firewall/Dockerfile). Running `make deploy` inside `labs/lab06-vprn-fw-internet/` builds `sp-lab-fw:local` automatically, or you can build it ahead of time with `make build-fw`.

---

## Repository Layout

```text
.
├── README.md                          # Repository overview and quickstart
├── docker/
│   └── firewall/                      # Alpine nftables + conntrack image (sp-lab-fw:local) for Lab 6
└── labs/
    ├── README.md                      # Detailed 6-lab comparison table and quickstart commands
    ├── lab01-vpws-basic/              # Lab 1: Basic L2 VPWS (single-PE epipe, dot1q tag swap)
    ├── lab02-vpws-qinq/               # Lab 2: End-to-end QinQ L2 VPWS (S.C epipe)
    ├── lab03-vpws-esi-mh/             # Lab 3: IS-IS + SR-ISIS + EVPN-VPWS (1-sided vs. 2-sided ESI)
    ├── lab04-sr-mpls-remote-pe/       # Lab 4: End-to-end SR-MPLS & EVPN-VPWS to remote IXR-e2n PEs
    ├── lab05-evpn-elan/               # Lab 5: Pure L2 EVPN-MPLS E-LAN (VPLS-100 / VPLS-200)
    └── lab06-vprn-fw-internet/        # Lab 6: EVPN-IRB, Customer VPRNs, FW NAT hairpin & VPRN-999
```
