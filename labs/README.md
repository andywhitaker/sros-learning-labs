# Nokia SR OS & SR Linux Learning Labs

Welcome! This 7-lab hands-on series teaches you how service providers connect customer branch offices to central hubs, data centers, and the Internet using Nokia equipment. We start simple—with plain Layer 2 circuits and zero MPLS or BGP—and gradually introduce SR-MPLS, EVPN-VPWS, All-Active ESI multihoming, multipoint EVPN E-LAN, distributed EVPN-IRB with multi-tenant customer VPRNs, and a dedicated Managed Internet Gateway & Stateful Firewall (`VPRN-999`) one concept at a time.

Every lab is self-contained inside [Containerlab](https://containerlab.dev/) with its own topology, startup configs, automated checks, and reference `solutions/`—so you can learn by doing, verify your work automatically, and never get permanently stuck.

> **First time using VS Code with Containerlab?** Open the visual [**Getting Started Walkthrough (`../getting-started.html`)**](../getting-started.html) in any browser—or right inside VS Code with Microsoft's **Live Preview** extension (`ms-vscode.live-server`)—for a step-by-step tour of Remote-SSH, Containerlab, SSH/Shell access, Wireshark packet captures, and the lab lifecycle.

---

## How Every Lab Works

All 7 labs follow the same side-by-side pattern so you always have a live working example right next to your hands-on exercise:

- **Customer A is already working.** When a lab starts, Customer A's services are live end to end. Inspect its Nokia routers (`ixr-a1`, `ixr-a2`, and the Customer A services on `sr1a`—plus `sr1b` in Labs 3–7) whenever you want to see how a finished config looks.
- **Customer B is your hands-on build.** Customer B's branch and hub routers (`ce-b1`, `ce-b2`, `custB-colo`) and the shared aggregation switch (`agg1`) are pre-configured—your job is to configure Customer B's target services on the Nokia PE routers step by step.
- **Reading the topology diagrams (3-color legend):**
  - **Amber** — **Configure here:** the Customer B routers and services you will build.
  - **Green** — **Working reference:** Customer A's live setup, ready to inspect and compare against.
  - **Gray (dashed)** — **Pre-configured infrastructure & test endpoints:** `agg1`, customer FRR routers, and Lab 7's upstream `isp1` / firewall `fw1` (no edits needed).

> **Tip — Try the Standalone HTML (`guide.html`) or Interactive TopoViewer (`.clab.md`) Guides:**
> Every lab ships with both a standalone **`guide.html`** (viewable in any browser or inside VS Code with Microsoft's **Live Preview** extension, `ms-vscode.live-server`) and an interactive **`.clab.md`** guide alongside its `README.md`. Open the lab's `.clab.yml` in VS Code with the **Containerlab** extension (`srl-labs.vscode-containerlab`) to follow step-by-step pages, highlight routers right on the canvas, and run verification commands with a click. Installing `srl-labs.sr-vscode` also adds Nokia SR OS / SR Linux syntax highlighting for the config files.

> **Host RAM & Running One Lab at a Time:**
> Labs 1–2 run 12 containers (`5× SR OS`, **~10 GiB RAM**); Labs 3–7 run 13–15 containers (`6× SR OS`, **~12–15 GiB RAM**). We recommend **16 GiB RAM minimum** (**24–32 GiB comfortable**) and running **one lab at a time**—always click **■ Stop (Cleanup)** in TopoViewer or run `sudo containerlab destroy -t <lab>.clab.yml --cleanup` before starting the next lab.

---

## Quick Glossary (Plain English)

New to Nokia SR OS or service provider networking? Here are the core terms you'll encounter across the 7-lab progression:

| Term | What It Means in Plain English |
| :--- | :--- |
| **PE vs. CE** | **PE** (*Provider Edge*) is a service provider router you configure (our Nokia `ixr-*`, `sr1a`, and `sr1b` routers). **CE** (*Customer Edge*) is the customer's own router at a branch or data center (`ce-*` and `cust*-colo`). |
| **Epipe / VPWS** | A virtual Ethernet cable across the provider's network. Traffic enters one end and comes straight out the other, linking exactly two endpoints at Layer 2. *VPWS* is the industry term; `epipe` is Nokia SR OS's name for it. |
| **SAP** | *Service Access Point*—the exact port (and optional VLAN tag) where customer traffic enters or leaves a service on a Nokia SR OS router, such as `1/1/c3/1:11`. |
| **VLAN Translation** | Swapping one VLAN tag for another as frames pass through a router. It lets the service provider use its own internal VLANs while each customer picks whatever VLAN numbers they want on their hub link. |
| **QinQ (S-Tag & C-Tag)** | Double VLAN tagging ("VLAN inside a VLAN"). The provider wraps an outer **S-Tag** (*Service tag*) around the customer's inner **C-Tag** (*Customer tag*) so multiple branches can reuse the same inner VLANs (like `10` and `20`) without clashing. |
| **MAC-VRF** | A virtual Layer 2 switch on Nokia SR Linux. Here, `agg1` uses isolated point-to-point MAC-VRFs to switch traffic cleanly between the remote `ixr-*` access PEs and the headend `sr1a`/`sr1b` routers. |
| **SR-MPLS & Node-SID** | *Segment Routing over MPLS* replaces legacy LDP signaling with IS-IS. Each PE advertises a unique **Node-SID** label so any router can steer MPLS packets straight to that PE across the underlay. |
| **EVPN (VPWS & E-LAN)** | *Ethernet VPN* uses MP-BGP to advertise Layer 2 reachability—either point-to-point (**EVPN-VPWS**, RFC 8214) or multipoint virtual LANs (**EVPN-MPLS E-LAN** `vpls`) using Type-2 MAC routes and Type-3 IMET multicast trees. |
| **All-Active ESI & Aliasing** | A dual-homed customer site connects via an 802.3ad LACP LAG to two PEs sharing the same **Ethernet Segment Identifier (ESI)**. EVPN Type-1 and Type-4 routes let remote PEs load-balance traffic across both headend PEs (**ECMP aliasing**) and fail over automatically. |
| **EVPN-IRB (Anycast Gateway)** | *Integrated Routing and Bridging* links a `routed-vpls` Layer 2 service to a Layer 3 **VPRN**. Every PE shares the exact same gateway IP and MAC, with `EvL[I]` ARP sync across multihomed PEs so branches route locally at the nearest edge. |
| **VPRN (L3VPN)** | *Virtual Private Routed Network*—Nokia SR OS's name for an MPLS Layer 3 VPN (VRF). Each tenant (`VPRN-100`, `VPRN-200`) keeps a completely isolated routing table exchanged via MP-BGP `vpn-ipv4`. |
| **Managed Internet Gateway (`VPRN-999`)** | A dedicated Internet VPRN peering via eBGP with upstream `isp1` so the SP core `Base` router holds **0 Internet routes**. Customer VPRNs exit through a dual-homed stateful `nftables` SNAT firewall (`fw1`) monitored with `cpe-check` for automatic failover. |

---

## The 7-Lab Curriculum

Each lab uses an isolated management subnet (`172.20.41.0/24` through `172.20.47.0/24`) and the consistent **Customer A (reference) / Customer B (hands-on build)** model.

| Lab | What You'll Build | What's New | Nodes & RAM | Links |
| :--- | :--- | :--- | :--- | :--- |
| **Lab 1: Basic L2 VPWS (`epipe`) & VLAN Translation** | Point-to-point Layer 2 circuits from two branch offices to a customer hub router | Nokia `epipe` basics, SR Linux aggregation `mac-vrf`s, and VLAN tag translation (`201`/`202` → `11`/`12`) | 12 · ~10 GiB | [README](lab01-vpws-basic/README.md) · [HTML Guide](lab01-vpws-basic/guide.html) · [Interactive Guide](lab01-vpws-basic/lab01-vpws-basic.clab.md) |
| **Lab 2: QinQ L2 VPWS (Double-Tagging)** | Double-tagged Layer 2 circuits that carry each branch's own VLANs untouched to the hub | Transparent `null` access PEs (`mtu 9212`), outer S-Tag stacking on `agg1`, and `S.C` QinQ `epipe`s (`2010`–`2040`) | 12 · ~10 GiB | [README](lab02-vpws-qinq/README.md) · [HTML Guide](lab02-vpws-qinq/guide.html) · [Interactive Guide](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) |
| **Lab 3: SR-MPLS Underlay & Basic EVPN-VPWS** | End-to-end MPLS transport and single-homed EVPN-VPWS circuits across dual headend RRs | IS-IS L2 + Segment Routing Node-SIDs, MP-BGP EVPN Route Reflectors (`sr1a`/`sr1b`), RFC 8214 EVPN-VPWS | 13 · ~12–15 GiB | [README](lab03-sr-mpls-evpn-vpws/README.md) · [HTML Guide](lab03-sr-mpls-evpn-vpws/guide.html) · [Interactive Guide](lab03-sr-mpls-evpn-vpws/lab03-sr-mpls-evpn-vpws.clab.md) |
| **Lab 4: EVPN Multihoming (All-Active ESI, LACP & Aliasing)** | Active/active dual-homed customer hub circuits with ECMP load-sharing and automatic PE failover | 802.3ad LACP `lag-2`, All-Active ESI, Type-1/Type-4 routes, remote PE ECMP aliasing, `CORE-EVPN` oper-group | 13 · ~12–15 GiB | [README](lab04-evpn-multihoming/README.md) · [HTML Guide](lab04-evpn-multihoming/guide.html) · [Interactive Guide](lab04-evpn-multihoming/lab04-evpn-multihoming.clab.md) |
| **Lab 5: EVPN-MPLS E-LAN (Multipoint `vpls`)** | Flat `/24` multipoint Layer 2 domain connecting all Customer B branches and hub directly | Multipoint `vpls` (`VPLS-200`), EVPN Type-2 MAC learning, Type-3 IMET BUM flooding, DF election | 13 · ~12–15 GiB | [README](lab05-evpn-elan/README.md) · [HTML Guide](lab05-evpn-elan/guide.html) · [Interactive Guide](lab05-evpn-elan/lab05-evpn-elan.clab.md) |
| **Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs** | Distributed Anycast default gateways and isolated MP-BGP L3VPN routing per tenant | `routed-vpls`, Anycast IRB gateways with `EvL[I]` ARP sync, MP-BGP `vpn-ipv4` (`VPRN-100` & `VPRN-200`) | 13 · ~12–15 GiB | [README](lab06-evpn-irb-vprn/README.md) · [HTML Guide](lab06-evpn-irb-vprn/guide.html) · [Interactive Guide](lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.md) |
| **Lab 7: Managed Internet Gateway & Stateful Firewall (`VPRN-999`)** | Isolated Internet breakout through a dual-homed stateful SNAT firewall with health-checked failover | Dedicated Internet `VPRN-999`, eBGP to `isp1`, stateful `nftables` SNAT firewall `fw1`, `cpe-check` failover | 15 · ~12–15 GiB | [README](lab07-internet-gw-fw/README.md) · [HTML Guide](lab07-internet-gw-fw/guide.html) · [Interactive Guide](lab07-internet-gw-fw/lab07-internet-gw-fw.clab.md) |

---

## Lab-by-Lab Progression

### Lab 1 — Basic L2 VPWS (`epipe`) & VLAN Translation
Start here if this is your first Nokia SR OS lab. You'll connect Customer B's two branch routers (`ce-b1` and `ce-b2`) across the provider network to Customer B's colocated hub router (`custB-colo`) using plain Layer 2 circuits—no MPLS or BGP required. You configure `ixr-b1` and `ixr-b2` to hand branch traffic to `agg1` (which tags each site with provider VLAN `201` or `202`), then configure `sr1a` to translate those provider VLANs into Customer B's chosen hub VLANs (`11` and `12`). Even though Customer A uses the exact same hub VLANs (`11` and `12`), both customers remain completely isolated.

### Lab 2 — QinQ L2 VPWS (Double-Tagging)
In the real world, customers often run multiple VLANs inside every branch (here, VLAN `10` and VLAN `20` at every site) and want those tags delivered intact to their hub router. In Lab 2, you configure Customer B's access routers (`ixr-b1`, `ixr-b2`) to pass tagged traffic straight through untouched, while `agg1` stacks an outer provider S-Tag (`201` or `202`) on top. On `sr1a`, you build four QinQ `epipe` services (`2010`–`2040`) that match both outer and inner tags (`S.C`) and deliver double-tagged frames all the way to `custB-colo`.

### Lab 3 — SR-MPLS Underlay & Basic EVPN-VPWS
Ready to introduce MPLS and BGP without jumping straight into multihoming complexity? Lab 3 adds a second `7750 SR-1` headend router (`sr1b`) and turns the remote `7250 IXR-e2n` access routers into full MPLS PEs. You bring up IS-IS Level-2 with Segment Routing Node-SIDs and MP-BGP EVPN peering to the Route Reflectors (`sr1a`/`sr1b`) on `ixr-b1` and `ixr-b2`, then build single-homed RFC 8214 EVPN-VPWS `epipe` services across the SR-MPLS underlay to `sr1b`.

### Lab 4 — EVPN Multihoming (All-Active ESI, LACP & Aliasing)
Single-homed hubs create a single point of failure. Lab 4 connects each customer hub via an 802.3ad LACP `bond0` LAG across both `sr1a` and `sr1b`. With IS-IS, SR-MPLS, and iBGP EVPN already running, you configure Customer B's `lag-2` with matching LACP parameters and `CORE-EVPN` oper-group tracking, attach an All-Active Ethernet Segment (`ESI-CUSTB-COLO`), enable `ecmp 2` aliasing on `ixr-b1`/`ixr-b2`, inspect EVPN Type-1 and Type-4 routes, and test live PE failover.

### Lab 5 — EVPN-MPLS E-LAN (Multipoint `vpls`)
Point-to-point wires force every branch-to-branch packet to hairpin through the hub. Lab 5 upgrades the fabric to multipoint Layer 2 switching (`vpls`) so all Customer B sites share a single flat `/24` broadcast domain (`VPLS-200`). You build `VPLS-200` across `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2`, observe EVPN Type-2 MAC learning and Type-3 IMET BUM flooding, verify Designated Forwarder (DF) election on `ESI-CUSTB-COLO`, and ping directly from `ce-b1` to `ce-b2` without touching the hub.

### Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs
When customers want the provider to handle Layer 3 routing across sites, EVPN-IRB connects your multipoint `routed-vpls` directly into a dedicated tenant **VPRN**. You bind Customer B's `VPLS-200` to `VPRN-200` across all four Customer B PEs using a distributed Anycast IRB gateway (`10.20.0.1/24`) with `EvL[I]` local-ES ARP sync across `sr1a`/`sr1b`, exchange tenant prefixes over MP-BGP `vpn-ipv4`, and verify strict routing isolation from Customer A's `VPRN-100`.

### Lab 7 — Managed Internet Gateway & Stateful Firewall (`VPRN-999`)
The capstone lab adds secure, redundant Internet breakout without leaking Internet routes into the SP core. Upstream eBGP transit to `isp1` terminates inside a dedicated Internet Gateway VPRN (`VPRN-999`) so `router "Base"` carries zero Internet prefixes. The dual-homed stateful `nftables` SNAT firewall (`fw1`) runs directly on `ghcr.io/nicolaka/netshoot:v0.17` (auto-pulled by Containerlab—no custom Docker image build required), so Lab 7 launches with the same **▶ Play (Deploy)** button or `sudo containerlab deploy` command as Labs 1–6. You wire Customer B's `VPRN-200` into `fw1` and `VPRN-999` on `sr1a` and `sr1b`, configure `cpe-check` health monitoring, verify per-tenant SNAT isolation, and validate automated failover when a headend firewall link drops.

---

## Quickstart & Command Reference

All **7 labs** launch with zero custom Docker builds. Always run **one lab at a time** and clean up before switching labs.

### Option A: VS Code Containerlab TopoViewer (Recommended)

1. Open the **Containerlab** explorer in VS Code (`srl-labs.vscode-containerlab`), expand any lab folder, and left-click its `.clab.yml` file to open **TopoViewer**.
2. Click **▶ Play (Deploy)** on the top TopoViewer toolbar (or right-click the lab → **Deploy**) and wait **~60–90 seconds** for Nokia SR OS (`srsim`) to finish booting.
3. Follow the built-in **Guide** tab (`.clab.md`) or open `guide.html` via **Live Preview** to configure Customer B.
4. Click **■ Stop (Cleanup)** on the TopoViewer toolbar (or right-click the lab → **Destroy (cleanup)**) before switching labs.

### Option B: Standard Containerlab CLI

```bash
cd labs/<lab-folder>
sudo containerlab deploy -t <lab>.clab.yml              # Start all containers (zero custom builds)
# Wait ~60–90 seconds for SR OS routers to finish booting...
./scripts/verify.sh --baseline                          # Confirm Customer A works & Customer B is clean
# Follow guide.html, README.md, or <lab>.clab.md to configure Customer B
./scripts/verify.sh                                     # Automated control-plane, data-plane & isolation checks
./scripts/verify.sh --failover                          # Labs 4–7: live PE / firewall failover & recovery
sudo containerlab destroy -t <lab>.clab.yml --cleanup   # Tear down containers & remove clab-<lab>/ state
```

*(Optional `Makefile` convenience shortcuts—`make verify-baseline`, `make verify`, `make verify-failover`, `make deploy`, and `make destroy`—are also available inside every lab folder.)*

| Lab | Folder | Topology File | Mgmt Subnet | Approx. RAM | Extra Verify |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lab 1** | `labs/lab01-vpws-basic` | `lab01-vpws-basic.clab.yml` | `172.20.41.0/24` | ~10 GiB | — |
| **Lab 2** | `labs/lab02-vpws-qinq` | `lab02-vpws-qinq.clab.yml` | `172.20.42.0/24` | ~10 GiB | — |
| **Lab 3** | `labs/lab03-sr-mpls-evpn-vpws` | `lab03-sr-mpls-evpn-vpws.clab.yml` | `172.20.43.0/24` | ~12–15 GiB | — |
| **Lab 4** | `labs/lab04-evpn-multihoming` | `lab04-evpn-multihoming.clab.yml` | `172.20.44.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 5** | `labs/lab05-evpn-elan` | `lab05-evpn-elan.clab.yml` | `172.20.45.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 6** | `labs/lab06-evpn-irb-vprn` | `lab06-evpn-irb-vprn.clab.yml` | `172.20.46.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 7** | `labs/lab07-internet-gw-fw` | `lab07-internet-gw-fw.clab.yml` | `172.20.47.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
