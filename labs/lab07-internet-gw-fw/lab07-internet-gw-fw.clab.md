---
title: "Lab 7 — Managed Internet Gateway & Stateful Firewall (VPRN-999)"
duration: 45m
---

In Lab 6, Customer A (`VPRN-100`) and Customer B (`VPRN-200`) could route privately between their own sites, but neither had Internet access yet. In this final lab, we add redundant Internet access safely using two new building blocks: a **shared firewall ([fw1](node:fw1))** that hides private customer IPs behind public IPs (NAT) and keeps customers isolated, and a **separate Internet VRF (`VPRN-999`)** connected to the upstream ISP ([isp1](node:isp1)). **Customer A** already has working Internet access as a live example — your job is to connect **Customer B** to the firewall on [sr1a](node:sr1a) and [sr1b](node:sr1b) and test automatic failover.

> **Launching & stopping this lab:** Click **▶ Play (Deploy)** in the VS Code Containerlab Topology View toolbar (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --reconfigure` from the repository root (`fw1` pulls `ghcr.io/nicolaka/netshoot:v0.17` automatically — zero custom Docker builds). When finished, click **■ Stop / Destroy (with cleanup)** or run `containerlab destroy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click any Nokia SR OS router ([sr1a](node:sr1a), [sr1b](node:sr1b), [ixr-a1](node:ixr-a1), [ixr-a2](node:ixr-a2), [ixr-b1](node:ixr-b1), [ixr-b2](node:ixr-b2)) on the canvas and choose **SSH** (`admin` / `admin`), or right-click SR Linux ([agg1](node:agg1)) and choose **SSH** (`admin` / `NokiaSrl1!`). Blocks targeting the Linux/FRR nodes ([isp1](node:isp1), [fw1](node:fw1), [custA-colo](node:custA-colo), [custB-colo](node:custB-colo), [ce-a1](node:ce-a1), [ce-b1](node:ce-b1), [ce-b2](node:ce-b2)) can be run directly from this guide (or from a host terminal via `docker exec -it clab-lab07-internet-gw-fw-<node> bash`; type `hostname` anytime to check which container you are in, and `exit` to return to your host).

---

## 1. Lab scope & overview

**In this lab, we will:**

- **Explore the live setup**: See how the Internet VRF (`VPRN-999`), the ISP ([isp1](node:isp1)), the firewall ([fw1](node:fw1)), and Customer A's working Internet path fit together. *(Steps 2–4)*
- **Connect Customer B to the firewall**: Add one firewall interface and one health-checked default route (`0.0.0.0/0`) inside `VPRN-200` on [sr1a](node:sr1a) and [sr1b](node:sr1b). *(Steps 5–6)*
- **Verify Internet access & customer isolation**: Confirm Customer B reaches `8.8.8.8` through the firewall's NAT while Customer A and Customer B still cannot reach each other. *(Step 7)*
- **Test automatic failover**: Shut [sr1a](node:sr1a)'s firewall links, watch traffic shift automatically to [sr1b](node:sr1b), then restore and run automated verification. *(Step 8)*

### How it works (3 simple ideas)

- **1. A separate Internet VRF (`VPRN-999`) protects the core**: Instead of mixing public Internet routes into `router "Base"` (your internal MPLS network), the ISP connection ([isp1](node:isp1)) lives in its own isolated VRF called **`VPRN-999`**. That keeps **0 Internet routes** in `router "Base"` and **0 private customer routes** in `VPRN-999`.
- **2. Traffic detours ("hairpins") through one shared firewall ([fw1](node:fw1))**: Customer VRFs never connect straight to the Internet VRF. Instead, Internet traffic leaves [sr1a](node:sr1a)/[sr1b](node:sr1b) into **[fw1](node:fw1)** — which blocks customers from talking to each other and translates private IPs (`10.20.x.x`) to a public IP (Source NAT) — and loops right back into `VPRN-999` toward the ISP. Return traffic follows the reverse path so [fw1](node:fw1) translates it back to the right customer site.
- **3. Health checks (`cpe-check`) automate failover**: A normal static `0.0.0.0/0` default route stays active even if the firewall behind it stops responding. Turning on **`cpe-check`** makes [sr1a](node:sr1a) and [sr1b](node:sr1b) ping [fw1](node:fw1) every second — if [fw1](node:fw1) stops answering, that router drops `0.0.0.0/0` automatically so remote sites instantly switch to the surviving headend.
- **How Labs 4–6 connect here (Distributed Edge IRB upgrade)**: In Lab 6, `VPRN-200` and Anycast IRB lived only on `sr1a`/`sr1b` while the IXRs stayed L2-only. Lab 7 pre-extends `VPRN-100`/`VPRN-200` and Anycast IRB (`10.20.0.1`) onto [ixr-b1](node:ixr-b1)/[ixr-b2](node:ixr-b2) so remote sites handle Layer 3 routing locally at the branch PE. As soon as you add a healthy `0.0.0.0/0` route on [sr1a](node:sr1a)/[sr1b](node:sr1b), BGP automatically advertises it to `ixr-b1`/`ixr-b2`, which send Internet traffic to the healthy headend over SR-ISIS MPLS tunnels (Node-SID `16011` for `sr1a`, `16012` for `sr1b`).

---

### What is pre-configured vs. what you will build

- **Already built for you**: The entire provider network, the ISP ([isp1](node:isp1)), the firewall ([fw1](node:fw1)), the Internet VRF (`VPRN-999`), Customer A's working Internet access (`VPRN-100`), and Customer B's private site-to-site routing (`VPRN-200`).

- **What you will build**: Just two small pieces inside `VPRN-200` on [sr1a](node:sr1a) and [sr1b](node:sr1b) — one interface to [fw1](node:fw1) and one health-checked `0.0.0.0/0` default route — then verify Internet access, customer isolation, and automatic failover.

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

> **Three terminal types in this lab:** (1) **Host terminal** = your workstation at the repository root (runs `containerlab` and `verify.sh`), (2) **Container Shell** = lightweight Linux containers (`isp1`, `fw1`, `ce-*`, `cust*-colo` — use Linux commands like `ping`, `nft`, `conntrack`, `ip`), and (3) **SR OS SSH** = Nokia routers (`sr1a`, `sr1b`, `ixr-*` — prompt looks like `A:admin@sr1a#`).

---

### 1. Verify isp1 eBGP & public NAT pool

Both `sr1a` and `sr1b` run eBGP inside `VPRN-999` toward [isp1](node:isp1) (`AS 65501`) with strict policies: `import-isp-routes` admits only upstream Internet prefixes, while `export-nat-pool` advertises only the `198.51.100.0/24` NAT pool (protected by `cpe-check` to `fw1`). Check [isp1](node:isp1) using `vtysh -c` (runs FRR router commands from Linux without entering interactive mode; ignore any benign `Can't open configuration file /etc/frr/vtysh.conf` line) to confirm eBGP is Established to both [sr1a](node:sr1a) (`192.0.2.1`) and [sr1b](node:sr1b) (`192.0.2.5`), and that both headend PEs advertise `198.51.100.0/24`:

```sh exec=isp1
vtysh -c "show ip bgp summary" -c "show ip bgp 198.51.100.0/24"
```

> **Expected:** Both neighbors (`192.0.2.1` and `192.0.2.5`) are Established and `198.51.100.0/24` shows two active paths (one from `sr1a`, one from `sr1b`).

---

### 2. Inspect VPRN-999 & Base router isolation on sr1a

SSH into [sr1a](node:sr1a) (`admin` / `admin`) and verify why terminating eBGP in dedicated `VPRN-999` protects the network: `VPRN-999` holds all upstream Internet routes, while `router "Base"` carries zero Internet routes and `VPRN-999` carries zero private RFC1918 customer routes.

**Why we run `environment more false` first:** By default, SR OS pauses long outputs with `Press any key to continue` (pagination), which breaks multi-line pastes. Running `environment more false` turns paging off for this SSH session only.

*(SR OS CLI tip: In `show` commands, you pass the numeric VPRN service ID — `show router 999 ...` queries `VPRN-999`, `show router 100 ...` queries `VPRN-100`, while `show router route-table` with no number queries `router "Base"`. Optional: run `admin show configuration /configure service vprn "VPRN-999"` and `admin show configuration /configure policy-options` to inspect the `import-isp-routes` / `export-nat-pool` eBGP policies and `VPRN-999`'s `cpe-check` on `198.51.100.0/24`.)*

```text
environment more false
show router 999 bgp summary family ipv4
show router 999 route-table
show router route-table 1.1.1.1/32
show router 999 route-table 10.10.0.0/16 longer
```

> **Expected:** `VPRN-999` holds `0.0.0.0/0`, `1.1.1.1/32`, `8.8.8.8/32`, `198.18.10.0/24`, and static `198.51.100.0/24 -> 198.51.100.2`. Both `Base` lookup for `1.1.1.1/32` and `VPRN-999` lookup for `10.10.0.0/16 longer` report `No. of Routes: 0`.

---

### 3. Inspect Customer A's working blueprint in VPRN-100

Still on [sr1a](node:sr1a), inspect Customer A's `to-fw-custA` SAP (`1/1/c5/1:1000`), conditional default route (`0.0.0.0/0`), and active ICMP `cpe-check` probe *(optional: run `admin show configuration /configure service vprn "VPRN-100"` to preview Customer A's live config — `admin show configuration` by itself displays the full configuration, while adding `/configure service vprn "VPRN-100"` scopes the output to just that section of the tree)*:

```text
show service id 100 sap
show router 100 route-table 0.0.0.0/0
show router 100 static-route 0.0.0.0/0 detail
```

> **Expected:** SAP `1/1/c5/1:1000` is `Up/Up`, `0.0.0.0/0` resolves to `10.10.250.2`, and `cpe-check` reports `10.10.250.2` reachable (`interval 1`, `drop-count 2`).

---

### 4. Verify Customer A Internet & fw1 stateful SNAT

Ping public Internet targets from [ce-a1](node:ce-a1)'s loopback (`10.10.11.1`) *(Linux `ping` flags: `-c 3` = 3 packets, `-W 2` = 2s timeout, `-I 10.10.11.1` = source from the loopback IP instead of `eth1`)*:

```sh exec=ce-a1
ping -c 3 -W 2 -I 10.10.11.1 8.8.8.8 && ping -c 3 -W 2 -I 10.10.11.1 1.1.1.1
```

Inspect [fw1](node:fw1)'s Linux firewall rules (`nft list ruleset` shows `table inet filter` with default `policy drop`, lateral drop rules between VLANs `1000` and `2000`, and `table ip nat` with per-customer SNAT rules + packet counters) and active connection-tracking entries (`conntrack -L` lists live kernel NAT flows; `2>/dev/null` hides a harmless stderr count line; `| grep 198.51.100.10` filters out the 1-second health-check probes to show Customer A's SNAT rows):

```sh exec=fw1
nft list ruleset
```

```sh exec=fw1
conntrack -L 2>/dev/null | grep 198.51.100.10 | head -n 10
```

> **Expected:** Customer A pings succeed with `0% packet loss`, `nft list ruleset` shows lateral drop rules plus per-tenant SNAT (`.10` / `.20`), and `conntrack` shows Customer A (`src=10.10.11.1`) translated on the return half to `dst=198.51.100.10` *(Linux expires idle ICMP `conntrack` entries quickly — re-run a ping on `ce-a1` if empty)*.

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

From a **host** terminal at the repository root (not inside a container shell), you can verify the clean baseline starting state before making changes with the custom verification script included with this lab (not a built-in Containerlab or SR OS command):

```sh
./labs/lab07-internet-gw-fw/scripts/verify.sh --baseline
```

> **Expected:** All baseline checks pass, confirming Customer A and `VPRN-999` are live while Customer B is clean and ready to configure.

## 5. Attach Customer B (VPRN-200) to fw1 on primary headend sr1a

Open an SSH session to [sr1a](node:sr1a) (`admin` / `admin` — confirm your prompt says `A:admin@sr1a#`). Physical trunk port `1/1/c5/1` (`to-fw1:eth1`, `mode access`, `encap-type dot1q`) is already up, and [fw1](node:fw1) already has `eth1.2000` (`10.20.250.2/30`) ready.

You will configure two pieces inside `VPRN-200` *(optional: run `admin show configuration /configure service vprn "VPRN-100"` first to compare with Customer A's working config)*:

1. **Inside firewall sub-interface `to-fw-custB`**: `10.20.250.1/30` bound to `sap 1/1/c5/1:2000` (VLAN `2000`).
2. **Conditional default route `0.0.0.0/0 -> 10.20.250.2`**: Routes Internet traffic to `next-hop "10.20.250.2"` and attaches ICMP `cpe-check 10.20.250.2` (`interval 1` = ping every 1s, `drop-count 2` = fail after 2 missed replies; `10.20.250.2` appears twice because SR OS separates the forwarding next-hop from the probe target). Two SR OS behaviors work together here: (1) **no `redistribute static` needed** — configuring `vrf-target` on a VPRN automatically exports all *active* connected and static routes into MP-BGP `vpn-ipv4` (unlike eBGP to `isp1` in `VPRN-999`, which requires an explicit export policy); and (2) **`cpe-check` prevents silent blackholes** — after 2 missed replies, SR OS marks the static route inactive and immediately withdraws `0.0.0.0/0` from MP-BGP `vpn-ipv4`, shifting traffic cleanly to [sr1b](node:sr1b).

---

### 1. Apply configuration on sr1a

Confirm your prompt says `A:admin@sr1a#`, then paste the configuration block into [sr1a](node:sr1a):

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

Check the new firewall SAP, active default route, and `cpe-check` status on [sr1a](node:sr1a) *(SR OS note: we configured `vprn "VPRN-200"` by name, while `show` commands take its numeric service ID `200`)*:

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

Now mirror the Customer B firewall attachment on redundant headend [sr1b](node:sr1b) (`admin` / `admin` — confirm prompt `A:admin@sr1b#`) using its dedicated inside point-to-point subnet (`10.20.250.5/30` <-> `fw1:eth2.2000` `10.20.250.6/30`). Only those IP addresses change from `sr1a` — `to-fw-custB`, `sap 1/1/c5/1:2000`, and the `cpe-check` timers stay identical.

---

### 1. Apply configuration on sr1b

Confirm your prompt says `A:admin@sr1b#`, then paste the configuration block into [sr1b](node:sr1b):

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

Verify the firewall SAP, active `0.0.0.0/0` route, and `cpe-check` probe on [sr1b](node:sr1b) *(we include `environment more false` first because this is your first inspection block on `sr1b`, preventing `Press any key to continue` from pausing the multi-line output)*:

```text
environment more false
show service id 200 sap
show router 200 route-table 0.0.0.0/0
show router 200 static-route 0.0.0.0/0 detail
```

Then check [ixr-b2](node:ixr-b2) to confirm `VPRN-200` resolves `0.0.0.0/0` over SR-ISIS:

```text
show router 200 route-table 0.0.0.0/0
```

> **Expected:** On `sr1b`, `1/1/c5/1:2000` is `Up/Up` and `0.0.0.0/0` points to `10.20.250.6` with `cpe-check` up. On `ixr-b2`, `0.0.0.0/0` resolves over `SR-ISIS` to the headend pair (`10.255.0.12` / `10.255.0.11`).
>
> **Made a mistake or pasted on the wrong router? Quick fixes:** Before `commit`, run `discard` to wipe uncommitted edits. After `commit`, run `rollback 1` followed by `commit`. If `cpe-check` stays `Down` or `0.0.0.0/0` is missing, verify VLAN `2000` (`sap 1/1/c5/1:2000`, not `:1000`), confirm the `/30` + `cpe-check` IPs (`10.20.250.1/30 -> .2` on `sr1a`; `10.20.250.5/30 -> .6` on `sr1b`), and make sure `admin-state enable` is set on the interface, SAP, and static route next-hop.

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

**How to read a `conntrack` SNAT line (plain English):**
- **Left half** (`src=10.20.11.1 dst=8.8.8.8`): The **original outbound packet** as it entered `fw1` from Customer B's private IP.
- **Right half** (`src=8.8.8.8 dst=198.51.100.20`): The **expected reply** returning from `isp1` addressed to Customer B's public NAT IP (`198.51.100.20`) — proving SNAT happened! (On TCP/UDP flows you will also see `[ASSURED]`, meaning two-way traffic succeeded; for ICMP pings, matching `type=8` echo request + `type=0` echo reply with the same `id=` proves two-way stateful tracking.)

> **Expected:** `conntrack` shows Customer B flows translated to `198.51.100.20` *(re-run a quick ping on `ce-b1` if idle ICMP entries expired)*, and `nftables` shows incrementing packet/byte counters on the Customer B forward and `snat to 198.51.100.20` rules.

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

> **Expected:** Lateral pings fail (`100% packet loss`), and both SR OS route-table queries return `No. of Routes: 0`. *(We'll run the full automated verification + failover test in one pass at the end of Step 8.)*

## 8. Test cpe-check health monitoring & active PE failover (sr1a -> sr1b)

Capture a healthy "before" snapshot, then shut [sr1a](node:sr1a)'s firewall links to watch SR OS `cpe-check` (`1s` / `drop-count 2`), MP-BGP withdrawal, and [fw1](node:fw1)'s next-hop monitor automatically shift all Internet traffic onto [sr1b](node:sr1b) with `0%` loss.

| Phase | What happens | What you'll see in CLI | Traffic path & result |
| --- | --- | --- | --- |
| **1. Before — Healthy** | Both `sr1a` and `sr1b` firewall paths are up | `sr1a`: `0.0.0.0/0` Active via `10.20.250.2` (`cpe-check: Up`)<br>`fw1`: default via `eth3` (`198.51.100.1`)<br>`isp1`: `198.51.100.0/24` via BOTH `192.0.2.1` & `192.0.2.5` | Primary path through `sr1a` <-> `fw1` (`0%` loss, SNAT `198.51.100.20`). |
| **2. During — `sr1a` FW links shut** | Task 8.2 shuts `sr1a 1/1/c5/1` & `1/1/c6/1`; Task 8.3 waits ~10–15s and tests | `sr1a`: local `10.20.250.2` withdrawn -> shifts to `sr1b` (`10.255.0.12`)<br>`fw1`: default flipped to `eth4` (`198.51.100.5`)<br>`isp1`: `198.51.100.0/24` ONLY via `192.0.2.5` (`sr1b`) | Remote PEs shift over SR-ISIS to `sr1b` <-> `fw1` (`0%` loss to `8.8.8.8` & `1.1.1.1`). |
| **3. After — Restored** | Task 8.4 re-enables `sr1a 1/1/c5/1` & `1/1/c6/1` | `sr1a`: `cpe-check: Up` (`10.20.250.2`)<br>`fw1`: default back to `eth3`<br>`isp1`: BOTH `192.0.2.1` & `192.0.2.5` restored | Dual-headend redundancy fully restored. |

---

### 1. Capture healthy "before" snapshot

Before triggering the outage, capture the healthy primary state on [sr1a](node:sr1a), [fw1](node:fw1), and [isp1](node:isp1) *(we include `environment more false` on `sr1a` in case this is a fresh SSH session)*:

```text
environment more false
show router 200 static-route 0.0.0.0/0 detail
```

```sh exec=fw1
ip route show default
conntrack -L 2>/dev/null | grep 198.51.100.20 | head -n 5
```

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

> **Expected:** `sr1a` shows `0.0.0.0/0` Active via `10.20.250.2` (`CPE-check : enabled`, `State : Up`), `fw1` shows default via `198.51.100.1 dev eth3 metric 100` (plus backup `eth4 metric 200`; if `conntrack` is empty after a pause, send a quick `ping -c 1 -I 10.20.11.1 8.8.8.8` from `ce-b1` first), and `isp1` shows `198.51.100.0/24` from both `192.0.2.1` (`sr1a`) and `192.0.2.5` (`sr1b`).

---

### 2. Trigger failure: shut sr1a firewall links (1/1/c5/1 & 1/1/c6/1)

SSH into [sr1a](node:sr1a) (`admin` / `admin` — confirm prompt `A:admin@sr1a#`) and administratively disable both its firewall inside trunk (`1/1/c5/1`) and outside link (`1/1/c6/1`):

```text
configure private
port 1/1/c5/1 admin-state disable
port 1/1/c6/1 admin-state disable
commit
exit all
```

> **Expected:** Within ~3–10 seconds, `cpe-check` withdraws `0.0.0.0/0` via `10.20.250.2` on `sr1a`, `fw1`'s 1-second monitor drops its metric-100 `eth3` default route (falling back to `eth4`), and `sr1a` withdraws `198.51.100.0/24` from `isp1`.
>
> **Why shut both ports (and how `fw1` flips):** Shutting both inside (`1/1/c5/1`) and outside (`1/1/c6/1`) links simulates a full `sr1a`-to-`fw1` failure, triggering `cpe-check` in both tenant VPRNs (withdrawing `0.0.0.0/0`) and in `VPRN-999` (withdrawing `198.51.100.0/24` from `isp1`). Because shutting a virtual router port in Containerlab does not unplug the virtual cable on `fw1`, `fw1` runs a matching 1s / 2-drop ping monitor that removes its preferred routes via `sr1a` so return traffic shifts cleanly to `sr1b`.

---

### 3. Wait ~10–15s, test data plane & inspect live proof during outage

**Wait ~10–15 seconds** after shutting `sr1a`'s firewall ports so `cpe-check` (`1s`/`drop-count 2`), `fw1`'s monitor, and eBGP withdrawal to `isp1` finish cleanly (if `isp1` still lists `192.0.2.1`, wait a few seconds and re-run). Then verify all four sides of failover while `sr1a`'s ports remain down:

On [sr1a](node:sr1a), confirm `0.0.0.0/0` withdrew local `10.20.250.2` and shifted to [sr1b](node:sr1b) (`10.255.0.12` over `SR-ISIS`):

```text
show router 200 route-table 0.0.0.0/0
```

On [isp1](node:isp1) and [fw1](node:fw1), verify upstream return routing and `fw1`'s default gateway flipped to [sr1b](node:sr1b):

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

```sh exec=fw1
ip route show default
```

Verify Customer B reaches both `8.8.8.8` and `1.1.1.1` with `0% packet loss` via [sr1b](node:sr1b):

```sh exec=ce-b1
ping -c 3 -W 2 -I 10.20.11.1 8.8.8.8 && ping -c 3 -W 2 -I 10.20.11.1 1.1.1.1
```

```sh exec=custB-colo
ping -c 3 -W 2 -I 10.20.10.1 8.8.8.8
```

> **Expected:** `sr1a` shifts `0.0.0.0/0` from local `10.20.250.2` to `10.255.0.12 (tunneled:SR-ISIS)` via `sr1b`, `isp1` routes `198.51.100.0/24` only via `192.0.2.5` (`sr1b`), `fw1` routes default via `198.51.100.5 dev eth4`, and all customer pings stay at `0% packet loss`.

---

### 4. Restore sr1a firewall links & confirm recovery

Re-enable `1/1/c5/1` and `1/1/c6/1` on [sr1a](node:sr1a), wait ~10–15 seconds for `cpe-check` and eBGP recovery, then verify `sr1a`, [fw1](node:fw1), and [isp1](node:isp1) returned to healthy dual-path operation:

```text
configure private
port 1/1/c5/1 admin-state enable
port 1/1/c6/1 admin-state enable
commit
exit all
```

**Wait ~10–15 seconds** for `cpe-check` (`interval 1`), `fw1`'s monitor, and eBGP to recover, then verify on [sr1a](node:sr1a), [fw1](node:fw1), and [isp1](node:isp1):

```text
show router 200 static-route 0.0.0.0/0 detail
```

```sh exec=fw1
ip route show default
```

```sh exec=isp1
vtysh -c "show ip bgp 198.51.100.0/24"
```

> **Expected:** `sr1a` restores `0.0.0.0/0` via `10.20.250.2` (`cpe-check: Up`), `fw1` restores its primary `eth3` metric-100 default route, and `isp1` learns `198.51.100.0/24` from both `192.0.2.1` (`sr1a`) and `192.0.2.5` (`sr1b`) again.

---

### 5. Run the automated verification & failover checks

From a **host** terminal at the repository root (not inside a container shell), run the custom verification script included with this lab. Passing `--failover` runs all full completion checks *plus* the automated `cpe-check` failover & recovery test in one pass (omit `--failover` if you want to skip the outage test):

```sh
./labs/lab07-internet-gw-fw/scripts/verify.sh --failover
```

> **Expected:** All checks pass, including live `fw1:eth4` `tcpdump` proof of Customer B SNATed failover traffic (`198.51.100.20 -> 8.8.8.8`) via `sr1b` and automatic dual-path restoration. Reference solution configs for [sr1a](node:sr1a) and [sr1b](node:sr1b) are saved in `solutions/`.
>
> **Cleaning up:** When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View, or run `containerlab destroy -t labs/lab07-internet-gw-fw/lab07-internet-gw-fw.clab.yml --cleanup` from the repository root.
