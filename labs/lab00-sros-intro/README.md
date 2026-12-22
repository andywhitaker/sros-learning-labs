# Lab 0: Introduction to Nokia SR OS (MD-CLI)

Get hands-on with Nokia SR OS (`26.10.R1` MD-CLI) using two 7750 SR-1 PE routers (`sr1` ↔ `sr2`) and a dual-homed FRR customer CE (`ce1`) before starting the VPWS and EVPN labs. You'll navigate MD-CLI, practice `commit confirmed` and `rollback`, move `router "Base"` from static routing to IS-IS L2, and configure an isolated L3 `vprn` service with an untagged SAP and eBGP routing policy to `ce1`.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab00-sros-intro.clab.md`](lab00-sros-intro.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **15-step interactive lab guide** in [`guide.html`](guide.html) for the real 7750 SR-1 interactive faceplate (front & rear views), visual teaching diagrams, topology inspector, copy-ready SR OS 26.10.R1 commands, live sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 0 Topology](images/topology.svg)

| Node | Role | Platform | Mgmt IP | Status |
| :--- | :--- | :--- | :--- | :--- |
| `sr1` | Hands-on PE (`10.255.0.1/32` · CUST-A AS `65000`) | Nokia 7750 SR-1 (SR OS 26.10.R1) | `172.20.40.11` | **Configure** |
| `sr2` | Reference PE (`10.255.0.2/32` · CUST-A AS `65000`) | Nokia 7750 SR-1 (SR OS 26.10.R1) | `172.20.40.12` | Reference |
| `ce1` | Dual-homed customer CE (`172.16.100.10/32` · AS `65100`) | FRRouting 10.7.1 (Linux) | `172.20.40.21` | Pre-configured |

*Each SR-1 PE runs one integrated IOM (`card 1` / `iom-1:he`) with **two heterogeneous MDAs**: `mda 1` (`me12-100gb-qsfp28`, 100G QSFP28) and `mda 2` (`me16-25gb-sfp28+2-100gb-qsfp28`, 16× 25G SFP28 + 2× 100G QSFP28). Link 1 (`1/1/c1/1`, `mode network`, `10.0.12.0/30`) carries SP core `router "Base"` (LLDP + Static → IS-IS L2). Links 2a/2b (`1/2/c1/1`, `mode access`, `c1-25g`, untagged `sap 1/2/c1/1`) hand off `vprn "CUST-A"` to dual-homed customer CE `ce1`: `sr1` ↔ `ce1:eth1` (`192.168.100.0/30`, Static → eBGP) and `sr2` ↔ `ce1:eth2` (`192.168.100.4/30`, live eBGP reference). Management subnet: `172.20.40.0/24`.*

---

## What You'll Practice

- **Decode SR OS hardware & filesystems**: Map `card 1` (`iom-1:he`) → heterogeneous `mda 1` (100G QSFP28) & `mda 2` (25G SFP28 + 2× 100G) → `1/1/c1/1` & `1/2/c1/1`, inspect `file list cf3:/`, and read BOF state with `state bof`.
- **Navigate native MD-CLI fluently**: Read the 2-line prompt, contrast `/configure`, `/state`, and `/show`, and filter output with `tree flat detail | match '...'` and `info` modifiers.
- **Operate candidate transactions safely**: Catch context-relative `compare /` diffs, run `commit confirmed 1` with `accept`/`cancel`, inspect `commit-history`, and execute `rollback 1`.
- **Progress `router "Base"` from Static to IS-IS L2**: Bring up a 100G breakout port (`c1-100g`) with LLDP, verify CPM RTM vs. IOM FIB (`show router fib 1`), and watch IS-IS L2 (pref `18`) preempt static routing.
- **Build your first isolated SR OS `service`**: Provision `vprn "CUST-A"` (`service-id 100`) on 25G SFP28 untagged `sap 1/2/c1/1` (`c1-25g`), migrate from static routing to eBGP with an explicit `policy-statement` (RFC 8212), and prove Base ↔ VPRN isolation.
- **Run everyday operator diagnostics**: Inspect `monitor port`, optical connector vs. Ethernet counters, event logs (`log-id 99` & `100`), alarms, CPU, and memory pools.

---

## Prerequisites

- **Environment setup**: Docker, Containerlab (or the VS Code Containerlab extension), the `localhost/nokia/srsim:26.10.R1` image + license, and `quay.io/frrouting/frr:10.7.1` — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html).
- **Resources**: 3 containers (2× SR-1 + 1× FRR CE, ~4 GiB RAM, 15–30s boot).

---

## Quick Start

1. Deploy the lab using either method:
   - **VS Code Containerlab extension**: Open [`lab00-sros-intro.clab.yml`](lab00-sros-intro.clab.yml) and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --reconfigure
     ```

2. Open [`guide.html`](guide.html) in your browser and follow Steps 1–15. Run the automated verification suite from the repository root at each milestone:

   ```bash
   ./labs/lab00-sros-intro/scripts/verify.sh --baseline   # 17/17: clean sr1 starter, healthy sr2 + ce1 & both MDAs up
   ./labs/lab00-sros-intro/scripts/verify.sh --static     # 21/21: optional checkpoint after Step 11 (Base static routing)
   ./labs/lab00-sros-intro/scripts/verify.sh              # 34/34: full grade after Step 14 (IS-IS + VPRN eBGP + isolation)
   ```

3. Tear down cleanly when finished (VS Code **Destroy (Cleanup)** or CLI):

   ```bash
   containerlab destroy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --cleanup
   ```

---

## Lab Directory Layout

```text
lab00-sros-intro/
├── guide.html                              # 15-step interactive browser guide (start here)
├── lab00-sros-intro.clab.md                # VS Code Containerlab Topology View Guide tab walkthrough
├── lab00-sros-intro.clab.yml               # Containerlab topology (2 SR-1 PEs + FRR ce1, ~4 GiB RAM)
├── configs/
│   ├── sros/                               # Starter config (sr1) & pre-configured PE blueprint (sr2)
│   └── frr/                                # Pre-configured dual-homed customer CE (ce1)
├── solutions/                              # Completed final reference config for sr1
├── scripts/verify.sh                       # Automated --baseline, --static, and full verification suite
└── images/
    ├── sr1-front.png                       # Official Nokia 7750 SR-1 front panel (1840x380)
    ├── sr1-rear.png                        # Real 7750 SR-1 rear panel (CC0 1.0)
    └── topology.svg                        # Static topology diagram
```

> **Note:** `containerlab` 0.83.0 prints a harmless `WARN` that `me16-25gb-sfp28+2-100gb-qsfp28` in slot 2 is not listed for `sr-1`; SR-SIM `26.10.R1` boots it `up/up` cleanly. Front panel (`sr1-front.png`) composites official high-resolution Nokia 7750 SR-1 imagery with the real `ME16-10/25GB-SFP28+2-100GB-Q` MDA-e-XP in Bay 2 (alongside `ME12-100GE-QSFP28` in Bay 1); rear panel (`sr1-rear.png`) courtesy of [netbox-community/devicetype-library](https://github.com/netbox-community/devicetype-library) (CC0 1.0).

---

## Navigation

- **Previous**: [← Getting Started](../../getting-started.html)
- **Curriculum**: [All Labs Overview](../../README.md)
- **Next**: [Lab 1: Basic L2 VPWS (Epipe) & VLAN Translation →](../lab01-vpws-basic/README.md)
