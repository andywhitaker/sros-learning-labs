# Lab 4: Extending SR-MPLS & EVPN-VPWS to Remote PEs (with ECMP Aliasing)

In Lab 3, we built Active/Active dual-headend multihoming (`lag-1`/`lag-2`) on `sr1a` and `sr1b` while the remote **Nokia 7250 IXR-e2n** access PEs stayed pure Layer 2. In this lab, both headend Ethernet Segments start up from the beginning, and we add **Segment Routing MPLS (SR-MPLS)** and **RFC 8214 EVPN-VPWS** directly on the remote PEs — configuring SR-ISIS, iBGP EVPN Route Reflection, and `ecmp 2` EVPN-VPWS services so remote PEs load-balance directly across `sr1a` and `sr1b` and survive a headend link outage with 0% packet loss.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab04-sr-mpls-remote-pe.clab.md`](lab04-sr-mpls-remote-pe.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the interactive topology inspector, SR-MPLS & ECMP aliasing packet walk, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 4 Topology](images/topology.svg)

| Node(s) | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `ixr-b1`, `ixr-b2` | Remote access PEs for Customer B (`10.0.0.21`/`.22`, SIDs `16121`/`16122`) | Nokia 7250 IXR-e2n | **Configure** |
| `sr1a`, `sr1b` | Dual headend ESI PEs & iBGP EVPN RRs (`10.0.0.1`/`.2`, SIDs `16101`/`16102`) | Nokia 7750 SR-1 | **Configure** |
| `ixr-a1`, `ixr-a2` | Remote access PEs for Customer A (`10.0.0.11`/`.12`, SIDs `16111`/`16112`) | Nokia 7250 IXR-e2n | Reference |
| `agg1` | Transparent L2 underlay mux (`MTU 9212`, 4 P2P `mac-vrf-ixr-*` bridges) | Nokia 7220 IXR-D2L (SR Linux) | Pre-configured |
| `custA-colo`, `custB-colo` | Dual-homed customer colo hubs (`802.3ad bond0` already UP, VLANs `11`/`12`) | FRRouting (Linux) | Pre-configured |
| `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2` | Remote customer branch CEs (`10.10.x.x` / `10.20.x.x`) | FRRouting (Linux) | Pre-configured |

*13-node topology (`172.20.44.0/24` management, SRGB `16000–23999`, AS `65000`): both `ESI-CUSTA-COLO` (`01:00:00:00:00:01:00:00:01:00`) and `ESI-CUSTB-COLO` (`01:00:00:00:00:02:00:00:02:00`) start UP; you build SR-ISIS, iBGP EVPN, and Epipes `201`/`202`.*

---

## What You'll Practice

- **Build an LDP-free SR-MPLS underlay**: Configure SRGB `16000–23999`, IS-IS Level-2 wide metrics, and Node-SIDs `121`/`122` on `ixr-b1` and `ixr-b2` to install automatic `isis (0)` MPLS tunnels.
- **Peer remote PEs with dual Route Reflectors**: Establish iBGP `family evpn` sessions (`AS 65000`) from `ixr-b1` and `ixr-b2` to headend RRs `sr1a` (`10.0.0.1`) and `sr1b` (`10.0.0.2`).
- **Provision RFC 8214 EVPN-VPWS with `ecmp 2` aliasing**: Build Epipes `201` and `202` across `sr1a`, `sr1b`, `ixr-b1`, and `ixr-b2` using reciprocal `local`/`remote-attachment-circuit` tags and verify dual-headend Type-1 EAD aliasing.
- **Validate live headend failover via BGP mass withdrawal**: Shut `sr1a`'s colo link (`1/1/c4/1`) and confirm `ixr-b1` shifts 100% onto `sr1b` (transiting `sr1a` via Node-SID `16102`) with 0% packet loss.

---

## Prerequisites

- **~12–15 GiB free RAM** (2× SR-1 + 4× IXR-e2n + 1× SR Linux + 6× FRR).
- **Docker, Containerlab, and loaded Nokia images** — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html) for one-time host and VS Code setup.

---

## Quick Start

1. Deploy the lab using either method:
   - **VS Code Containerlab extension**: Open [`lab04-sr-mpls-remote-pe.clab.yml`](lab04-sr-mpls-remote-pe.clab.yml) and click **▶ Deploy** (or right-click under *Undeployed Local Labs* → **Deploy (Cleanup)**).
   - **Command line** (from the repository root):

     ```bash
     containerlab deploy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --reconfigure
     ```

2. Open [`guide.html`](guide.html) in your browser and follow Steps 1–8 to extend SR-MPLS and EVPN-VPWS to `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b`.
3. Verify the baseline, completed build, and live headend failover, then tear down:

   ```bash
   ./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --baseline   # Before configuring ixr-b1/ixr-b2 & Cust-B Epipes
   ./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh --failover   # Full completion check + headend ESI failover & recovery
   containerlab destroy -t labs/lab04-sr-mpls-remote-pe/lab04-sr-mpls-remote-pe.clab.yml --cleanup
   ```
   *(Run `./labs/lab04-sr-mpls-remote-pe/scripts/verify.sh` without `--failover` if you want to skip the outage test.)*

---

## Lab Files

```text
lab04-sr-mpls-remote-pe/
├── guide.html                             # 8-step interactive browser guide (start here)
├── lab04-sr-mpls-remote-pe.clab.md        # VS Code Containerlab Topology View Guide tab walkthrough
├── lab04-sr-mpls-remote-pe.clab.yml       # Containerlab topology (13 nodes, ~12-15 GiB RAM)
├── configs/                               # Startup configs (headend ESIs, RRs, Cust-A)
├── solutions/                             # Completed reference configs (ixr-b1/b2, sr1a/b)
├── scripts/verify.sh                      # Automated baseline, pass, and failover checks
└── images/topology.svg                    # Static topology diagram
```

---

## Navigation

[← Lab 3: Dual-Headend EVPN-MH](../lab03-headend-evpn-mh/README.md) · [Curriculum](../../README.md) · [Next: Lab 5 — EVPN-MPLS E-LAN →](../lab05-evpn-elan/README.md)
