---
title: "Lab 0 — Introduction to Nokia SR OS (MD-CLI)"
duration: 45m
---

In this lab, we will be getting hands-on with **Nokia SR OS (`26.10.R1` MD-CLI)** using two Nokia 7750 SR-1 PE routers — [sr1](node:sr1) (minimal starter PE you configure) and [sr2](node:sr2) (pre-configured reference PE) — plus a pre-configured dual-homed FRR customer CE ([ce1](node:ce1), AS `65100`), building core SR OS operational habits before starting the VPWS and EVPN labs.

> **Launching & stopping this lab:** Click **▶ Play (Deploy)** on the VS Code Containerlab Topology View toolbar to deploy the topology (see [`../../getting-started.html`](../../getting-started.html)), or run `containerlab deploy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --reconfigure` from the repository root (inspect management IPs with `containerlab inspect -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml`). When finished, click **■ Stop / Destroy (with cleanup)** in the VS Code Containerlab Topology View or run `containerlab destroy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --cleanup`.
>
> **Connecting to nodes:** Right-click [sr1](node:sr1) or [sr2](node:sr2) on the canvas and choose **SSH** (`admin` / `admin`), or connect from a host terminal with `ssh admin@clab-lab00-sros-intro-sr1` / `ssh admin@clab-lab00-sros-intro-sr2`. Open FRR [ce1](node:ce1) with **Shell** or `docker exec -it clab-lab00-sros-intro-ce1 vtysh`.

---

## 1. Lab overview, hardware model & deploy

**In this lab, we will:**

- **Explore SR OS hardware & MD-CLI**: Decode `card / mda / connector / port` addressing on the 7750 SR-1, read the 2-line prompt, and navigate `/configure`, `/state`, and `/show`. *(Steps 1–2)*
- **Practice safe candidate transactions**: Stage edits in `configure private`, inspect `compare /` diffs, test `commit confirmed` with `accept`/`cancel`, and roll back with `rollback 1`. *(Step 3)*
- **Build `router "Base"` connectivity**: Bring up 100G breakout port `1/1/c1/1` with LLDP and migrate `sr1` ↔ `sr2` from static routing to IS-IS Level-2. *(Steps 4–6)*
- **Create your first isolated L3 service (`vprn`)**: Provision `vprn "CUST-A"` on 25G untagged `sap 1/2/c1/1`, migrate from static routing to eBGP with a `policy-statement` to [ce1](node:ce1), and run everyday diagnostics. *(Steps 7–8)*

Nokia 7750 SR-1 ports follow a 4-part hardware address: **`card / mda / connector / channel`** (`1/1/c1/1`, `1/2/c1/1`). Integrated `card 1` (`iom-1:he`) is the forwarding engine hosting **two heterogeneous MDAs**:
- **`mda 1` (`me12-100gb-qsfp28`)**: 12× 100G QSFP28 cages — Link 1 uses `1/1/c1` (`breakout c1-100g`) → `1/1/c1/1` (`router "Base"`).
- **`mda 2` (`me16-25gb-sfp28+2-100gb-qsfp28`)**: 16× 25G SFP28 + 2× 100G QSFP28 cages — Link 2 uses `1/2/c1` (`breakout c1-25g`) → `1/2/c1/1` (`vprn "CUST-A"`).

> **Note on deploy warning:** `containerlab` 0.83.0 prints a harmless `WARN` that `me16-25gb-sfp28+2-100gb-qsfp28` in slot 2 is not listed for `sr-1` — SR-SIM `26.10.R1` boots both MDAs `up/up` cleanly under `iom-1:he`.

### Addressing & service reference

| Node | Role | Mgmt IP | `router "Base"` `system` | Link 1 (`1/1/c1/1`, 100G `Base`) | `CUST-A` Access Link (25G) | `CUST-A` Loopback & AS |
|---|---|---|---|---|---|---|
| [sr1](node:sr1) | **Configure (Hands-on PE)** | `172.20.40.11` | `10.255.0.1/32` | `10.0.12.1/30` | `1/2/c1/1`: `192.168.100.1/30` → `ce1:eth1` | `172.16.100.1/32` · AS `65000` |
| [sr2](node:sr2) | **Reference (Blueprint PE)** | `172.20.40.12` | `10.255.0.2/32` | `10.0.12.2/30` | `1/2/c1/1`: `192.168.100.5/30` → `ce1:eth2` | `172.16.100.2/32` · AS `65000` |
| [ce1](node:ce1) | **Pre-configured (Customer CE)** | `172.20.40.21` | — | — | `eth1`: `.2/30` · `eth2`: `.6/30` | `172.16.100.10/32` · AS `65100` |

### 1. Deploy and verify the baseline state

Wait 15–30 seconds after deploy for SR-SIM to finish booting, then run `./labs/lab00-sros-intro/scripts/verify.sh --baseline` from a host terminal at the repository root. This script is not a built-in Containerlab or SR OS feature — we included it with each lab in this repository to help you confirm the topology booted cleanly into the expected starting state (and check your work as you go):

```sh
./labs/lab00-sros-intro/scripts/verify.sh --baseline
```

> **Expected:** `Passed: 17, Failed: 0` — all three containers and MDAs `1/1` & `1/2` are up, [sr2](node:sr2) ↔ [ce1](node:ce1) live eBGP is Established (`1/1/1`), and [sr1](node:sr1) is in its clean starter state.

---

## 2. First login & navigating MD-CLI

SR OS MD-CLI splits commands across three top-level trees: **`/configure`** (candidate & active configuration), **`/state`** (live YANG operational state), and **`/show`** (human-formatted operator tables). The 2-line prompt always displays your session state and Present Working Context (`pwc`) on line 1, and active CPM slot + user + hostname (`A:admin@sr2#`) on line 2.

### 1. Inspect hardware, filesystem & BOF on sr2

SSH into [sr2](node:sr2) (`admin` / `admin`) and inspect the platform, cards, ports, flash filesystem (`cf3:/`), and Boot Options File (`state bof`):

```text
environment more false
show version
show card
show mda
show port
file list cf3:/
state bof
info
exit all
```

> **Expected:** SR OS `26.10.R1` on `Nokia 7750 SR-1`, `card 1` (`iom-1:he`) + `cpm-1` (`up/active`), `mda 1/1` (`me12-100gb-qsfp28`), `mda 1/2` (`me16-25gb-sfp28+2-100gb-qsfp28`), ports `1/1/c1/1` (`netw`, `100GBASE-LR4*`) and `1/2/c1/1` (`accs`, `25GBASE-SR`), `cf3:\config.cfg` plus `.commit-history/`, and `bof` management IP `172.20.40.12/24`.

> **Tip:** Instead of typing `exit all`, you can use the shorter `/` from any depth to return straight to the root prompt `[/]`.

### 2. Query `/state` and explore `/configure` read-only on sr2

Compare `/state` YANG data against `/configure read-only`, test `info` views, single-quoted pipe filters, progressive `tree` discovery (`tree` → `tree flat` → `tree flat | match`), and `pwc gnmi-path` (plain `pwc` is rarely needed interactively because your prompt already shows your context, while `pwc gnmi-path` prints automation-ready gNMI paths):

```text
state system
info | match 'name|version|up-time'
exit all
configure read-only
router
info
info flat
info full-context
info detail | match 'admin-state' | count
isis 0 interface "to-sr1"
tree
tree flat
tree flat | match 'metric'
pwc
pwc gnmi-path
exit all
```

> **Expected:** `[ro:/configure router "Base"]` prompt, formatted vs. flat/full-context views of [sr2](node:sr2)'s `router "Base"`, `tree flat | match 'metric'` returning the 4 `level ...metric` paths, and `pwc gnmi-path` printing `/configure/router[router-name=Base]/isis[isis-instance=0]/interface[interface-name=to-sr1]`.

---

## 3. Candidate config, commit confirmed & rollback

MD-CLI edits a **candidate datastore** in RAM — nothing affects forwarding until `commit`. Use **`configure private`** (`[pr:/configure]`) to stage edits in your own isolated session; exiting with `/` before committing automatically discards any uncommitted changes.

### 1. Enter config mode & navigate to `system`

SSH into [sr1](node:sr1) (`admin` / `admin`), disable pagination (`environment more false`), enter `configure private` (`[pr:/configure]`), step into `system`, and inspect existing config with `info`:

```text
environment more false
configure private
system
info
```

> **Expected:** Prompt shows `[pr:/configure system]` and `info` displays [sr1](node:sr1)'s current `system` settings (such as `name "sr1"`).

### 2. Set the router location

Set `location "Lab 0 Rack A"` in candidate RAM and inspect with `info`:

```text
location "Lab 0 Rack A"
info
```

> **Expected:** Prompt switches to `*[pr:/configure system]` (dirty flag `*`) and `info` includes `location "Lab 0 Rack A"`.

### 3. Navigate to `login-control` & set the MOTD banner

Step into `login-control`, inspect with `info`, add an ASCII MOTD banner, and confirm with `info`:

```text
login-control
info
motd text "Lab 0 Hands-On Router (sr1) - MD-CLI Ready"
info
```

> **Expected:** Prompt shows `*[pr:/configure system login-control]` and `info` displays `motd text "Lab 0 Hands-On Router (sr1) - MD-CLI Ready"`.

### 4. Review & validate changes before committing

Compare your current level (`compare`) vs. the entire configuration (`compare /`), then run `validate`:

```text
compare
compare /
compare flat /
validate
```

> **Expected:** Bare `compare` shows only `+ motd text ...` because it only checks beneath `login-control`; `compare /` and `compare flat /` show both `+ location "Lab 0 Rack A"` and `+ motd text ...`. `validate` completes with no errors.

### 5. Commit the changes

Activate both staged changes into running config with a commit comment (use `discard` instead to wipe uncommitted RAM edits):

```text
commit comment "Set sr1 MOTD and location"
```

> **Expected:** `commit` succeeds and the leading `*` dirty flag disappears from your prompt (`[pr:/configure system login-control]`).

### 6. Test a risky change with `commit confirmed 1`

Now repeat with a 1-minute auto-rollback safety timer (`commit confirmed 1` — timeout is in **minutes**, default `10`), then accept it:

```text
/configure system location "Lab 0 Rack B"
compare /
commit confirmed 1 comment "Test Rack B location"
commit confirmed accept
```

> **Expected:** `compare /` shows `location` changing from `"Lab 0 Rack A"` to `"Lab 0 Rack B"`; `commit confirmed 1` prints `INFO: CLI #2090: Commit confirmed - automatic rollback in 1 minute`, followed by `INFO: CLI #2092: Commit confirmed - accepted - automatic rollback canceled`. (To test immediate rollback instead, run `commit confirmed cancel`.)

### 7. Inspect commit history, execute `rollback 1`, and save to flash

Run `top` to jump up to `[pr:/configure]` without leaving configuration mode (`rollback` must run from `/configure`, not root `/`), inspect commit history, compare against `rollback-id 1`, roll back the temporary location change, and persist to `cf3:/config.cfg`:

```text
top
show system management-interface commit-history
compare from rollback-id 1 to running
rollback 1
compare /
commit comment "Rolled back Rack B via rollback 1"
exit all
admin save
```

> **Expected:** `Loaded ... from file "cf3:\config.cfg.1"`, `compare /` shows `location` reverting from `"Lab 0 Rack B"` back to `"Lab 0 Rack A"` (keeping the MOTD banner), and `admin save` writes `cf3:\config.cfg`.

---

## 4. Ports, breakouts & `router "Base"` transit link

SR OS creates every new port and interface with **`admin-state disable`** by default, and separates out-of-band management (`router "management"`) from the global data-plane routing table (`router "Base"`).

### 1. Break out `1/1/c1` & configure `router "Base"` on sr1

On [sr1](node:sr1), break out physical cage `1/1/c1` (`breakout c1-100g` = 1× 100G channel, which creates logical port `1/1/c1/1`), configure `1/1/c1/1` in `mode network` with `encap-type null` (untagged Ethernet — no VLAN tags), and bring up reserved loopback `interface "system"` (`10.255.0.1/32` — SR OS's built-in router loopback, used automatically by routing and MPLS protocols) plus transit `interface "to-sr2"` (`10.0.12.1/30`):

```text
configure private
port 1/1/c1 {
    admin-state enable
    description "100G QSFP28 connector to sr2 (Link 1: Base)"
    connector {
        breakout c1-100g
    }
}
port 1/1/c1/1 {
    admin-state enable
    description "to-sr2:1/1/c1/1 (Base network transit)"
    ethernet {
        mode network
        encap-type null
    }
}
router "Base" {
    router-id 10.255.0.1
    interface "system" {
        admin-state enable
        ipv4 {
            primary {
                address 10.255.0.1
                prefix-length 32
            }
        }
    }
    interface "to-sr2" {
        admin-state enable
        description "Base transit link to sr2"
        port 1/1/c1/1
        ipv4 {
            primary {
                address 10.0.12.1
                prefix-length 30
            }
        }
    }
}
commit comment "Step 4: Link 1 breakout and Base interfaces"
exit all
```

### 2. Verify port, interfaces, ARP & transit ping on sr1

```text
show port 1/1/c1/1
show router interface
show router arp
ping 10.0.12.2 count 3
```

> **Expected:** `1/1/c1/1` shows `Admin State : up`, `Oper State : up`, `Physical Link : Yes`, and `Configured Mode : network` / `Encap Type : null`; both `system` and `to-sr2` show `Adm Up` and `Opr(v4/v6) Up/Down` (IPv4 Up, IPv6 unconfigured); ARP resolves `10.0.12.2`; and `ping 10.0.12.2` succeeds with `0.00% packet loss`.

### 3. Enable LLDP on port `1/1/c1/1`

Global LLDP (`system lldp admin-state enable`) is already active in `sr1`'s starter config. Enable LLDP transmit/receive and TLVs on `1/1/c1/1`:

```text
configure private
port 1/1/c1/1 {
    ethernet {
        lldp {
            dest-mac nearest-bridge {
                receive true
                transmit true
                tx-tlvs {
                    port-desc true
                    sys-name true
                    sys-desc true
                    sys-cap true
                }
                tx-mgmt-address system {
                    admin-state enable
                }
            }
        }
    }
}
commit comment "Step 4: Enable LLDP on port 1/1/c1/1"
exit all
```

### 4. Verify LLDP neighbor discovery on sr1

```text
show system lldp neighbor
```

> **Expected:** `show system lldp neighbor` discovers remote system `sr2` on local port `1/1/c1/1` (`Number of neighbors : 1`).

---

## 5. Static routing & pinging `system` IPs

In SR OS, **Route Preference** selects the winning protocol (lowest wins: `Local 0`, `Static 5`, `OSPF 10`, `IS-IS L1 15`, `IS-IS L2 18`, `BGP 170`). Winning routes live in the CPM **Route Table Manager (RTM)** (`show router route-table`) and are downloaded to the IOM **Forwarding Information Base (FIB)** (`show router fib 1`).

### 1. Prove `system`-to-`system` ping fails, then add a static route on sr1

Notice that destination IP comes **first** in SR OS `ping` and `traceroute`:

```text
ping 10.255.0.2 source-address 10.255.0.1 count 2 timeout 1
configure private
router "Base" {
    static-routes {
        route 10.255.0.2/32 route-type unicast {
            next-hop "10.0.12.2" {
                admin-state enable
            }
        }
    }
}
commit comment "Step 5: Add Base static route to sr2 system IP"
exit all
```

### 2. Verify RTM, FIB & `system` reachability on sr1

[sr2](node:sr2) carries a floating static route to `10.255.0.1/32` with `preference 200`, so return traffic works immediately without editing [sr2](node:sr2):

```text
show router route-table
show router fib 1
ping 10.255.0.2 source-address 10.255.0.1 count 3
traceroute 10.255.0.2 source-address 10.255.0.1
```

> **Expected:** `10.255.0.2/32` appears in RTM as `Static` (`Pref 5`) and in FIB `1` as `STATIC` via `10.0.12.2 (to-sr2)`; `ping` returns `0.00% packet loss`. Optional host checkpoint: `./labs/lab00-sros-intro/scripts/verify.sh --static`.

---

## 6. Replace static routing with IS-IS

Static routes have preference `5` — better than IS-IS L2 (`18`). Remove the static route on [sr1](node:sr1) (note the composite key `route-type unicast`) and enable `isis 0` Level 2 so both routers dynamically exchange `system` loopbacks (`area-address [49.0001]` sets the IS-IS area — SR OS builds the router's IS-IS ID automatically from your `system` IP; `wide-metrics-only` turns on modern link metrics needed for MPLS; `passive true` advertises `system` without hellos; `point-to-point` skips leader/DIS election).

### 1. Delete the static route and enable `isis 0` L2 on sr1

```text
configure private
delete router "Base" static-routes route 10.255.0.2/32 route-type unicast
router "Base" {
    isis 0 {
        admin-state enable
        area-address [49.0001]
        level-capability 2
        level 2 {
            wide-metrics-only true
        }
        interface "system" {
            passive true
        }
        interface "to-sr2" {
            interface-type point-to-point
        }
    }
}
commit comment "Step 6: Replace Base static route with IS-IS L2"
exit all
```

### 2. Verify IS-IS adjacency, RTM/FIB flip & `system` ping

```text
show router isis adjacency
show router route-table
show router fib 1
ping 10.255.0.2 source-address 10.255.0.1 count 3
```

> **Expected:** `sr2` is `L2 Up` on `to-sr2`, `10.255.0.2/32` is now learned via `ISIS` (`Pref 18`) in both RTM and FIB `1`, and on [sr2](node:sr2) `show router route-table 10.255.0.1/32` automatically flips from `Static (200)` to `ISIS (18)`.

---

## 7. Build your first SR OS service (VPRN: static → eBGP)

Every customer-facing service in SR OS (`ies`, `vprn`, `epipe`, `vpls`) attaches to the edge via a **Service Access Point (SAP)** on a `mode access` port. Here you'll build an isolated L3 `vprn "CUST-A"` (`service-id 100`, `customer "1"`) on untagged `sap 1/2/c1/1` (`encap-type null`, 25G SFP28 on `mda 2`) connected to dual-homed customer router [ce1](node:ce1) (`eth1`), prove isolation with a static route, and then migrate to eBGP (`AS 65000` ↔ `AS 65100`) with an explicit `policy-statement` (required by RFC 8212 default-reject in MD-CLI).

### 1. Configure access port `1/2/c1/1`, `vprn "CUST-A"` & static route on sr1

```text
configure private
port 1/2/c1 {
    admin-state enable
    description "25G SFP28 access connector on mda 2 to ce1:eth1 (Link 2a: CUST-A)"
    connector {
        breakout c1-25g
    }
}
port 1/2/c1/1 {
    admin-state enable
    description "to-ce1:eth1 (CUST-A untagged access SAP)"
    ethernet {
        mode access
        encap-type null
    }
}
service {
    vprn "CUST-A" {
        admin-state enable
        description "Isolated L3 VPRN"
        customer "1"
        service-id 100
        autonomous-system 65000
        interface "to-ce1" {
            admin-state enable
            description "Untagged access SAP to ce1:eth1"
            ipv4 {
                primary {
                    address 192.168.100.1
                    prefix-length 30
                }
            }
            sap 1/2/c1/1 {
            }
        }
        interface "lo0" {
            admin-state enable
            description "VPRN loopback on sr1"
            loopback true
            ipv4 {
                primary {
                    address 172.16.100.1
                    prefix-length 32
                }
            }
        }
        static-routes {
            route 172.16.100.10/32 route-type unicast {
                next-hop "192.168.100.2" {
                    admin-state enable
                }
            }
        }
    }
}
commit comment "Step 7: CUST-A untagged SAP + static route"
exit all
```

Test VPRN reachability to `ce1` (`172.16.100.10`) and confirm `router "Base"` cannot reach it *(note: SR OS sets a VPRN's local BGP AS with `autonomous-system 65000` at the `vprn` level for the next step, and `ce1` already carries a floating static return route at AD `200` so pings work now and switch automatically to eBGP AD `20` below)*:

```text
ping 172.16.100.10 router-instance "CUST-A" source-address 172.16.100.1 count 3
ping 172.16.100.10 count 2 timeout 1
```

> **Expected:** The `router-instance` (VPRN) `"CUST-A"` ping passes (`0.00% packet loss`); the ping without `router-instance` specified fails (defaults to `"Base"`: `No route to destination. Address: 172.16.100.10, Router Instance: "Base"`).

### 2. Replace VPRN static with eBGP + `policy-options` on sr1

Delete the VPRN static route, add minimal export/import policies, and enable eBGP (`min-route-advertisement 1` for fast convergence):

```text
configure private
delete service vprn "CUST-A" static-routes route 172.16.100.10/32 route-type unicast
policy-options {
    prefix-list "custa-lo" {
        prefix 172.16.100.1/32 type exact {
        }
    }
    policy-statement "export-custa-lo" {
        entry 10 {
            from {
                protocol {
                    name [direct]
                }
                prefix-list ["custa-lo"]
            }
            action {
                action-type accept
            }
        }
        default-action {
            action-type reject
        }
    }
    policy-statement "accept-all" {
        default-action {
            action-type accept
        }
    }
}
service {
    vprn "CUST-A" {
        bgp {
            admin-state enable
            router-id 172.16.100.1
            connect-retry 5
            min-route-advertisement 1
            group "ebgp-ce1" {
                type external
                peer-as 65100
                keepalive 5
                hold-time {
                    seconds 15
                }
                family {
                    ipv4 true
                }
                import {
                    policy ["accept-all"]
                }
                export {
                    policy ["export-custa-lo"]
                }
            }
            neighbor "192.168.100.2" {
                description "ce1 CUST-A eBGP peer (AS 65100)"
                group "ebgp-ce1"
            }
        }
    }
}
commit comment "Step 7: Replace VPRN static with eBGP + policy-options"
exit all
```

### 3. Verify VPRN service, eBGP, `hunt`, `policy-test` & isolation on sr1

Confirm eBGP (`1/1/1` = Received/Active/Sent), view full received and sent BGP route details with `hunt`, dry-run `accept-all` against routes in BGP with `policy-test`, and verify `BGP` (`Pref 170`) in RTM and FIB `1`:

```text
show service id 100 base
show service sap-using
show router 100 bgp summary
show router 100 bgp routes 172.16.100.10/32 hunt
show router 100 bgp policy-test plcy-or-long-expr "accept-all" family ipv4 prefix 0.0.0.0/0 longer
show router 100 route-table
show router 100 fib 1
ping 172.16.100.10 router-instance "CUST-A" source-address 172.16.100.1 count 3
```

> **Tip (service-name vs. service-id):** Every `show router 100 ...` command above can also be run by service name using `show router service-name "CUST-A" ...` (and `show service id "CUST-A" base` works too). `ping` always uses `router-instance "CUST-A"`.

> **Tip (shorter commands via tree navigation):** You can also navigate into `/show router service-name "CUST-A"` (or `/show router 100`) and run the shorter commands directly from `[/show router]` (`bgp summary`, `bgp routes 172.16.100.10/32`, `bgp routes 172.16.100.10/32 hunt`, `route-table`, `fib 1`), then type `/` to return to `[/]`.

Optional — inspect both PE eBGP sessions from `ce1`:

```sh
docker exec -it clab-lab00-sros-intro-ce1 vtysh -c "show ip bgp summary"
```

> **Expected:** `VPRN 100` and `sap:1/2/c1/1` are `Up/Up`, eBGP peer `192.168.100.2` shows `1/1/1 (IPv4)`, `hunt` shows `Flags: Used Valid Best In-RTM`, `policy-test` prints `Accepted by Policy accept-all Default action` for `172.16.100.10/32`, `172.16.100.10/32` is learned via `BGP` (`Pref 170`) in both RTM and FIB `1`, VPRN loopback ping passes, and `ce1` shows both `sr1` (`192.168.100.1`) and `sr2` (`192.168.100.5`) Established (`1` received / `1` sent each).

---

## 8. Everyday troubleshooting, verify & cleanup

### 1. Run operator diagnostics on sr1

```text
monitor port 1/1/c1/1 interval 3 repeat 2
show port 1/1/c1 detail
show port 1/2/c1 detail
show port 1/2/c1/1 detail
show log log-id 99 application "isis"
show log log-id 99 application "bgp"
show log log-id 100
show system alarms
show system cpu
show system memory-pools
```

> **Expected:** Delta counters from `monitor port`, 100G QSFP28 optical power on `1/1/c1`, 25G SFP28 (`c1-25g`, `25GBASE-SR`) on `1/2/c1`, `Oper Speed : 25 Gbps` and Ethernet packet counters on `1/2/c1/1`, IS-IS adjacency and BGP Established events in `log-id 99`, serious events in `log-id 100`, and `Total:0` alarms.

### 2. Run the full automated verification suite

From a host terminal at the repository root:

```sh
./labs/lab00-sros-intro/scripts/verify.sh
```

> **Expected:** `Passed: 34, Failed: 0` — both heterogeneous MDAs, LLDP, IS-IS L2 (`sr1` and `sr2` auto-flip), CUST-A 25G SAP + eBGP with `ce1`, loopback pings, and strict Base ↔ VPRN isolation all pass. A completed reference config is saved in `solutions/sr1.partial.sros.cfg`.

> **Cleaning up:** Click **■ Stop / Destroy (with cleanup)** on the VS Code Containerlab Topology View toolbar, or run `containerlab destroy -t labs/lab00-sros-intro/lab00-sros-intro.clab.yml --cleanup` from the repository root. Next up: **Lab 1 — Basic L2 VPWS (Epipe)**.
