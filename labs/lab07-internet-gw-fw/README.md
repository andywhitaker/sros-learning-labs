# Lab 7: Managed Internet Gateway & Stateful Firewall (`VPRN-999`)

In Lab 6, we built isolated internal Layer 3 Customer VPRNs (`VPRN-100` and `VPRN-200`) with distributed Anycast IRB gateways across `sr1a` and `sr1b` and no Internet breakout yet. In this capstone lab, both customer VPRNs carry over pre-built, and we add a dedicated Internet VRF (`VPRN-999`) peered with `isp1` plus a stateful `nftables` SNAT firewall (`fw1`) — delivering redundant Internet access with zero public routes in `router "Base"` and zero lateral tenant traffic. You will attach Customer B (`VPRN-200`) across `sr1a` and `sr1b` with `cpe-check` health monitoring and verify live failover.

> **Start Here — Open [`guide.html`](guide.html) in your browser** (or open [`lab07-internet-gw-fw.clab.md`](lab07-internet-gw-fw.clab.md) in the VS Code Containerlab Topology View Guide tab)
>
> Follow the **8-step interactive lab guide** in [`guide.html`](guide.html) for the interactive 15-node topology inspector, SNAT hairpin packet walk, copy-ready SR OS commands, sample outputs, and verification checks. Supports both the **VS Code Containerlab extension** and **command-line** workflows.

---

## Lab Topology

![Lab 7 Topology](images/topology.svg)

| Node(s) | Role | Platform / Image | Status |
| :--- | :--- | :--- | :--- |
| `sr1a`, `sr1b` | Headend PE / RR / Managed Internet Gateway (`AS 65000`) | Nokia `7750 SR-1` (`SR OS 26.10.R1`) | **Configure** (`VPRN-200`) |
| `ixr-a1`, `ixr-a2`, `ixr-b1`, `ixr-b2` | Remote Access PEs (SR-ISIS + EVPN-IRB + VPRN) | Nokia `7250 IXR-e2n` (`SR OS 26.10.R1`) | Reference |
| `agg1` | L2 MPLS Underlay Aggregation Switch (`MTU 9212`) | Nokia `7220 IXR-D2L` (`SR Linux 26.7.2`) | Pre-configured |
| `fw1` | Dual-homed Stateful SNAT Firewall (`nftables` + `conntrack`) | `ghcr.io/nicolaka/netshoot:v0.17` | Pre-configured |
| `isp1` | Upstream Internet Transit (`AS 65501`, `1.1.1.1`/`8.8.8.8`) | `quay.io/frrouting/frr:10.7.1` | Pre-configured |
| `custA-colo`, `ce-a1`, `ce-a2` | Customer A Routers (`VPRN-100`, SNAT `198.51.100.10`) | `quay.io/frrouting/frr:10.7.1` | Pre-configured |
| `custB-colo`, `ce-b1`, `ce-b2` | Customer B Routers (`VPRN-200`, SNAT `198.51.100.20`) | `quay.io/frrouting/frr:10.7.1` | Pre-configured |

*Management network `172.20.47.0/24`. `VPRN-999` isolates eBGP transit from `router "Base"` (`0` Internet routes in `Base`), while `fw1` hairpins tenant VLANs `1000`/`2000` (`1/1/c5/1`) into `VPRN-999` (`1/1/c6/1`) using public NAT pool `198.51.100.0/24`.*

---

## What You'll Practice

- **Isolate Internet transit in `VPRN-999`**: Inspect eBGP peering to `isp1` (`AS 65501`) with strict import/export policies so `router "Base"` holds zero Internet routes and `VPRN-999` holds zero private RFC1918 routes.
- **Attach a tenant VPRN to a shared firewall**: Build Customer B's inside firewall sub-interface (`to-fw-custB` on `sap 1/1/c5/1:2000`) across `sr1a` (`10.20.250.1/30`) and `sr1b` (`10.20.250.5/30`).
- **Protect default routes with `cpe-check`**: Track `fw1` via 1-second ICMP probes (`drop-count 2`) so SR OS automatically advertises `0.0.0.0/0` via MP-BGP `vpn-ipv4` only while the firewall path is healthy.
- **Verify stateful SNAT and lateral isolation**: Confirm `10.20.0.0/16 -> 198.51.100.20` translations in `fw1` `conntrack` and prove `VPRN-100` <-> `VPRN-200` traffic is blocked.
- **Validate live active-PE failover**: Shut `sr1a`'s firewall links and confirm zero-loss cutover to `sr1b` and automatic dual-path restoration.

---

## Prerequisites

- **~12–15 GiB free RAM** (15 containers: `2× SR-1`, `4× IXR-e2n`, `1× SR Linux`, `7× FRR`, `1× netshoot`).
- **Docker, Containerlab, Nokia SR-SIM image & license** — see the [Repository Overview](../../README.md) and [Getting Started Guide](../../getting-started.html) for full host setup.
- **Zero custom Docker builds**: `fw1` pulls `ghcr.io/nicolaka/netshoot:v0.17` automatically on first deploy.

---

## Quick Start

1. **Deploy the lab** using either workflow:
   - **VS Code Containerlab extension**: Open `lab07-internet-gw-fw.clab.yml` and click **▶ Deploy** (or right-click under Undeployed Local Labs → **Deploy (Cleanup)**).
   - **Command line**:

     ```bash
     containerlab deploy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --reconfigure
     ```

2. **Open [`guide.html`](guide.html)** in your browser (or [`lab07-internet-gw-fw.clab.md`](lab07-internet-gw-fw.clab.md) in the VS Code Containerlab Topology View) and complete Steps 1–8.
3. **Verify and tear down** from the repository root:

   ```bash
   ./labs/lab07-internet-gw-fw/scripts/verify.sh --baseline   # Before configuring Customer B
   ./labs/lab07-internet-gw-fw/scripts/verify.sh --failover   # Full completion check + cpe-check failover & recovery
   containerlab destroy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --cleanup
   ```
   *(Run `./labs/lab07-internet-gw-fw/scripts/verify.sh` without `--failover` if you want to skip the outage test.)*

---

## Lab Directory Layout

```text
lab07-internet-gw-fw/
├── guide.html                     # 8-step interactive browser guide (start here)
├── lab07-internet-gw-fw.clab.md   # VS Code Containerlab Topology View Guide tab walkthrough
├── lab07-internet-gw-fw.clab.yml  # Containerlab topology (15 nodes, ~12–15 GiB RAM)
├── configs/                       # Startup configs (underlay, VPRN-999, Cust-A, fw1, isp1)
├── solutions/                     # Completed sr1a and sr1b reference configs
├── scripts/verify.sh              # Automated baseline, completion, and failover checks
└── images/topology.svg            # Static topology diagram
```

---

## Navigation

- **Previous**: [← Lab 6: EVPN-IRB & Multi-Tenant VPRNs](../lab06-evpn-irb-vprn/README.md)
- **Curriculum**: [Nokia SR OS Learning Labs Overview](../../README.md)
- **Setup & Walkthrough**: [Getting Started Guide](../../getting-started.html)
