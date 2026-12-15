# Nokia SR OS & SR Linux Learning Labs

Welcome! This 7-lab hands-on series teaches you how service providers connect customer branch offices to central hubs, data centers, and the Internet using Nokia equipment. We start simple—with plain Layer 2 circuits and zero MPLS or BGP—then add dual-headend Active/Active multihoming while keeping remote access routers pure Layer 2, extend SR-MPLS and EVPN-VPWS with ECMP aliasing out to those remote PEs, upgrade to multipoint EVPN E-LAN, layer on distributed EVPN-IRB with multi-tenant customer VPRNs, and finish with a dedicated Managed Internet Gateway & Stateful Firewall (`VPRN-999`) one concept at a time.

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
| **All-Active Multihoming (LACP & ESI)** | Connecting a dual-homed site or aggregation switch across two redundant headend PEs (`sr1a` and `sr1b`) via an 802.3ad LACP bundle (`bond0` / `lag1`) so both links forward traffic simultaneously. Both PEs share the same LACP `system-id` and **Ethernet Segment Identifier (ESI)** so the connected switch sees one logical peer. |
| **EVPN-MPLS Hairpin & `oper-group`** | In Lab 3, a direct EVPN-MPLS link between `sr1a` and `sr1b` lets frames arrive on one headend and automatically bounce ("hairpin") to its partner if a single access link fails. An **`oper-group`** (`CORE-EVPN`) watches the core link and brings down local LAG ports if a PE loses its fabric connection, avoiding silent blackholing. |
| **SR-MPLS & Node-SID** | *Segment Routing over MPLS* lets IS-IS distribute MPLS labels directly without legacy LDP signaling. Each PE advertises a unique **Node-SID** from a shared label block (SRGB) so any router can steer MPLS packets straight to that PE across the underlay. |
| **EVPN-VPWS & ECMP Aliasing** | *RFC 8214 EVPN-VPWS* uses MP-BGP Route Reflectors (`sr1a`/`sr1b`) to signal point-to-point Layer 2 circuits across MPLS automatically (replacing manual hop-by-hop VLAN stitching). **ECMP Aliasing** uses EVPN Type-1 EAD routes so remote PEs (`ixr-*`) see that both headends reach the same dual-homed hub and load-balance (`ecmp 2`) across both. |
| **EVPN-MPLS E-LAN (`vpls`), Type-2/3 & DF Election** | Upgrades point-to-point wires into a multipoint virtual switch (`vpls`) where every branch and hub shares one flat `/24` LAN. **Type-2** routes advertise learned MAC addresses over BGP, **Type-3 (IMET)** routes handle broadcast/ARP replication, and **Designated Forwarder (DF) election** + split-horizon ensure only one headend floods broadcast traffic onto a dual-homed LAG (preventing duplicates and loops). |
| **EVPN-IRB (Anycast Gateway) & `EvL[I]` ARP Sync** | *Integrated Routing and Bridging* links a Layer 2 `routed-vpls` switch internally into a Layer 3 customer **VPRN** (like a virtual SVI). Every PE shares the exact same gateway IP and virtual MAC (**Anycast Gateway**), while **`EvL[I]` ARP sync** exchanges host ARP entries via Type-2 MAC+IP routes across `sr1a`/`sr1b` so traffic routes smoothly whichever PE receives the packet. |
| **VPRN (`vpn-ipv4`), RD & RT** | *Virtual Private Routed Network*—Nokia SR OS's name for an isolated MPLS Layer 3 VPN (VRF) exchanged over MP-BGP `vpn-ipv4`. A **Route Distinguisher (RD)** makes overlapping customer IP ranges unique inside BGP, while **Route Targets (RT)** control which customer VRFs import and export routes so tenants (`VPRN-100`, `VPRN-200`) stay strictly isolated. |
| **Managed Internet Gateway (`VPRN-999`), SNAT & `cpe-check`** | Terminates upstream Internet eBGP (`isp1`) inside a separate `VPRN-999` so `router "Base"` holds **0 Internet routes**. Customer VPRNs exit through a dual-homed stateful `nftables` SNAT firewall (`fw1`) that translates private IPs to public IPs before entering `VPRN-999`, while **`cpe-check`** continuously pings the firewall next-hop and withdraws the default route if probes fail. |

---

## The 7-Lab Curriculum

Each lab uses an isolated management subnet (`172.20.41.0/24` through `172.20.47.0/24`) and the consistent **Customer A (reference) / Customer B (hands-on build)** model.

| Lab | What You'll Build | What's New | Nodes & RAM | Links |
| :--- | :--- | :--- | :--- | :--- |
| **Lab 1: Basic L2 VPWS (`epipe`) & VLAN Translation** | Point-to-point Layer 2 circuits from two branch offices to a customer hub router | Nokia `epipe` basics, SR Linux aggregation `mac-vrf`s, and VLAN tag translation (`201`/`202` → `11`/`12`) | 12 · ~10 GiB | [README](lab01-vpws-basic/README.md) · [HTML Guide](lab01-vpws-basic/guide.html) · [Interactive Guide](lab01-vpws-basic/lab01-vpws-basic.clab.md) |
| **Lab 2: QinQ L2 VPWS (Double-Tagging)** | Double-tagged Layer 2 circuits that carry each branch's own VLANs untouched to the hub | Transparent `null` access PEs (`mtu 9212`), outer S-Tag stacking on `agg1`, and `S.C` QinQ `epipe`s (`2010`–`2040`) | 12 · ~10 GiB | [README](lab02-vpws-qinq/README.md) · [HTML Guide](lab02-vpws-qinq/guide.html) · [Interactive Guide](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) |
| **Lab 3: Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)** | Active/Active dual-homed headend circuits (`sr1a` + `sr1b`) with automatic asymmetric link failover while remote IXRs remain pure L2 | 802.3ad LACP LAGs (`agg1` + colo `bond0`), All-Active EVPN ESIs, 2-node `sr1a ↔ sr1b` EVPN-MPLS hairpin, `CORE-EVPN` oper-group | 13 · ~12–15 GiB | [README](lab03-headend-evpn-mh/README.md) · [HTML Guide](lab03-headend-evpn-mh/guide.html) · [Interactive Guide](lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.md) |
| **Lab 4: Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)** | End-to-end SR-MPLS transport and RFC 8214 EVPN-VPWS circuits from remote access PEs with dual-headend ECMP load-sharing | IS-IS L2 + SR-ISIS Node-SIDs on `ixr-b1`/`ixr-b2`, iBGP EVPN Route Reflectors, EVPN-VPWS + `ecmp 2` aliasing (Type-1 EAD) | 13 · ~12–15 GiB | [README](lab04-sr-mpls-remote-pe/README.md) · [HTML Guide](lab04-sr-mpls-remote-pe/guide.html) · [Interactive Guide](lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.md) |
| **Lab 5: EVPN-MPLS E-LAN (Multipoint `vpls`)** | Flat `/24` multipoint Layer 2 domain connecting all Customer B branches and hub directly | Multipoint `vpls` (`VPLS-200`), EVPN Type-2 MAC learning, Type-3 IMET BUM flooding, DF election | 13 · ~12–15 GiB | [README](lab05-evpn-elan/README.md) · [HTML Guide](lab05-evpn-elan/guide.html) · [Interactive Guide](lab05-evpn-elan/lab05-evpn-elan.clab.md) |
| **Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs** | Distributed Anycast default gateways and isolated MP-BGP L3VPN routing per tenant | `routed-vpls`, Anycast IRB gateways with `EvL[I]` ARP sync, MP-BGP `vpn-ipv4` (`VPRN-100` & `VPRN-200`) | 13 · ~12–15 GiB | [README](lab06-evpn-irb-vprn/README.md) · [HTML Guide](lab06-evpn-irb-vprn/guide.html) · [Interactive Guide](lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.md) |
| **Lab 7: Managed Internet Gateway & Stateful Firewall (`VPRN-999`)** | Isolated Internet breakout through a dual-homed stateful SNAT firewall with health-checked failover | Dedicated Internet `VPRN-999`, eBGP to `isp1`, stateful `nftables` SNAT firewall `fw1`, `cpe-check` failover | 15 · ~12–15 GiB | [README](lab07-internet-gw-fw/README.md) · [HTML Guide](lab07-internet-gw-fw/guide.html) · [Interactive Guide](lab07-internet-gw-fw/lab07-internet-gw-fw.clab.md) |

---

## Lab-by-Lab Progression

### Lab 1 — Basic L2 VPWS (`epipe`) & VLAN Translation
Start here if this is your first Nokia SR OS lab. You'll connect Customer B's two branch routers (`ce-b1` and `ce-b2`) across the provider network to Customer B's colocated hub router (`custB-colo`) using plain Layer 2 circuits—no MPLS or BGP required. You configure `ixr-b1` and `ixr-b2` to hand branch traffic to `agg1` (which tags each site with provider VLAN `201` or `202`), then configure `sr1a` to translate those provider VLANs into Customer B's chosen hub VLANs (`11` and `12`). Even though Customer A uses the exact same hub VLANs (`11` and `12`), both customers remain completely isolated.

### Lab 2 — QinQ L2 VPWS (Double-Tagging)
In the real world, customers often run multiple VLANs inside every branch (here, VLAN `10` and VLAN `20` at every site) and want those tags delivered intact to their hub router. In Lab 2, you configure Customer B's access routers (`ixr-b1`, `ixr-b2`) to pass tagged traffic straight through untouched, while `agg1` stacks an outer provider S-Tag (`201` or `202`) on top. On `sr1a`, you build four QinQ `epipe` services (`2010`–`2040`) that match both outer and inner tags (`S.C`) and deliver double-tagged frames all the way to `custB-colo`.

### Lab 3 — Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)
A single headend router (`sr1a`) is a single point of failure. Lab 3 introduces headend redundancy one clean step at a time—adding a second `7750 SR-1` (`sr1b`) while keeping all four remote `7250 IXR-e2n` access routers **100% pure Layer 2** (just like Lab 1, with zero MPLS or BGP on the IXRs!). Both `agg1` (`lag1`) and each customer hub (`bond0`) connect via 802.3ad LACP bundles across `sr1a` and `sr1b`, which share matching LACP `system-id`s and All-Active EVPN Ethernet Segments (`ESI-AGG1`, `ESI-CUSTB-COLO`) over a direct 2-node `sr1a ↔ sr1b` EVPN-MPLS link. You configure Customer B's `lag-2`, `ESI-CUSTB-COLO`, and 2-SAP EVPN-MPLS `vpls` services (`201`/`202`) on `sr1a` and `sr1b`, inspect Type-1/Type-4 routes and `CORE-EVPN` oper-group tracking, and prove that shutting a single colo link fails over with 0% loss via the `sr1a ↔ sr1b` EVPN-MPLS hairpin (`./scripts/verify.sh --failover`).

### Lab 4 — Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)
Now that dual-headend multihoming is already running on `sr1a` and `sr1b` (with `lag-2` and `ESI-CUSTB-COLO` pre-configured from Lab 3—zero repetition!), Lab 4 replaces the Layer 2 aggregation LAG with an end-to-end routed **SR-MPLS** fabric reaching all the way out to the remote `7250 IXR-e2n` access PEs. On `ixr-b1` and `ixr-b2`, you enable IS-IS Level-2 with Segment Routing Node-SIDs (`121`/`122`), bring up iBGP EVPN peering to both Route Reflectors (`sr1a`/`sr1b`), and provision RFC 8214 **EVPN-VPWS** `epipe` services (`201`/`202`) with `ecmp 2` aliasing—then complete the matching EVPN-VPWS Epipes on `sr1a`/`sr1b`. You inspect EVPN Type-1 EAD routes reaching the remote IXRs so they load-balance across both headends automatically, and verify live PE failover (`./scripts/verify.sh --failover`).

### Lab 5 — EVPN-MPLS E-LAN (Multipoint `vpls`)
Point-to-point E-Line wires (`epipe`, Lab 4) force every branch-to-branch packet to travel all the way up to the hub and back. Lab 5 upgrades the fabric to multipoint Layer 2 switching (**E-LAN**, `vpls`) so all Customer B branches and the dual-homed hub share a single flat `/24` broadcast domain (`VPLS-200`). You build `VPLS-200` across `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2`, see how **EVPN Type-2** routes advertise learned MAC addresses over BGP and **Type-3 (IMET)** routes handle broadcast/ARP flooding, verify **Designated Forwarder (DF)** election and split-horizon on `ESI-CUSTB-COLO` (preventing duplicate frames on `bond0`), and ping directly from `ce-b1` to `ce-b2` without touching the hub.

### Lab 6 — EVPN-IRB & Multi-Tenant Customer VPRNs
When customers want the provider to handle Layer 3 routing across sites, **EVPN-IRB** connects your Layer 2 `routed-vpls` switch internally into a dedicated Layer 3 customer **VPRN** (like a virtual SVI inside SR OS). You bind Customer B's `VPLS-200` to `VPRN-200` across all four Customer B PEs using a **distributed Anycast IRB gateway** (`10.20.0.1/24` with a shared virtual MAC across every PE) plus **`EvL[I]` ARP sync** between `sr1a` and `sr1b` so hosts never need to re-ARP during failover. You then inspect MP-BGP `vpn-ipv4` Route Distinguishers (RD) and Route Targets (RT) that keep Customer B's `VPRN-200` strictly isolated from Customer A's `VPRN-100`.

### Lab 7 — Managed Internet Gateway & Stateful Firewall (`VPRN-999`)
The capstone lab adds secure, redundant Internet breakout without leaking Internet prefixes into the SP core or private customer VRFs. Upstream eBGP transit to `isp1` terminates inside a dedicated Internet Gateway VPRN (`VPRN-999`) so `router "Base"` carries **0 Internet routes**. Private traffic exits customer `VPRN-200` into a dual-homed stateful `nftables` SNAT firewall (`fw1` running `ghcr.io/nicolaka/netshoot:v0.17`—auto-pulled by Containerlab with zero custom Docker build), translates private IPs to a per-tenant public IP, and returns into `VPRN-999` toward `isp1`. You wire Customer B into `fw1` and `VPRN-999` on `sr1a` and `sr1b`, configure **`cpe-check`** health probes (which withdraw the static default route if the firewall stops responding), verify SNAT isolation, and validate automatic failover (`./scripts/verify.sh --failover`).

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
./scripts/verify.sh --failover                          # Labs 3–7: live PE / link / firewall failover & recovery
sudo containerlab destroy -t <lab>.clab.yml --cleanup   # Tear down containers & remove clab-<lab>/ state
```

*(Optional `Makefile` convenience shortcuts—`make verify-baseline`, `make verify`, `make verify-failover`, `make deploy`, and `make destroy`—are also available inside every lab folder.)*

| Lab | Folder | Topology File | Mgmt Subnet | Approx. RAM | Extra Verify |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Lab 1** | `labs/lab01-vpws-basic` | `lab01-vpws-basic.clab.yml` | `172.20.41.0/24` | ~10 GiB | — |
| **Lab 2** | `labs/lab02-vpws-qinq` | `lab02-vpws-qinq.clab.yml` | `172.20.42.0/24` | ~10 GiB | — |
| **Lab 3** | `labs/lab03-headend-evpn-mh` | `lab03-headend-evpn-mh.clab.yml` | `172.20.43.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 4** | `labs/lab04-sr-mpls-remote-pe` | `lab04-sr-mpls-remote-pe.clab.yml` | `172.20.44.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 5** | `labs/lab05-evpn-elan` | `lab05-evpn-elan.clab.yml` | `172.20.45.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 6** | `labs/lab06-evpn-irb-vprn` | `lab06-evpn-irb-vprn.clab.yml` | `172.20.46.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
| **Lab 7** | `labs/lab07-internet-gw-fw` | `lab07-internet-gw-fw.clab.yml` | `172.20.47.0/24` | ~12–15 GiB | `./scripts/verify.sh --failover` |
