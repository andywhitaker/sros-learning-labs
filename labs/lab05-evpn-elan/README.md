# Lab 5: EVPN-MPLS E-LAN (Multipoint VPLS)

In Lab 4, we built point-to-point EVPN-VPWS (`epipe`) wires over SR-MPLS, which meant branch-to-branch traffic still hairpinned through the colo hub. In this lab, the SR-ISIS underlay, iBGP EVPN Route Reflectors, and dual-homed ESIs carry over pre-built, and we replace those wires with a multipoint **Layer 2 EVPN-MPLS E-LAN (`vpls`)** broadcast domain so remote branches switch directly PE-to-PE on one flat `/24` subnet. Customer A's `VPLS-100` (`10.10.0.0/24`) runs out of the box as a live reference while you provision Customer B's `VPLS-200` (`10.20.0.0/24`) across all four Customer B PEs and verify All-Active ESI failover.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab05-evpn-elan.clab.md`](lab05-evpn-elan.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the clickable topology inspector, EVPN packet walk, config comparisons, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 5 Topology](images/topology.svg)

| Node | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `sr1a`, `sr1b` | Headend ESI PEs & iBGP EVPN RRs (`SID 16011`, `16012`) | Nokia 7750 SR-1 (`SR OS 26.10.R1`) | **Configure (`VPLS-200`)** |
| `ixr-b1`, `ixr-b2` | Remote Access PEs — Customer B (`SID 16041`, `16042`) | Nokia 7250 IXR-e2n (`SR OS 26.10.R1`) | **Configure (`VPLS-200`)** |
| `ixr-a1`, `ixr-a2` | Remote Access PEs — Customer A (`SID 16031`, `16032`) | Nokia 7250 IXR-e2n (`SR OS 26.10.R1`) | Reference (`VPLS-100`) |
| `agg1` | MPLS underlay aggregation switch (`MTU 9212`, 4× P2P MAC-VRFs) | Nokia 7220 IXR-D2L (`SR Linux 26.7.2`) | Pre-configured |
| `custA-colo`, `ce-a1`, `ce-a2` | Customer A dual-homed colo hub & remote CEs (`10.10.0.0/24`) | FRRouting 10.7.1 | Pre-configured |
| `custB-colo`, `ce-b1`, `ce-b2` | Customer B dual-homed colo hub & remote CEs (`10.20.0.0/24`) | FRRouting 10.7.1 | Pre-configured |

*Shared IS-IS Level-2 + SR-ISIS underlay (`AS 65000`, SRGB `16000–23999`), All-Active LACP ESIs (`ESI-CUSTA-COLO` / `ESI-CUSTB-COLO`), and management network `172.20.45.0/24` start pre-configured.*

---

## What You'll Practice

- **Move from E-Line to multipoint E-LAN**: Replace hub-hairpinned `epipe` wires with `vpls "VPLS-200"` (`service-id 10200`, `evi 200`, RT `target:65000:200`) so `ce-b1` and `ce-b2` switch directly over SR-ISIS.
- **Inspect BGP EVPN Type-2 & Type-3 routes**: Observe how Type-2 (MAC/IP) routes populate remote FDBs for unicast forwarding while Type-3 (IMET) routes build the Ingress Replication flood list for ARP/BUM traffic.
- **Verify All-Active DF election & split-horizon**: Confirm exactly one headend PE (`sr1a` or `sr1b`) is elected Designated Forwarder for EVI `200` on `ESI-CUSTB-COLO`, and use `ingress-replication-bum-label true` to prevent L2 loops.
- **Prove isolation & live ESI failover**: Confirm `VPLS-100` and `VPLS-200` stay strictly isolated, then shut `sr1a`'s colo ports to test Type-1 AD-per-ES mass-withdrawal and 0%-loss LACP failover to `sr1b`.

---

## Prerequisites

- **~12–15 GiB free RAM** for the 13-node topology (6× SR OS, 1× SR Linux, 6× FRR).
- **Docker, sudo-less Containerlab, Nokia SR-SIM image, and license** set up per the [Repository README](../../README.md) and [Getting Started Guide](../../getting-started.html).

---

## Quick Start

1. **Deploy the lab** using either method:
   - **VS Code Containerlab extension**: Open [`lab05-evpn-elan.clab.yml`](lab05-evpn-elan.clab.yml) and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --reconfigure
     ```

2. **Follow Steps 1–8** in [`guide.html`](guide.html) to inspect the Customer A reference, build `VPLS-200` across `ixr-b1`, `ixr-b2`, `sr1a`, and `sr1b`, and test failover.
3. **Verify & tear down** from the repository root:

   ```bash
   ./labs/lab05-evpn-elan/scripts/verify.sh --baseline   # Before configuring Customer B
   ./labs/lab05-evpn-elan/scripts/verify.sh --failover   # Full completion check + live sr1a ESI failover & recovery
   containerlab destroy -t labs/lab05-evpn-elan/lab05-evpn-elan.clab.yml --cleanup
   ```
   *(Run `./labs/lab05-evpn-elan/scripts/verify.sh` without `--failover` if you want to skip the outage test.)*

---

## Lab Directory Layout

```text
lab05-evpn-elan/
├── guide.html               # 8-step interactive browser guide (start here)
├── lab05-evpn-elan.clab.md  # VS Code Containerlab Topology View Guide tab walkthrough
├── lab05-evpn-elan.clab.yml # Containerlab topology (13 nodes, ~12–15 GiB RAM)
├── configs/                 # Pre-loaded startup configs (underlay + Customer A)
├── solutions/               # Complete reference configs for ixr-b1/b2 & sr1a/sr1b
├── scripts/verify.sh        # Automated baseline, completion, and failover checks
└── images/topology.svg      # Static topology diagram
```

---

## Navigation

[← Lab 4: SR-MPLS & EVPN-VPWS](../lab04-sr-mpls-remote-pe/README.md) · [Curriculum](../../README.md) · [Next: Lab 6 — EVPN-IRB & Customer VPRNs →](../lab06-evpn-irb-vprn/README.md)
