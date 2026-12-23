# Lab 1: Basic L2 VPWS (Epipe) & VLAN Translation

In Lab 0, we learned Nokia SR OS MD-CLI fundamentals and built a single local `vprn` on a 3-node topology. In this lab, we move into our full 12-node multi-tenant service-provider topology to connect remote customer branches to colocated hub routers using isolated Layer 2 virtual wires (`epipe` services) — with zero MPLS or routing protocol complexity. You'll provision Customer B's access PEs and VLAN-translating headend Epipes alongside a live Customer A reference, letting both customers independently reuse VLANs `11` and `12`.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab01-vpws-basic.clab.md`](lab01-vpws-basic.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the interactive topology inspector, packet walk, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 1 Topology](images/topology.svg)

| Node(s) | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `sr1a` | SP Core PE · local Epipes & VLAN swap | Nokia 7750 SR-1 (SR OS 26.10.R1) | **Configure** (Cust-B Epipes) |
| `ixr-b1`, `ixr-b2` | SP Access PEs · Customer B demarcation | Nokia 7250 IXR-e2n (SR OS 26.10.R1) | **Configure** |
| `ixr-a1`, `ixr-a2` | SP Access PEs · Customer A demarcation | Nokia 7250 IXR-e2n (SR OS 26.10.R1) | Reference |
| `agg1` | SP Aggregation · 4 P2P MAC-VRFs | Nokia 7220 IXR-D2L (SR Linux 26.7.2) | Pre-configured |
| `custA-colo`, `custB-colo`, `ce-a1`–`ce-b2` | Customer hub & branch routers | FRRouting 10.7.1 (Linux) | Pre-configured |

*Customer A (`10.10.x.x`, SP VLANs `101`/`102` → Colo VLANs `11`/`12`) is pre-built as a live reference; you provision Customer B (`10.20.x.x`, SP VLANs `201`/`202` → Colo VLANs `11`/`12`). Management subnet: `172.20.41.0/24`.*

---

## What You'll Practice

- **Inspect a live reference service**: Trace Customer A across `ixr-a1`, `agg1`, and `sr1a` before building Customer B.
- **Provision SR OS access PEs**: Break out 1G SFP connectors (`c1-1g`), configure `mode access` / `encap-type null` ports, and cross-connect them in local `epipe` wires on `ixr-b1` and `ixr-b2`.
- **Build VLAN-translating Epipes**: Map SP outer VLANs `201`/`202` to Customer B's chosen colo VLANs `11`/`12` on `sr1a` without colliding with Customer A.
- **Verify reachability and isolation**: Confirm symmetric hub-and-spoke routing (`ce-b1 ↔ custB-colo ↔ ce-b2`) and strict tenant separation.
- **Prove VLAN translation on the wire**: Capture traffic on both sides of `sr1a` to watch `vlan 201`/`202` swap into `vlan 11`/`12` in real time.

---

## Prerequisites

- **Environment setup**: Docker, Containerlab (or the VS Code Containerlab extension), and the `localhost/nokia/srsim:26.10.R1` image + license — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html).
- **Resources**: 12 containers (~10 GiB RAM). Wait ~30–60 seconds after deploy for all 5 SR OS routers to finish booting.
- **Host verification tools**: `scripts/verify.sh` requires `sshpass` and host `tcpdump` (with `sudo nsenter` for Section 6 wire-capture checks, which may prompt for your Linux password).

---

## Quick Start

1. Deploy the lab using either method:
   - **VS Code Containerlab extension**: Open [`lab01-vpws-basic.clab.yml`](lab01-vpws-basic.clab.yml) and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --reconfigure
     ```

2. Wait ~30–60 seconds for all 5 SR OS routers to finish booting, then open [`guide.html`](guide.html) in your browser and follow Steps 1–8. Run the automated verification suite from the repository root whenever ready:

   ```bash
   ./labs/lab01-vpws-basic/scripts/verify.sh --baseline   # Confirm starting state before building Cust-B
   ./labs/lab01-vpws-basic/scripts/verify.sh              # Full grade after configuring ixr-b1, ixr-b2, sr1a
   ```

3. Tear down cleanly when finished (VS Code **Destroy (Cleanup)** or CLI):

   ```bash
   containerlab destroy -t labs/lab01-vpws-basic/lab01-vpws-basic.clab.yml --cleanup
   ```

---

## Lab Directory Layout

```text
lab01-vpws-basic/
├── guide.html                              # 8-step interactive browser guide (start here)
├── lab01-vpws-basic.clab.md                # VS Code Containerlab Topology View Guide tab walkthrough
├── lab01-vpws-basic.clab.yml               # Containerlab topology (12 nodes, ~10 GiB RAM)
├── configs/                                # Pre-loaded startup configs (Cust-A, agg1, FRR)
├── solutions/                              # Completed reference configs (ixr-b1, ixr-b2, sr1a)
├── scripts/verify.sh                       # Automated baseline & completion verification suite
└── images/topology.svg                     # Static topology diagram
```

---

## Navigation

- **Previous**: [← Lab 0: Introduction to Nokia SR OS (MD-CLI)](../lab00-sros-intro/README.md)
- **Curriculum**: [All Labs Overview](../../README.md)
- **Next**: [Lab 2: Full QinQ L2 VPWS (Double-Tagging) →](../lab02-vpws-qinq/README.md)
