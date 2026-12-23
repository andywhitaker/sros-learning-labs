# Lab 2: Full QinQ L2 VPWS (Epipe) — Double-Tagging

In Lab 1, we connected untagged customer branches over a single provider VLAN (`201`/`202`) and swapped it on `sr1a` into a single hub VLAN (`11`/`12`) using two `dot1q` Epipes. In this lab, the same physical topology stays in place, and we add **IEEE 802.1Q-in-802.1Q (QinQ) double-tagging** and **jumbo MTU (`9212`)** so every customer branch can send multiple overlapping VLANs (`10` and `20`) across a shared provider network without collisions. You'll configure transparent jumbo-MTU access PEs and four explicit `S-Tag.C-Tag` QinQ Epipes for Customer B alongside a live Customer A reference, preserving both tags all the way to the colocated hub router.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab02-vpws-qinq.clab.md`](lab02-vpws-qinq.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the interactive topology inspector, QinQ packet walk, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 2 Topology](images/topology.svg)

| Node(s) | Role | Platform | Status |
| :--- | :--- | :--- | :--- |
| `sr1a` | SP Core PE · 8 QinQ `S.C` Epipes (`0x8100`) | Nokia 7750 SR-1 (SR OS 26.10.R1) | **Configure** (Cust-B Epipes) |
| `ixr-b1`, `ixr-b2` | SP Access PEs · transparent `null`, `mtu 9212` | Nokia 7250 IXR-e2n (SR OS 26.10.R1) | **Configure** |
| `ixr-a1`, `ixr-a2` | SP Access PEs · transparent `null`, `mtu 9212` | Nokia 7250 IXR-e2n (SR OS 26.10.R1) | Reference |
| `agg1` | SP Aggregation · C-Tag preserve + S-Tag stack | Nokia 7220 IXR-D2L (SR Linux 26.7.2) | Pre-configured |
| `custA-colo`, `custB-colo`, `ce-a1`–`ce-b2` | Customer QinQ hub & tagged branch routers | FRRouting 10.7.1 (Linux) | Pre-configured |

*Customer A (`10.10.x.x`, S-Tags `101`/`102` + C-VLANs `10`/`20`, Epipes `1010`–`1040`) is pre-built as a live reference; you provision Customer B (`10.20.x.x`, S-Tags `201`/`202` + C-VLANs `10`/`20`, Epipes `2010`–`2040`). Management subnet: `172.20.42.0/24`.*

---

## What You'll Practice

- **Inspect QinQ S-Tag stacking**: Verify how `agg1` preserves customer inner C-Tags (`single-tagged-range 1..4094`) while pushing per-site outer S-Tags (`TPID_0X8100`).
- **Build transparent jumbo-MTU access PEs**: Configure `encap-type null` and `mtu 9212` on `ixr-b1` and `ixr-b2` so customer C-VLANs pass untouched with headroom for stacked headers.
- **Provision explicit `S.C` QinQ Epipes**: Create four double-tagged Epipes (`2010`–`2040`) on `sr1a` matching `1/1/c1/1:<S>.<C>` ↔ `1/1/c3/1:<S>.<C>` with `qinq-etype 0x8100`.
- **Verify per-VLAN isolation and independence**: Confirm VLAN 10 and VLAN 20 traverse independent Epipes end to end while staying strictly isolated from Customer A.
- **Capture double-tagged frames on the wire**: Watch sequential `802.1Q (0x8100)` outer S-Tag + inner C-Tag headers survive all the way into `custB-colo`.

---

## Prerequisites

- **Environment setup**: Docker, Containerlab (or the VS Code Containerlab extension), and the `localhost/nokia/srsim:26.10.R1` image + license — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html).
- **Recommended prior lab**: [Lab 1: Basic L2 VPWS (Epipe)](../lab01-vpws-basic/README.md).
- **Resources**: 12 containers (~10 GiB RAM). Wait ~30–60 seconds after deploy for all 5 SR OS routers to finish booting.
- **Host verification tools**: `scripts/verify.sh` requires `sshpass` and host `tcpdump` (with `sudo nsenter` for Section 6 wire-capture checks, which may prompt for your Linux password).

---

## Quick Start

1. Deploy the lab using either method:
   - **VS Code Containerlab extension**: Open [`lab02-vpws-qinq.clab.yml`](lab02-vpws-qinq.clab.yml) and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --reconfigure
     ```

2. Wait ~30–60 seconds for all 5 SR OS routers to finish booting, then open [`guide.html`](guide.html) in your browser and follow Steps 1–8. Run the automated verification suite from the repository root whenever ready:

   ```bash
   ./labs/lab02-vpws-qinq/scripts/verify.sh --baseline   # Confirm starting state before building Cust-B
   ./labs/lab02-vpws-qinq/scripts/verify.sh              # Full grade (all 8 QinQ Epipes, toggle test & wire proof)
   ```

3. Tear down cleanly when finished (VS Code **Destroy (Cleanup)** or CLI):

   ```bash
   containerlab destroy -t labs/lab02-vpws-qinq/lab02-vpws-qinq.clab.yml --cleanup
   ```

---

## Lab Directory Layout

```text
lab02-vpws-qinq/
├── guide.html                              # 8-step interactive browser guide (start here)
├── lab02-vpws-qinq.clab.md                 # VS Code Containerlab Topology View Guide tab walkthrough
├── lab02-vpws-qinq.clab.yml                # Containerlab topology (12 nodes, ~10 GiB RAM)
├── configs/                                # Pre-loaded startup configs (Cust-A, agg1, FRR)
├── solutions/                              # Completed reference configs (ixr-b1, ixr-b2, sr1a)
├── scripts/verify.sh                       # Automated baseline & completion verification suite
└── images/topology.svg                     # Static topology diagram
```

---

## Navigation

- **Previous**: [← Lab 1: Basic L2 VPWS (Epipe)](../lab01-vpws-basic/README.md)
- **Curriculum**: [All Labs Overview](../../README.md)
- **Next**: [Lab 3: Dual-Headend Active/Active Multihoming →](../lab03-headend-evpn-mh/README.md)
