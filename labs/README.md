# Nokia SR OS & SR Linux Learning Labs

Welcome! This hands-on lab series teaches you how service providers connect customer branch offices back to a customer's central hub router using Nokia equipment. We start simple—with plain Layer 2 circuits and zero MPLS or BGP—and gradually build up to full MPLS, EVPN, and multi-tenant Layer 3 VPNs one concept at a time.

Every lab is self-contained inside [Containerlab](https://containerlab.dev/) with its own topology, startup configs, automated checks, and reference `solutions/`—so you can learn by doing, verify your work automatically, and never get permanently stuck.

> **First time using VS Code with Containerlab?** Open the visual [**Getting Started Walkthrough (`../getting-started.html`)**](../getting-started.html) in any browser—or right-click it in VS Code and select **Open in Integrated Browser** (over Remote-SSH, enable `"workbench.browser.enableRemoteProxy": true` in VS Code Settings)—for a step-by-step tour of Remote-SSH, Containerlab, SSH/Shell access, Wireshark packet captures, and the lab lifecycle.

---

## How Every Lab Works

Every lab in this series follows the same side-by-side pattern so you always have a working example right next to your exercise:

- **Customer A is already working.** When a lab starts, Customer A's circuits are live end to end. Inspect its Nokia routers (`ixr-a1`, `ixr-a2`, and the Customer A services on `sr1a`) whenever you want to see how a finished config looks.
- **Customer B is your hands-on build.** Customer B's branch and hub routers are ready to pass traffic, and the shared aggregation switch (`agg1`) is already wired up—your job is to configure Customer B's Nokia PE routers (`ixr-b1`, `ixr-b2`, and `sr1a`) step by step.
- **Reading the topology diagrams (3-color legend):**
  - **Amber** — **Configure here:** the Customer B routers and services you will build.
  - **Green** — **Working reference:** Customer A's live setup, ready to inspect and compare against.
  - **Gray (dashed)** — **Pre-configured infrastructure & test endpoints:** `agg1` and the customer branch/hub routers (no edits needed).

> **Tip — Try the Standalone HTML (`guide.html`) or Interactive TopoViewer (`.clab.md`) Guides:**
> Each lab ships with both a standalone **`guide.html`** (viewable in any browser or directly inside VS Code via right-click → **Open in Integrated Browser**, with zero extra extensions; over Remote-SSH, enable `"workbench.browser.enableRemoteProxy": true`) and an interactive **`.clab.md`** guide alongside its `README.md`. Open the lab's `.clab.yml` in VS Code with the **Containerlab** extension (`srl-labs.vscode-containerlab`) to follow step-by-step pages, highlight routers right on the canvas, and run verification commands with a click. Installing `srl-labs.sr-vscode` also adds Nokia SR OS / SR Linux syntax highlighting for the config files.

---

## Quick Glossary (Plain English)

New to Nokia SR OS or service provider networking? Here are the six terms you'll see most often in Labs 1 and 2:

| Term | What It Means in Plain English |
| :--- | :--- |
| **PE vs. CE** | **PE** (*Provider Edge*) is a service provider router you configure (our Nokia `ixr-*` and `sr1a` routers). **CE** (*Customer Edge*) is the customer's own router at a branch or data center (`ce-*` and `cust*-colo`). |
| **Epipe / VPWS** | A virtual Ethernet cable across the provider's network. Traffic enters one end and comes straight out the other, linking exactly two endpoints at Layer 2. *VPWS* is the industry term; `epipe` is Nokia SR OS's name for it. |
| **SAP** | *Service Access Point*—the exact port (and optional VLAN tag) where customer traffic enters or leaves a service on a Nokia SR OS router, such as `1/1/c3/1:11`. |
| **VLAN Translation** | Swapping one VLAN tag for another as frames pass through a router. It lets the service provider use its own internal VLANs while each customer picks whatever VLAN numbers they want on their hub link. |
| **QinQ (S-Tag & C-Tag)** | Double VLAN tagging ("VLAN inside a VLAN"). The provider wraps an outer **S-Tag** (*Service tag*) around the customer's inner **C-Tag** (*Customer tag*) so multiple branches can reuse the same inner VLANs (like `10` and `20`) without clashing. |
| **MAC-VRF** | A virtual Layer 2 switch on Nokia SR Linux. Here, `agg1` uses one small point-to-point MAC-VRF per branch site to keep every customer and branch strictly isolated. |

---

## Available Labs

Both labs run 12 containers (`1× Nokia 7750 SR-1`, `1× Nokia SR Linux`, `4× Nokia 7250 IXR-e2n`, and `6× FRR` customer routers) on separate management subnets (`172.20.41.0/24` and `172.20.42.0/24`) so they never conflict.

| Lab | What You'll Build | What's New | Links |
| :--- | :--- | :--- | :--- |
| **Lab 1: Basic L2 VPWS** | Point-to-point Layer 2 circuits from two branch offices to a customer hub router | Nokia `epipe` basics, SR Linux aggregation `mac-vrf`s, and VLAN tag translation (`201`/`202` → `11`/`12`) | [README](lab01-vpws-basic/README.md) · [HTML Guide](lab01-vpws-basic/guide.html) · [Interactive Guide](lab01-vpws-basic/lab01-vpws-basic.clab.md) |
| **Lab 2: QinQ L2 VPWS** | Double-tagged Layer 2 circuits that carry each branch's own VLANs untouched to the hub | Transparent `null` access PEs (`mtu 9212`), outer S-Tag stacking on `agg1`, and `S-Tag.C-Tag` QinQ `epipe`s (`2010`–`2040`) | [README](lab02-vpws-qinq/README.md) · [HTML Guide](lab02-vpws-qinq/guide.html) · [Interactive Guide](lab02-vpws-qinq/lab02-vpws-qinq.clab.md) |

### Lab 1 — Basic L2 VPWS (VLAN Translation)
Start here if this is your first Nokia SR OS lab. You'll connect Customer B's two branch routers (`ce-b1` and `ce-b2`) across the provider network to Customer B's colocated hub router (`custB-colo`) using plain Layer 2 circuits—no MPLS or BGP required. You configure `ixr-b1` and `ixr-b2` to hand branch traffic to `agg1` (which tags each site with provider VLAN `201` or `202`), then configure `sr1a` to translate those provider VLANs into Customer B's chosen hub VLANs (`11` and `12`). Even though Customer A uses the exact same hub VLANs (`11` and `12`), both customers remain completely isolated.

### Lab 2 — QinQ L2 VPWS (Preserving Customer VLANs)
In the real world, customers often run multiple VLANs inside every branch (here, VLAN `10` and VLAN `20` at every site) and want those tags delivered intact to their hub router. In Lab 2, you configure Customer B's access routers (`ixr-b1`, `ixr-b2`) to pass tagged traffic straight through untouched, while `agg1` stacks an outer provider S-Tag (`201` or `202`) on top. On `sr1a`, you build four QinQ `epipe` services (`2010`–`2040`) that match both outer and inner tags (`S-Tag.C-Tag`) and deliver double-tagged frames all the way to `custB-colo`.

---

## Quickstart (Step-by-Step)

> **Memory tip:** Run **one lab at a time** and click **■ Stop (Cleanup)** in TopoViewer (or run `sudo containerlab destroy -t <lab>.clab.yml --cleanup`) before starting the next lab so your host RAM stays free.

### Option A: VS Code Containerlab TopoViewer (Recommended)

1. Open the **Containerlab** explorer in VS Code (`srl-labs.vscode-containerlab`), expand `labs/lab01-vpws-basic/` or `labs/lab02-vpws-qinq/`, and left-click its `.clab.yml` file to open **TopoViewer**.
2. Click **▶ Play (Deploy)** on the top TopoViewer toolbar (or right-click the lab → **Deploy**) and wait **~60–90 seconds** for Nokia SR OS (`srsim`) to finish booting.
3. Follow the built-in **Guide** tab (`.clab.md`) or right-click `guide.html` → **Open in Integrated Browser** in VS Code to configure Customer B.
4. Click **■ Stop (Cleanup)** on the TopoViewer toolbar (or right-click the lab → **Destroy (cleanup)**) before switching labs.

### Option B: Standard Containerlab CLI

Run these commands from the **repository root**.

#### Lab 1 — Basic L2 VPWS

```bash
cd labs/lab01-vpws-basic
sudo containerlab deploy -t lab01-vpws-basic.clab.yml              # Start all 12 lab containers and load startup configs
# Wait ~60–90 seconds for SR OS routers to finish booting...
./scripts/verify.sh --baseline                                     # Confirm Customer A works and Customer B is ready for you to build
# Follow guide.html, README.md, or lab01-vpws-basic.clab.md to configure Customer B on ixr-b1, ixr-b2, and sr1a
./scripts/verify.sh                                                # Test Customer A + Customer B connectivity, tenant isolation, and VLAN tags
sudo containerlab destroy -t lab01-vpws-basic.clab.yml --cleanup   # Tear down the lab and remove clab-lab01-vpws-basic/ state
```

#### Lab 2 — QinQ L2 VPWS

```bash
cd labs/lab02-vpws-qinq
sudo containerlab deploy -t lab02-vpws-qinq.clab.yml               # Start all 12 lab containers with the QinQ startup configs
# Wait ~60–90 seconds for SR OS routers to finish booting...
./scripts/verify.sh --baseline                                     # Confirm Customer A's QinQ circuits work and Customer B is ready to build
# Follow guide.html, README.md, or lab02-vpws-qinq.clab.md to configure Customer B on ixr-b1, ixr-b2, and sr1a
./scripts/verify.sh                                                # Test all 8 QinQ Epipes, live service toggle, and double-tagged packet capture
sudo containerlab destroy -t lab02-vpws-qinq.clab.yml --cleanup    # Tear down the lab and remove clab-lab02-vpws-qinq/ state
```

---

## What's Coming Next (Roadmap)

Four upcoming labs build directly on these Layer 2 foundations, solving one real-world service provider scaling problem at a time:

- **Lab 3 — Redundant Dual-Homed Circuits:** Keep customer traffic flowing automatically when a core router or link fails by connecting sites to multiple core routers at once and comparing single-sided vs. dual-sided multihoming *(IS-IS L2, SR-ISIS with TI-LFA, RFC 8214 EVPN-VPWS, and Virtual ES vs. LACP All-Active ESI across four `7750 SR-1` routers)*.
- **Lab 4 — MPLS All the Way to the Edge:** Remove the static Layer 2 aggregation bottleneck by bringing routed MPLS transport and active/active load balancing directly to the remote `7250 IXR-e2n` access routers *(end-to-end IS-IS/SR-ISIS, EVPN-VPWS, inline iBGP EVPN Route Reflectors, and dual-PE ECMP aliasing)*.
- **Lab 5 — Any-to-Any Multipoint Ethernet:** Move beyond point-to-point wires so all of a customer's branch offices can talk directly to one another over a shared virtual LAN without routing through a central hub *(multipoint EVPN-MPLS E-LAN using `VPLS-100`/`VPLS-200` and EVPN Type-1/2/3/4 routes)*.
- **Lab 6 — Managed Layer 3 VPNs, Firewalls & Internet Access:** Turn the provider network into a complete multi-tenant routed service with distributed gateways, isolated customer routing tables, stateful firewall traffic steering, and redundant Internet breakout *(EVPN-IRB Anycast gateways, MP-BGP VPN-IPv4 multi-tenant VPRNs, stateful SNAT firewall hairpinning, and an isolated Internet VPRN with automated failover)*.
