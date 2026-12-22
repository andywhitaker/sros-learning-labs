---
title: "Lab 7 — Managed Internet Gateway & Stateful Firewall (VPRN-999)"
duration: 45m
---

In the last lab (Lab 6), we built isolated Layer 3 **Customer VPRNs (`VPRN-100` and `VPRN-200`)** with distributed Anycast IRB gateways across [sr1a](node:sr1a) and [sr1b](node:sr1b), giving tenants private site-to-site routing with no Internet breakout yet. In this capstone lab, both customer VPRNs carry over pre-built, and we add a dedicated **Managed Internet Gateway (`VPRN-999`)** peered with [isp1](node:isp1) (`AS 65501`) plus a dual-homed stateful `nftables` SNAT firewall ([fw1](node:fw1)) — delivering redundant Internet breakout while keeping public routes completely out of `router "Base"` and blocking lateral tenant traffic. **Customer A**'s Internet path runs out of the box as a live reference while you attach **Customer B (`VPRN-200`)** across [sr1a](node:sr1a) and [sr1b](node:sr1b) with `cpe-check` health monitoring, and test live failover.

> **Deploying & connecting:** Launch this lab by clicking **▶ Play (Deploy)** in the VS Code Containerlab Topology View toolbar (or run `containerlab deploy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --reconfigure`; `fw1` uses `ghcr.io/nicolaka/netshoot:v0.17` with zero custom Docker builds). When finished, click **■ Stop / Destroy (with cleanup)** (or run `containerlab destroy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --cleanup`). Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the Linux/FRR nodes ([isp1](node:isp1), [fw1](node:fw1), [custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide.

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Inspect `VPRN-999`, [fw1](node:fw1), and Customer A's live Internet path**: Confirm `router "Base"` holds zero Internet routes, inspect upstream eBGP to [isp1](node:isp1), and verify Customer A's working SNAT breakout alongside Customer B's pre-built internal `VPRN-200`. *(Steps 2–4)*
- **Attach Customer B (`VPRN-200`) to [fw1](node:fw1) on [sr1a](node:sr1a) and [sr1b](node:sr1b)**: Add inside firewall sub-interface `to-fw-custB` on `sap 1/1/c5/1:2000` and a conditional `0.0.0.0/0` default route tracked by ICMP `cpe-check`. *(Steps 5–6)*
- **Verify stateful SNAT & strict tenant isolation**: Confirm Customer B branches reach `8.8.8.8` translated to `198.51.100.20` in `conntrack` while lateral traffic to Customer A (`VPRN-100`) is dropped. *(Step 7)*
- **Prove `cpe-check` & active-PE failover**: Trigger a failure on [sr1a](node:sr1a) and verify automatic `0.0.0.0/0` withdrawal and seamless failover to [sr1b](node:sr1b). *(Step 8)*

Every customer router ([custA-colo](node:custA-colo), [ce-a1](node:ce-a1), [ce-a2](node:ce-a2), [custB-colo](node:custB-colo), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) carries a single static default route pointing to its distributed **Anycast IRB** gateway (`10.10.0.1` in `VPRN-100`, `10.20.0.1` in `VPRN-200`). Inter-site loopback traffic stays inside each tenant VPRN over **MP-BGP `vpn-ipv4` and SR-ISIS**.

For Internet breakout, tenant VPRNs on the headend pair ([sr1a](node:sr1a) and [sr1b](node:sr1b)) hand traffic out an 802.1Q firewall inside trunk (`1/1/c5/1`: VLAN `1000` for Customer A, VLAN `2000` for Customer B) into [fw1](node:fw1). The firewall enforces lateral tenant isolation, performs per-tenant **stateful SNAT** (`10.10.0.0/16 -> 198.51.100.10`, `10.20.0.0/16 -> 198.51.100.20`), and forwards translated packets back onto dedicated outside ports (`1/1/c6/1`) in **Internet `VPRN-999`**, which peers eBGP with [isp1](node:isp1) (`AS 65501`).

### Key concepts in this lab

- **Why a separate `VPRN-999` Internet VRF exists**: Keeping full Internet eBGP routes out of `router "Base"` protects the MPLS underlay/core from Internet routing churn and outside exposure, while also keeping public routes strictly separated from private customer VPRNs (`VPRN-100`, `VPRN-200`).
- **The Stateful Firewall SNAT Hairpin (3 plain steps)**:
  1. **Private exit**: Customer B Internet traffic leaves `VPRN-200` on [sr1a](node:sr1a)/[sr1b](node:sr1b) and enters [fw1](node:fw1) on VLAN `2000`.
  2. **Stateful SNAT & policy on `fw1`**: `nftables` blocks lateral tenant-to-tenant traffic, translates private `10.20.x.x` sources to public `198.51.100.20`, and tracks connection state in `conntrack`.
  3. **Public return**: Translated traffic returns to [sr1a](node:sr1a)/[sr1b](node:sr1b) inside `VPRN-999` (on `1/1/c6/1`) and leaves to [isp1](node:isp1). Return packets reverse the hairpin so `fw1` un-NATs them back to `10.20.x.x`.
- **Why `cpe-check` matters**: A static `0.0.0.0/0` route normally stays installed as long as the local port is up—even if the firewall behind it is unreachable, blackholing traffic. `cpe-check` continuously pings the firewall next-hop (`interval 1`) and automatically withdraws `0.0.0.0/0` if 2 probes fail, shifting all traffic cleanly to [sr1b](node:sr1b).

---

### What is pre-configured vs. what you will build

- **Already working (live reference & fixed infrastructure)**: The SR-ISIS underlay and [agg1](node:agg1), all four remote Access PEs ([ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)), [fw1](node:fw1), [isp1](node:isp1), all six customer FRR routers, `VPRN-999` (eBGP to `isp1`, outside link to `fw1`, and aggregate `198.51.100.0/24` NAT pool return route), **Customer A's complete working Internet path (`VPRN-100`)**, and **Customer B's internal site-to-site `VPRN-200`** routing.

- **Your hands-on task**: Attach **Customer B (`VPRN-200`)** to the Managed Internet Gateway on [sr1a](node:sr1a) and [sr1b](node:sr1b) — configure the inside firewall sub-interface (`to-fw-custB` on `sap 1/1/c5/1:2000`), add the conditional `0.0.0.0/0` default route with ICMP `cpe-check` health monitoring (`interval 1`, `drop-count 2`), verify stateful SNAT and strict multi-tenant isolation, and test live active-PE failover.

## 2. Trace the Internet packet flow & addressing map

Follow how an Internet ping from [ce-b1](node:ce-b1) (`10.20.11.1`) reaches `8.8.8.8` on [isp1](node:isp1) once Customer B is attached:

1. [ce-b1](node:ce-b1) **(customer branch router)** sends an ICMP echo (`10.20.11.1 -> 8.8.8.8`) out `eth1` toward its Anycast IRB default gateway `10.20.0.1` (hosted directly on the on-prem provider PE [ixr-b1](node:ixr-b1)).

2. [ixr-b1](node:ixr-b1) **(provider router on customer's premises)** receives the frame in `VPLS-200`, routes it into `VPRN-200`, matches `0.0.0.0/0` learned via MP-BGP `vpn-ipv4`, and encapsulates it over **SR-ISIS** (Node-SID `16011`/`16012` + VPN label) across the **provider access circuit** and [agg1](node:agg1) **(SP aggregation switch in the POP)** to [sr1a](node:sr1a) (or [sr1b](node:sr1b)).

3. [sr1a](node:sr1a) **(SP headend PE in the POP)** pops the MPLS labels in `VPRN-200`, matches the `cpe-check`-monitored static `0.0.0.0/0 -> 10.20.250.2`, and transmits the packet out `to-fw-custB` (`sap 1/1/c5/1:2000`, **VLAN 2000**) to [fw1](node:fw1).

4. [fw1](node:fw1) **(SP POP stateful firewall)** receives the packet on `eth1.2000`, permits outbound Internet traffic in `nftables` (`inet filter forward` while dropping any lateral `VLAN 2000 <-> VLAN 1000` flow), creates a stateful `conntrack` entry, **SNATs `10.20.11.1 -> 198.51.100.20`**, and hairpins it out `eth3` (`198.51.100.2/30`) back to [sr1a](node:sr1a).

5. [sr1a](node:sr1a) receives the translated packet on dedicated outside port `1/1/c6/1` inside **`VPRN-999`**, matches eBGP route `8.8.8.8/32` from `AS 65501`, and forwards it out `1/1/c7/1` (`192.0.2.1/30`) to [isp1](node:isp1) **(upstream transit ISP)**.

6. [isp1](node:isp1) replies to `198.51.100.20` using the `198.51.100.0/24` NAT pool route advertised by `VPRN-999`; `sr1a` hands the return packet to [fw1](node:fw1) on `1/1/c6/1`, `fw1` un-NATs `198.51.100.20 -> 10.20.11.1` via `conntrack`, and returns it on `eth1.2000` into `VPRN-200` and back over SR-ISIS to [ce-b1](node:ce-b1).

Because `VPRN-999` already routes the aggregate `/24` pool `198.51.100.0/24` to [fw1](node:fw1) and advertises it to [isp1](node:isp1), both Customer A (`198.51.100.10`) and Customer B (`198.51.100.20`) share the Managed Internet Gateway cleanly with zero extra `VPRN-999` routes.

---

### Addressing, VPRN, firewall & NAT cheat sheet

| Component | Service / Interface | `sr1a` (Primary) | `sr1b` (Redundant) | Peer (`fw1` / `isp1`) | Status |
|---|---|---|---|---|---|
| **Cust-A Inside FW** | `VPRN-100` · `to-fw-custA` (`c5/1:1000`) | `10.10.250.1/30` | `10.10.250.5/30` | `fw1` `eth1.1000` (`.2`) / `eth2.1000` (`.6`) | Pre-configured (Ref) |
| **Cust-A SNAT & Default** | `0.0.0.0/0` + `cpe-check` (`1s`/`drop-count 2`) | via `10.10.250.2` | via `10.10.250.6` | SNAT `10.10.0.0/16 -> 198.51.100.10` | Pre-configured (Ref) |
| **Cust-B Inside FW** | `VPRN-200` · `to-fw-custB` (`c5/1:2000`) | `10.20.250.1/30` | `10.20.250.5/30` | `fw1` `eth1.2000` (`.2`) / `eth2.2000` (`.6`) | **You build** |
| **Cust-B SNAT & Default** | `0.0.0.0/0` + `cpe-check` (`1s`/`drop-count 2`) | via `10.20.250.2` | via `10.20.250.6` | SNAT `10.20.0.0/16 -> 198.51.100.20` | **You build** |
| **FW Outside Link** | `VPRN-999` · `to-fw-outside` (`c6/1`) | `198.51.100.1/30` | `198.51.100.5/30` | `fw1` `eth3` (`.2`) / `eth4` (`.6`); return `198.51.100.0/24` | Pre-configured (Ref) |
| **Upstream ISP eBGP** | `VPRN-999` · `to-isp1` (`c7/1`, `AS 65501`) | `192.0.2.1/30` | `192.0.2.5/30` | `isp1` `eth1` (`.2`) / `eth2` (`.6`); `1.1.1.1`, `8.8.8.8`, `198.18.10.0/24` | Pre-configured (Ref) |

## 3. Inspect the live Managed Internet Gateway (VPRN-999) & Customer A reference

Before attaching Customer B, inspect how `VPRN-999`, `isp1`, `fw1`, and Customer A's `VPRN-100` operate together as your live blueprint.

---

### 1. Verify isp1 eBGP & public NAT pool

Check [isp1](node:isp1) (`AS 65501`) to confirm eBGP is Established to both [sr1a](node:sr1a) (`192.0.2.1`) and [sr1b](node:sr1b) (`192.0.2.5`), and that both headend PEs advertise the aggregate NAT pool `198.51.100.0/24`:

```sh exec=isp1
vtysh -c "show ip bgp summary" -c "show ip bgp 198.51.100.0/24"
```

> **Expected:** Both neighbors (`192.0.2.1` and `192.0.2.5`) are Established and `198.51.100.0/24` shows two ECMP paths.

---

### 2. Inspect VPRN-999 & Base router isolation on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and verify why terminating eBGP in dedicated `VPRN-999` protects the network: `VPRN-999` holds all upstream Internet routes, while `router "Base"` (the MPLS underlay/core) carries zero Internet routes and `VPRN-999` carries zero private RFC1918 customer routes:

```text
show router 999 bgp summary family ipv4
show router 999 route-table
show router route-table 1.1.1.1/32
show router 999 route-table 10.10.0.0/16 longer
```

> **Expected:** `VPRN-999` holds `0.0.0.0/0`, `1.1.1.1/32`, `8.8.8.8/32`, `198.18.10.0/24`, and static `198.51.100.0/24 -> 198.51.100.2`. Both `Base` lookup for `1.1.1.1/32` and `VPRN-999` lookup for `10.10.0.0/16 longer` report `No. of Routes: 0`.

---

### 3. Inspect Customer A's working blueprint in VPRN-100

Still on [sr1a](node:sr1a), inspect Customer A's `to-fw-custA` SAP (`1/1/c5/1:1000`), conditional default route (`0.0.0.0/0`), and active ICMP `cpe-check` probe:

```text
show service id 100 sap
show router 100 route-table 0.0.0.0/0
show router 100 static-route 0.0.0.0/0 detail
```

> **Expected:** SAP `1/1/c5/1:1000` is `Up/Up`, `0.0.0.0/0` resolves to `10.10.250.2`, and `cpe-check` reports the target `10.10.250.2` reachable (`interval 1`, `drop-count 2`).

---

### 4. Verify Customer A Internet & fw1 stateful SNAT

Ping public Internet targets from [ce-a1](node:ce-a1) (`10.10.11.1`):

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 8.8.8.8 && ping -c 3 -W 2 -I 10.10.11.1 1.1.1.1
```

Inspect [fw1](node:fw1)'s `nftables` policy and active `conntrack` SNAT entries:

```sh exec=fw1
nft list ruleset
```

```sh exec=fw1
conntrack -L 2>/dev/null | head -n 15
```

> **Expected:** Customer A pings succeed with `0% packet loss`, `nft list ruleset` shows lateral drop rules plus per-tenant SNAT (`.10` / `.20`), and `conntrack` shows Customer A translated to `198.51.100.10`.

## 4. Confirm Customer B baseline (internal VPRN works, no Internet yet)

Customer B already has full internal EVPN-IRB and `VPRN-200` site-to-site routing, but lacks firewall attachment and a `0.0.0.0/0` Internet default route.

---

### 1. Confirm Customer B internal VPRN-200 routing works

Ping from [ce-b1](node:ce-b1) (`10.20.11.1`) to [custB-colo](node:custB-colo) (`10.20.10.1`) and [ce-b2](node:ce-b2) (`10.20.12.1`):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 10.20.10.1 && ping -c 3 -W 2 -I 10.20.11.1 10.20.12.1
```

> **Expected:** Both internal loopback pings succeed with `0% packet loss`.

---

### 2. Confirm Customer B has no Internet breakout yet

Try reaching `8.8.8.8` from [ce-b1](node:ce-b1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 8.8.8.8 || echo "No Internet route yet (expected in baseline)"
```

> **Expected:** `100% packet loss` because `VPRN-200` has no firewall sub-interface or `0.0.0.0/0` route yet.

---

### 3. Inspect VPRN-200 on sr1a and ixr-b1

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and confirm `VPRN-200` has no `1/1/c5/1:2000` SAP and no default route:

```text
show service id 200 sap
show router 200 route-table 0.0.0.0/0
```

Then SSH into [ixr-b1](node:ixr-b1) (`admin` / `admin`) and confirm remote `VPRN-200` also has no `0.0.0.0/0` route yet:

```text
show router 200 route-table 0.0.0.0/0
```

> **Expected:** `show service id 200 sap` shows no `1/1/c5/1:2000` entry, and both routers return `No. of Routes: 0` for `0.0.0.0/0`.

---

### 4. Optional: run baseline check from host

From a host terminal at the repository root, you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab07-internet-gw-fw/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A and `VPRN-999` are live while Customer B is clean and ready to configure.

## 5. Attach Customer B (VPRN-200) to fw1 on primary headend sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin`). Physical trunk port `1/1/c5/1` (`to-fw1:eth1`, `mode access`, `encap-type dot1q`) is already up, and [fw1](node:fw1) already has `eth1.2000` (`10.20.250.2/30`) ready.

You will configure two pieces inside `VPRN-200`:

1. **Inside firewall sub-interface `to-fw-custB`**: `10.20.250.1/30` bound to `sap 1/1/c5/1:2000` (VLAN `2000`).

2. **Conditional default route `0.0.0.0/0 -> 10.20.250.2`**: Protected by ICMP `cpe-check 10.20.250.2` (`interval 1`, `drop-count 2`). Without `cpe-check`, a static `0.0.0.0/0` route stays active as long as local port `1/1/c5/1` is up—even if [fw1](node:fw1) behind it is unreachable. With `cpe-check`, SR OS continuously pings `10.20.250.2` every second and automatically withdraws `0.0.0.0/0` from `VPRN-200` (and MP-BGP `vpn-ipv4`) after 2 failed probes, shifting traffic cleanly to [sr1b](node:sr1b).

---

### 1. Apply configuration on sr1a

Paste the following configuration block into [sr1a](node:sr1a):

```text
configure private
service vprn "VPRN-200" interface "to-fw-custB" admin-state enable
service vprn "VPRN-200" interface "to-fw-custB" ipv4 primary address 10.20.250.1 prefix-length 30
service vprn "VPRN-200" interface "to-fw-custB" sap 1/1/c5/1:2000 admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" cpe-check 10.20.250.2 interval 1
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.2" cpe-check 10.20.250.2 drop-count 2
commit
exit all
```

---

### 2. Verify on sr1a and ixr-b1

Check the new firewall SAP, active default route, and `cpe-check` status on [sr1a](node:sr1a):

```text
show service id 200 sap
show router 200 route-table 0.0.0.0/0
show router 200 static-route 0.0.0.0/0 detail
```

Then check [ixr-b1](node:ixr-b1) to confirm remote Access PEs automatically received `0.0.0.0/0` over MP-BGP `vpn-ipv4` and SR-ISIS:

```text
show router 200 route-table 0.0.0.0/0
```

> **Expected:** On `sr1a`, `1/1/c5/1:2000` is `Up/Up` and `0.0.0.0/0` points to `10.20.250.2` with `cpe-check` up. On `ixr-b1`, `0.0.0.0/0` resolves to `10.255.0.11` (`sr1a`) over `SR-ISIS`.

## 6. Attach Customer B (VPRN-200) to fw1 on redundant headend sr1b

Now mirror the Customer B firewall attachment on redundant headend [sr1b](node:sr1b) (`admin` / `admin`) using its dedicated inside point-to-point subnet (`10.20.250.5/30` <-> `fw1:eth2.2000` `10.20.250.6/30`). This provides active-redundant Internet breakout and automatic failover if [sr1a](node:sr1a) or its firewall link goes down.

---

### 1. Apply configuration on sr1b

Paste the following configuration block into [sr1b](node:sr1b):

```text
configure private
service vprn "VPRN-200" interface "to-fw-custB" admin-state enable
service vprn "VPRN-200" interface "to-fw-custB" ipv4 primary address 10.20.250.5 prefix-length 30
service vprn "VPRN-200" interface "to-fw-custB" sap 1/1/c5/1:2000 admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" admin-state enable
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" cpe-check 10.20.250.6 interval 1
service vprn "VPRN-200" static-routes route 0.0.0.0/0 route-type unicast next-hop "10.20.250.6" cpe-check 10.20.250.6 drop-count 2
commit
exit all
```

---

### 2. Verify on sr1b and ixr-b2

Verify the firewall SAP, active `0.0.0.0/0` route, and `cpe-check` probe on [sr1b](node:sr1b):

```text
show service id 200 sap
show router 200 route-table 0.0.0.0/0
show router 200 static-route 0.0.0.0/0 detail
```

Then check [ixr-b2](node:ixr-b2) to confirm `VPRN-200` resolves `0.0.0.0/0` over SR-ISIS:

```text
show router 200 route-table 0.0.0.0/0
```

> **Expected:** On `sr1b`, `1/1/c5/1:2000` is `Up/Up` and `0.0.0.0/0` points to `10.20.250.6` with `cpe-check` up. On `ixr-b2`, `0.0.0.0/0` resolves over `SR-ISIS` to the headend pair (`10.255.0.12` / `10.255.0.11`).

## 7. Verify Customer B Internet, stateful SNAT & strict multi-tenant isolation

Validate end-to-end Internet connectivity from every Customer B router, confirm stateful SNAT translation on [fw1](node:fw1), and prove strict multi-tenant and core routing isolation.

---

### 1. Ping public Internet targets from all Customer B routers

Test `8.8.8.8`, `1.1.1.1`, and `198.18.10.1` from [ce-b1](node:ce-b1), [ce-b2](node:ce-b2), and [custB-colo](node:custB-colo):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 8.8.8.8 && ping -c 3 -W 2 -I 10.20.11.1 1.1.1.1 && ping -c 3 -W 2 -I 10.20.11.1 198.18.10.1
```

```sh exec=ce-b2
ping -c 3 -W 2 -I 10.20.12.1 8.8.8.8 && ping -c 3 -W 2 -I 10.20.12.1 1.1.1.1
```

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 8.8.8.8 && ping -c 3 -W 2 -I 10.20.10.1 1.1.1.1
```

> **Expected:** All pings from all three Customer B sites succeed with `0% packet loss`.

---

### 2. Inspect Customer B stateful SNAT & conntrack on fw1

Inspect live `conntrack` translations (`10.20.* -> 198.51.100.20`) and `nftables` hit counters on [fw1](node:fw1):

```sh exec=fw1
conntrack -L 2>/dev/null | grep 198.51.100.20 | head -n 10
```

```sh exec=fw1
nft list ruleset
```

> **Expected:** `conntrack` shows Customer B flows translated to `198.51.100.20`, and `nftables` shows incrementing packet/byte counters on the Customer B forward and `snat to 198.51.100.20` rules.

---

### 3. Confirm strict multi-tenant & VPRN-999 isolation

Verify Customer B cannot reach Customer A across `VPRN-200`/`VPRN-100` or laterally through [fw1](node:fw1):

```sh exec=ce-b1
ping -c 2 -W 1 -I 10.20.11.1 10.10.11.1 || echo "Blocked as expected"
```

```sh exec=custB-colo
ping -c 2 -W 1 -I 10.20.10.1 10.10.10.1 || echo "Blocked as expected"
```

On [sr1a](node:sr1a), confirm `VPRN-999` contains zero private Customer B routes and `router "Base"` still contains zero Internet routes:

```text
show router 999 route-table 10.20.0.0/16 longer
show router route-table 8.8.8.8/32
```

> **Expected:** Lateral pings fail (`100% packet loss`), and both SR OS route-table queries return `No. of Routes: 0`.

---

### 4. Run the automated verification suite from host

From a host terminal at the repository root, run the custom verification script included with this lab for the full completion check:

```sh
./labs/lab07-internet-gw-fw/scripts/verify.sh
```

> **Expected:** All verification checks pass. Complete reference configs for [sr1a](node:sr1a) and [sr1b](node:sr1b) are saved in `solutions/`.

## 8. Test cpe-check health monitoring & active PE failover (sr1a -> sr1b)

Simulate a headend firewall link failure on [sr1a](node:sr1a) to watch SR OS `cpe-check` (`1s` / `drop-count 2`), MP-BGP withdrawal, and [fw1](node:fw1)'s next-hop monitor seamlessly shift all Internet traffic onto [sr1b](node:sr1b).

---

### 1. Shut sr1a firewall links (1/1/c5/1 & 1/1/c6/1)

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and administratively disable both its firewall inside trunk (`1/1/c5/1`) and outside link (`1/1/c6/1`):

```text
configure private
port 1/1/c5/1 admin-state disable
port 1/1/c6/1 admin-state disable
commit
exit all
```

> **Expected:** Within ~3–10 seconds, `cpe-check` withdraws `0.0.0.0/0` in `VPRN-100`/`VPRN-200` on `sr1a`, `fw1` flips its default route to `eth4`, and `sr1a` withdraws `198.51.100.0/24` from `isp1` (wait ~5–10 seconds for eBGP withdrawal before checking `isp1`).

---

### 2. Verify automatic withdrawal & zero-loss failover via sr1b

Wait ~5–10 seconds for eBGP withdrawal, then check [isp1](node:isp1) to confirm `198.51.100.0/24` is now advertised exclusively by [sr1b](node:sr1b) (`192.0.2.5`) (a benign `Can't open configuration file /etc/frr/vtysh.conf` warning line from `vtysh` can be ignored), and confirm [fw1](node:fw1)'s default route flipped to `eth4` (`198.51.100.5`):

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

```sh exec=fw1
ip route show default
```

Verify both Customer B and Customer A stay at `0% packet loss` to `8.8.8.8`:

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 8.8.8.8
```

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 8.8.8.8
```

> **Expected:** `isp1` routes `198.51.100.0/24` only via `192.0.2.5` (`sr1b`), `fw1` routes default via `eth4`, and all customer pings stay at `0% packet loss`.

---

### 3. Restore sr1a firewall links & confirm recovery

Re-enable `1/1/c5/1` and `1/1/c6/1` on [sr1a](node:sr1a):

```text
configure private
port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable
commit
exit all
```

Confirm dual-path ECMP restored on [isp1](node:isp1):

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

> **Expected:** `198.51.100.0/24` is once again learned from both `192.0.2.1` (`sr1a`) and `192.0.2.5` (`sr1b`).

---

### 4. Run the automated failover verification suite from host

From a host terminal at the repository root, run the custom verification script included with this lab for the automated failover and recovery check:

```sh
./labs/lab07-internet-gw-fw/scripts/verify.sh --failover
```

> **Expected:** All checks pass, including live `fw1:eth4` `tcpdump` proof of Customer B SNATed failover traffic (`198.51.100.20 -> 8.8.8.8`) via `sr1b` and automatic dual-path restoration.
>
> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View, or run `containerlab destroy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --cleanup`.
