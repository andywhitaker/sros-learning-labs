# Lab 3: Dual-Headend Active/Active Multihoming (L2-Only Remote PEs)

In Labs 1–2, every customer circuit terminated on a single headend router (`sr1a`), creating a single point of failure. In this lab, we keep all four remote **7250 IXR-e2n** access PEs 100% pure Layer 2 (with single-tag VLANs `11`/`12`) and add a second **Nokia 7750 SR-1** (`sr1b`) paired with `sr1a` in an Active/Active EVPN-MPLS multihoming cluster. You will build Customer B's dual-homed LACP LAG, Ethernet Segment, and 2-SAP EVPN-MPLS VPLS services, then prove 0% packet loss during an asymmetric single-link failover.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab03-headend-evpn-mh.clab.md`](lab03-headend-evpn-mh.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the interactive topology inspector, normal + hairpin packet walk, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 3 Topology](images/topology.svg)

| Node(s) | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `sr1a`, `sr1b` | Dual Active/Active headend PEs (`10.0.0.1`, `10.0.0.2`, SIDs `16101`/`16102`) | Nokia 7750 SR-1 | **Configure** |
| `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2` | Pure-L2 access PEs (`epipe 101`, `102`, `201`, `202` — zero MPLS/BGP) | Nokia 7250 IXR-e2n | Reference |
| `agg1` | Access aggregation switch (`lag1` to `sr1a`/`sr1b` + 4 MAC-VRFs) | Nokia 7220 IXR-D2L (SR Linux) | Pre-configured |
| `custA-colo`, `custB-colo` | Dual-homed customer colo hubs (`802.3ad bond0`, VLANs `11`/`12`) | FRRouting (Linux) | Pre-configured |
| `ce-a1`, `ce-a2`, `ce-b1`, `ce-b2` | Remote customer branch CEs (`10.10.x.x` / `10.20.x.x`) | FRRouting (Linux) | Pre-configured |

*13-node topology (`172.20.43.0/24` management): `ESI-AGG1` (`01:00:00:00:00:00:10:00:00:10`, `lag-10`) and Customer A (`customer "10"`, `ESI-CUSTA-COLO` `01:00:00:00:00:00:11:00:00:11`, `lag-1`, VPLS `101`/`102`) are live references; you build Customer B (`customer "20"`, `ESI-CUSTB-COLO` `01:00:00:00:00:00:22:00:00:22`, `lag-2`, VPLS `201`/`202`).*

---

## What You'll Practice

- **Inspect pure-L2 access with dual-homed aggregation**: Verify how `ixr-a1`..`ixr-b2` stay 100% Layer 2 while `agg1` bundles uplinks across `sr1a` and `sr1b` via LACP `lag1`.
- **Build an All-Active LAG and Ethernet Segment**: Configure `lag-2` with a shared LACP `system-id` (`00:00:00:00:00:22`), `CORE-EVPN` oper-group tracking, and `ESI-CUSTB-COLO` (`01:00:00:00:00:00:22:00:00:22`) on both headends.
- **Provision 2-SAP EVPN-MPLS VPLS services**: Build `vpls 201` (`CUST-B-SITE1`) and `vpls 202` (`CUST-B-SITE2`) with VLAN translation (`201 ↔ 11`, `202 ↔ 12`), DF carving, and ESI split-horizon labels.
- **Prove zero-loss asymmetric failover**: Shut only `sr1a` port `1/1/c4/1` while `sr1a ↔ agg1` stays up and verify seamless EVPN-MPLS hairpinning to `sr1b` with 0% packet loss.

---

## Prerequisites

- **~12–15 GiB free RAM** (2× SR-1 + 4× IXR-e2n + 1× SR Linux + 6× FRR).
- **Docker, Containerlab, and loaded Nokia images** — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html) for one-time host and VS Code setup.

---

## Quick Start

1. Deploy the lab using either method:
   - **VS Code Containerlab extension**: Open [`lab03-headend-evpn-mh.clab.yml`](lab03-headend-evpn-mh.clab.yml) and click **▶ Deploy** (or right-click under *Undeployed Local Labs* → **Deploy (Cleanup)**).
   - **Command line** (from the repository root):

     ```bash
     containerlab deploy -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml --reconfigure
     ```

2. Open [`guide.html`](guide.html) in your browser and follow Steps 1–8 to configure Customer B on `sr1a` and `sr1b`.
3. Verify the baseline, completed build, and asymmetric single-link failover, then tear down:

   ```bash
   ./labs/lab03-headend-evpn-mh/scripts/verify.sh --baseline   # Before configuring Customer B
   ./labs/lab03-headend-evpn-mh/scripts/verify.sh --failover   # Full completion check + asymmetric failover & recovery
   containerlab destroy -t labs/lab03-headend-evpn-mh/lab03-headend-evpn-mh.clab.yml --cleanup
   ```
   *(Run `./labs/lab03-headend-evpn-mh/scripts/verify.sh` without `--failover` if you want to skip the outage test.)*

---

## Lab Files

```text
lab03-headend-evpn-mh/
├── guide.html                           # 8-step interactive browser guide (start here)
├── lab03-headend-evpn-mh.clab.md        # VS Code Containerlab Topology View Guide tab walkthrough
├── lab03-headend-evpn-mh.clab.yml       # Containerlab topology (13 nodes, ~12-15 GiB RAM)
├── configs/                             # Startup configs (2-node fabric, L2 IXRs, Cust-A)
├── solutions/                           # Completed reference configs for sr1a & sr1b
├── scripts/verify.sh                    # Automated baseline, pass, and failover checks
└── images/topology.svg                  # Static topology diagram
```

---

## Navigation

[← Lab 2: QinQ L2 VPWS](../lab02-vpws-qinq/README.md) · [Curriculum](../../README.md) · [Next: Lab 4 — SR-MPLS Remote PEs →](../lab04-sr-mpls-remote-pe/README.md)
