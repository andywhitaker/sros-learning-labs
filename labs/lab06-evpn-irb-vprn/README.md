# Lab 6: EVPN-IRB & Multi-Tenant Customer VPRNs

In Lab 5, we built pure Layer 2 multipoint EVPN-MPLS E-LAN (`VPLS-100`/`VPLS-200`) with no service-provider Layer 3 routing yet. In this lab, Customer B's Layer 2 `VPLS-200` carries over pre-built, and we add **Layer 3 Integrated Routing and Bridging (EVPN-IRB)** and isolated **multi-tenant Customer VPRNs (`VPRN-100` & `VPRN-200`)** on `sr1a` and `sr1b` (**VPRN** — *Virtual Private Routed Network* — is Nokia SR OS's name for a Layer 3 **VRF**). Remote access PEs stay simple Layer 2 bridges while you enable `routed-vpls`, a distributed Anycast IRB gateway (`10.20.0.1/24`), `EvL[I]` ARP sync, and MP-BGP `vpn-ipv4` routing for Customer B.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab06-evpn-irb-vprn.clab.md`](lab06-evpn-irb-vprn.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the clickable topology inspector, EVPN-IRB packet walk, config comparisons, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 6 Topology](images/topology.svg)

| Node | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `sr1a`, `sr1b` | Headend Anycast IRB PEs & RRs (`VPRN-100` Ref / `VPRN-200` Build) | Nokia 7750 SR-1 (`SR OS 26.10.R1`) | **Configure (`VPRN-200`)** |
| `ixr-a1`, `ixr-a2` | Remote L2 EVPN-MPLS Access PEs — Customer A (`VPLS-100`) | Nokia 7250 IXR-e2n (`SR OS 26.10.R1`) | Reference (L2-only) |
| `ixr-b1`, `ixr-b2` | Remote L2 EVPN-MPLS Access PEs — Customer B (`VPLS-200`) | Nokia 7250 IXR-e2n (`SR OS 26.10.R1`) | Reference (L2-only) |
| `agg1` | MPLS underlay aggregation switch (`MTU 9212`, 4× P2P MAC-VRFs) | Nokia 7220 IXR-D2L (`SR Linux 26.7.2`) | Pre-configured |
| `custA-colo`, `ce-a1`, `ce-a2` | Customer A colo hub & CEs (`10.10.0.0/24`, GW `10.10.0.1`) | FRRouting 10.7.1 | Pre-configured |
| `custB-colo`, `ce-b1`, `ce-b2` | Customer B colo hub & CEs (`10.20.0.0/24`, GW `10.20.0.1`) | FRRouting 10.7.1 | Pre-configured |

*IS-IS Level-2 + SR-ISIS (`AS 65000`), iBGP `evpn` + `vpn-ipv4` Route Reflection, Layer 2 `VPLS-100`/`VPLS-200`, Customer A's `VPRN-100`, and management network `172.20.46.0/24` start pre-configured.*

---

## What You'll Practice

- **Connect L2 EVPN to L3 VPRNs (`routed-vpls`)**: Upgrade `VPLS-200` to `routed-vpls` and bind an IRB interface (`irb-custB`) inside `VPRN-200` without adding any L3 state on remote access PEs.
- **Deploy a distributed Anycast IRB gateway**: Share IP `10.20.0.1/24` and virtual MAC `00:00:5e:00:02:01` on `sr1a` and `sr1b` so remote PEs route to the closest headend and hosts never re-ARP on failover.
- **Verify `EvL[I]` dual-homed ARP sync**: Confirm `evpn-local-es` synchronizes `custB-colo`'s ARP entry (`10.20.0.10`) between `sr1a` and `sr1b` over EVPN Type-2 MAC+IP routes.
- **Exchange MP-BGP `vpn-ipv4` & enforce tenant isolation**: Route per-PE VPRN loopbacks (`10.20.254.1/32` & `.2/32`) over SR-ISIS, confirm zero route leakage between `VPRN-100` and `VPRN-200`, and test live Anycast IRB PE failover.

---

## Prerequisites

- **~12–15 GiB free RAM** for the 13-node topology (6× SR OS, 1× SR Linux, 6× FRR).
- **Docker, sudo-less Containerlab, Nokia SR-SIM image, and license** set up per the [Repository README](../../README.md) and [Getting Started Guide](../../getting-started.html).

---

## Quick Start

1. **Deploy the lab** using either method:
   - **VS Code Containerlab extension**: Open [`lab06-evpn-irb-vprn.clab.yml`](lab06-evpn-irb-vprn.clab.yml) and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --reconfigure
     ```

2. **Follow Steps 1–8** in [`guide.html`](guide.html) to inspect Customer A's `VPRN-100`, build `routed-vpls` + `VPRN-200` on `sr1a` and `sr1b`, and test Anycast IRB failover.
3. **Verify & tear down** from the repository root:

   ```bash
   ./labs/lab06-evpn-irb-vprn/scripts/verify.sh --baseline   # Before configuring VPRN-200 (Cust-B L2-only)
   ./labs/lab06-evpn-irb-vprn/scripts/verify.sh --failover   # Full completion check + live sr1a IRB failover & recovery
   containerlab destroy -t labs/lab06-evpn-irb-vprn/lab06-evpn-irb-vprn.clab.yml --cleanup
   ```
   *(Run `./labs/lab06-evpn-irb-vprn/scripts/verify.sh` without `--failover` if you want to skip the outage test.)*

---

## Lab Directory Layout

```text
lab06-evpn-irb-vprn/
├── guide.html                   # 8-step interactive browser guide (start here)
├── lab06-evpn-irb-vprn.clab.md  # VS Code Containerlab Topology View Guide tab walkthrough
├── lab06-evpn-irb-vprn.clab.yml # Containerlab topology (13 nodes, ~12–15 GiB RAM)
├── configs/                     # Pre-loaded startup configs (L2 VPLS + Cust-A VPRN-100)
├── solutions/                   # Complete reference configs for sr1a & sr1b
├── scripts/verify.sh            # Automated baseline, completion, and failover checks
└── images/topology.svg          # Static topology diagram
```

---

## Navigation

[← Lab 5: EVPN-MPLS E-LAN](../lab05-evpn-elan/README.md) · [Curriculum](../../README.md) · [Next: Lab 7 — Internet Gateway & Firewall →](../lab07-internet-gw-fw/README.md)
