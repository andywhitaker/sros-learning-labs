# OSPF to IS-IS Migration Runbook (Nokia SR OS 26.10.R1 MD-CLI)

This runbook documents two production-grade methods to migrate the **Nokia 7750 SR-1 Service Provider Collapsed Core** underlay from **Day-1 OSPF Area 0 + SR-OSPF** to **IS-IS Level-2 + SR-ISIS** with zero disruption to **EVPN-MPLS (`VPLS 100/200`)**, **Customer VPRNs (`VPRN 100/200`)**, **Dedicated Route Reflectors (`rr1`, `rr2`)**, and **Internet VPRN (`VPRN 999`)** firewall hairpin transit:

- **Part A — Ships-in-the-Night Overlay + Atomic Preference Flip** *(Recommended whenever all core routers support running both IGPs concurrently).*
- **Part B — Phased Dual-Border Mutual Redistribution** *(For staged regional migrations where Sites 1–2 move to IS-IS while Site 3 remains on OSPF, protected by route tags, loop-prevention export rules, IGP preference guards, `/32` loopback scoping, and SR-MPLS Prefix-SID continuity).*

---

## Baseline Underlay & Addressing Reference

Every router in AS `65000` shares a uniform **Segment Routing Global Block (SRGB)** of **`16000–23999`** (`configure router "Base" mpls-labels sr-labels { start 16000 end 23999 }`).

| Node | Role | System IP (`/32`) | IS-IS NET (`Area 49.0001`) | SR Node SID Index / Label | Overload Bit |
|---|---|---|---|---|---|
| `site1-sr1a` | Site 1 PE / Core / IGW | `10.255.0.11/32` | `49.0001.0102.5500.0011.00` | `11` / `16011` | No |
| `site1-sr1b` | Site 1 PE / Core / IGW | `10.255.0.12/32` | `49.0001.0102.5500.0012.00` | `12` / `16012` | No |
| `site2-sr1a` | Site 2 PE / Core / IGW | `10.255.0.21/32` | `49.0001.0102.5500.0021.00` | `21` / `16021` | No |
| `site2-sr1b` | Site 2 PE / Core / IGW | `10.255.0.22/32` | `49.0001.0102.5500.0022.00` | `22` / `16022` | No |
| `site3-sr1a` | Site 3 PE / Core | `10.255.0.31/32` | `49.0001.0102.5500.0031.00` | `31` / `16031` | No |
| `site3-sr1b` | Site 3 PE / Core | `10.255.0.32/32` | `49.0001.0102.5500.0032.00` | `32` / `16032` | No |
| `rr1` | Dedicated Route Reflector 1 | `10.255.0.101/32` | `49.0001.0102.5500.0101.00` | `101` / `16101` | **Yes (Out of data path)** |
| `rr2` | Dedicated Route Reflector 2 | `10.255.0.102/32` | `49.0001.0102.5500.0102.00` | `102` / `16102` | **Yes (Out of data path)** |

**Link Metric Symmetry (Preserved Across Both OSPF and IS-IS)**:

| Link Group | SR-1 Port(s) | Subnet(s) | Metric | Purpose |
|---|---|---|---|---|
| Intra-site (`sr1a ↔ sr1b`) | `1/1/c1/1` | `10.0.11.0/31`, `10.0.22.0/31`, `10.0.33.0/31` | `10` | Local pair interconnect |
| Site 1 ↔ Site 2 WAN | `1/1/c2/1` | `10.0.12.0/31`, `10.0.12.2/31` | `100` | Inter-POP backbone |
| Site 1 ↔ Site 3 WAN | `1/1/c3/1` (S1) / `1/1/c2/1` (S3) | `10.0.13.0/31`, `10.0.13.2/31` | `100` | Primary Site 3 → Site 1 FW/IGW path |
| Site 2 ↔ Site 3 WAN | `1/1/c3/1` | `10.0.23.0/31`, `10.0.23.2/31` | `110` | Deterministic Site 3 → Site 2 backup path |
| RR Uplinks (`sr1 ↔ rr1/rr2`) | `1/1/c4/1` | `10.0.101.0/31`, `.2/31`, `10.0.102.0/31`, `.2/31` | `100` | RR sets overload bit so never transited |

### SR OS Default RTM & TTM Preference Reference

Understanding SR OS default preferences is essential before touching either IGP:

| Table | Protocol | SR OS Default Preference | Lower Value = Better? |
|---|---|---|---|
| **RTM** (Route Table Manager) | OSPF Internal | `10` | Yes |
| **RTM** (Route Table Manager) | IS-IS Level-2 Internal | `18` | Yes |
| **RTM** (Route Table Manager) | OSPF External | `150` | Yes |
| **RTM** (Route Table Manager) | IS-IS Level-2 External | `165` | Yes |
| **TTM** (Tunnel Table Manager) | `sr-ospf` | **`11`** | Yes |
| **TTM** (Tunnel Table Manager) | `sr-isis` | **`11`** | Yes |

> [!CAUTION]
> **Critical SR-MPLS TTM Tie-Break Trap**: Both `sr-ospf` and `sr-isis` default to **TTM preference `11`**. If you enable `isis 0 segment-routing` without first raising `isis 0 segment-routing tunnel-table-pref` (for example to `15`), Tunnel Table Manager can immediately prefer or tie-break onto `sr-isis` before IS-IS has been fully validated! Always set `tunnel-table-pref 15` on IS-IS during overlay deployment, then atomically drop it to `10` during cutover.

---

## Part A — Ships-in-the-Night Overlay + Atomic Preference Flip (Recommended)

### Why Ships-in-the-Night Is Preferred

Whenever every router in the IGP domain supports running OSPF and IS-IS concurrently (as all 6 `7750 SR-1` PEs and 2 RRs do):

1. **Zero Redistribution Loops**: No prefixes are ever redistributed between OSPF and IS-IS. The two LSDBs and SPF trees are completely independent.
2. **Full Pre-Cutover Validation**: You verify every IS-IS L2 adjacency, wide-metric path, TI-LFA backup, and SR-ISIS Prefix-SID label (`16011–16032`) in the live RIB/TTM while **100% of production traffic continues riding OSPF + SR-OSPF**.
3. **Sub-Second Atomic Cutover & Instant Rollback**: Moving traffic is a single preference change (`level 2 preference 9` and `tunnel-table-pref 10`). Rolling back is simply reverting those two integers.
4. **Zero SR-MPLS Discontinuity**: Because both IGPs share the identical SRGB (`16000–23999`) and identical Node SID indices (`11–32`, `101–102`), every PE programs the exact same MPLS transport labels in LFIB before cutover.

```mermaid
flowchart LR
    A["1. Baseline<br/>OSPF (pref 10) + SR-OSPF (TTM 11)<br/>Services: sr-ospf"] --> B["2. Allow Both Tunnels<br/>Services: sr-ospf + sr-isis"]
    B --> C["3. Overlay IS-IS L2 + SR-ISIS<br/>IS-IS (pref 18) + SR-ISIS (TTM 15)<br/>Traffic stays on OSPF"]
    C --> D["4. Validate IS-IS LSDB,<br/>Metrics & SIDs 16011-16032"]
    D --> E["5. Atomic Flip<br/>IS-IS (pref 9) + SR-ISIS (TTM 10)<br/>Traffic shifts to SR-ISIS"]
    E --> F["6. Decommission OSPF<br/>Disable ospf 0, remove sr-ospf"]
```

### Step A1 — Pre-Flight Baseline Check

Start a continuous customer data-plane probe from `site3-custA` (which traverses EVPN-MPLS, VPRN 100, Site 1 FW hairpin, and Internet VPRN 999) before making changes:

```text
# On site3-custA (in a separate terminal):
ping 10.10.11.1 source-address 10.10.13.1 count 1000 interval 0.2
ping 1.1.1.1 source-address 10.10.13.1 count 1000 interval 0.2
```

Verify baseline OSPF and SR-OSPF health on `site1-sr1a` and `site3-sr1a`:

```text
show router ospf neighbor
show router route-table 10.255.0.0/24 longer
show router tunnel-table protocol ospf
show service id 10100 bgp-evpn
show router 100 route-table 0.0.0.0/0
```

### Step A2 — Allow `sr-isis` in Service `auto-bind-tunnel` & RR Resolution Filters

Before bringing up IS-IS, add `sr-isis true` alongside `sr-ospf true` in every EVPN/VPRN service's `resolution-filter` on all 6 SR-1 PEs (and in `bgp next-hop-resolution` on `rr1`/`rr2`). This does **not** disturb active `sr-ospf` tunnels; it simply authorizes services to resolve over `sr-isis` once TTM prefers it.

```text
# On all 6 SR-1 PEs (site1/2/3-sr1a, site1/2/3-sr1b):
configure {
    service {
        vpls "VPLS-100" {
            bgp-evpn {
                mpls 1 {
                    auto-bind-tunnel {
                        resolution filter
                        resolution-filter {
                            sr-ospf true
                            sr-isis true
                        }
                    }
                }
            }
        }
        vpls "VPLS-200" {
            bgp-evpn {
                mpls 1 {
                    auto-bind-tunnel {
                        resolution filter
                        resolution-filter {
                            sr-ospf true
                            sr-isis true
                        }
                    }
                }
            }
        }
        vprn "VPRN-100" {
            bgp-ipvpn {
                mpls {
                    auto-bind-tunnel {
                        resolution filter
                        resolution-filter {
                            sr-ospf true
                            sr-isis true
                        }
                    }
                }
            }
        }
        vprn "VPRN-200" {
            bgp-ipvpn {
                mpls {
                    auto-bind-tunnel {
                        resolution filter
                        resolution-filter {
                            sr-ospf true
                            sr-isis true
                        }
                    }
                }
            }
        }
    }
}
```

And on **Sites 1 & 2** (`site1-sr1a/b`, `site2-sr1a/b`), also update the Internet VPRN (`VPRN-999`):

```text
configure {
    service {
        vprn "VPRN-999" {
            bgp-ipvpn {
                mpls {
                    auto-bind-tunnel {
                        resolution filter
                        resolution-filter {
                            sr-ospf true
                            sr-isis true
                        }
                    }
                }
            }
        }
    }
}
```

And on **`rr1` & `rr2`**, authorize `sr-isis` in `bgp next-hop-resolution`:

```text
configure {
    router "Base" {
        bgp {
            next-hop-resolution {
                labeled-routes {
                    transport-tunnel {
                        family vpn {
                            resolution filter
                            resolution-filter {
                                sr-ospf true
                                sr-isis true
                            }
                        }
                    }
                }
            }
        }
    }
}
```

> [!NOTE]
> Commit this change first and verify zero BGP/EVPN session flaps via `show service service-using` and `show router bgp summary`.

### Step A3 — Deploy IS-IS Level-2 + SR-ISIS Overlay (Higher / Less-Preferred Preferences)

Configure IS-IS `0` across all 6 SR-1 PEs and both RRs using **default RTM preference (`18` > OSPF `10`)** and **`tunnel-table-pref 15` (> SR-OSPF `11`)**.

#### Example PE Configuration (`site1-sr1a`, Node SID `11`, System `10.255.0.11/32`)

```text
configure {
    router "Base" {
        isis 0 {
            admin-state enable
            level-capability 2
            area-address [49.0001]
            advertise-router-capability area
            traffic-engineering true
            level 2 {
                wide-metrics-only true
                preference 18
                external-preference 165
            }
            loopfree-alternate {
                ti-lfa {
                    max-sr-frr-labels 2
                }
            }
            segment-routing {
                admin-state enable
                prefix-sid-range {
                    global
                }
                tunnel-table-pref 15
            }
            interface "system" {
                passive true
                ipv4-node-sid {
                    index 11
                }
            }
            # Intra-site link (1/1/c1/1 -> site1-sr1b)
            interface "to-site1-sr1b" {
                interface-type point-to-point
                level 2 {
                    metric 10
                }
            }
            # WAN #1 (1/1/c2/1 -> site2-sr1a)
            interface "to-site2-sr1a" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
            # WAN #2 (1/1/c3/1 -> site3-sr1a)
            interface "to-site3-sr1a" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
            # Dedicated RR uplink (1/1/c4/1 -> rr1)
            interface "to-rr1" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
        }
    }
}
```

> [!IMPORTANT]
> **Metric Consistency**: On `site2-sr1a/b` and `site3-sr1a/b`, set `level 2 { metric 110 }` on the **Site 2 ↔ Site 3** WAN links (`1/1/c3/1`) and `metric 100` on **Site 1 ↔ Site 3** links so Site 3 keeps its deterministic primary exit via Site 1 FW and failover via Site 2 FW. Replace interface names above with the exact Base router interface names shown by `show router interface` on each node.

#### Example Dedicated Route Reflector Configuration (`rr1`, Node SID `101`, Out-of-Data-Path)

```text
configure {
    router "Base" {
        isis 0 {
            admin-state enable
            level-capability 2
            area-address [49.0001]
            advertise-router-capability area
            overload {
                max-metric true
            }
            level 2 {
                wide-metrics-only true
                preference 18
                external-preference 165
            }
            segment-routing {
                admin-state enable
                prefix-sid-range {
                    global
                }
                tunnel-table-pref 15
            }
            interface "system" {
                passive true
                ipv4-node-sid {
                    index 101
                }
            }
            interface "to-site1-sr1a" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
            interface "to-site1-sr1b" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
        }
    }
}
```

Apply the mirror configuration on `rr2` (Node SID `102`, uplinks to `site2-sr1a` and `site2-sr1b`, `overload { max-metric true }`).

### Step A4 — Validate Full IS-IS Overlay Convergence (Zero Traffic Impact Yet)

Run these checks on every PE and RR **before** flipping preferences:

```text
# 1. Confirm all L2 adjacencies are Up
show router isis adjacency

# 2. Confirm all 8 core system loopbacks exist in IS-IS route table with expected metrics
show router isis routes

# 3. Confirm rr1 & rr2 advertise Overload (OL) bit in IS-IS LSDB
show router isis database detail | match "LSP ID|Attributes"

# 4. Confirm SR-ISIS Prefix-SIDs (16011..16032, 16101..16102) are populated
show router isis prefix-sids

# 5. Confirm OSPF (pref 10) and sr-ospf (TTM pref 11) STILL own active forwarding!
show router route-table 10.255.0.0/24 longer
show router tunnel-table
```

Expected state before cutover:
- `show router isis routes` contains all 8 `/32` system IPs with `site3 → site1` metric `100` and `site3 → site2` metric `110`.
- `show router route-table 10.255.0.0/24 longer` still shows `Proto: OSPF`, `Pref: 10`.
- `show router tunnel-table` shows both `sr-ospf` (Pref `11`, active) and `sr-isis` (Pref `15`, standby) for every remote PE!

### Step A5 — Atomic Preference Flip (Cutover to IS-IS + SR-ISIS)

Execute the following atomic preference change across all 8 core routers (6 SR-1 PEs + `rr1` + `rr2`):

```text
configure {
    router "Base" {
        isis 0 {
            level 2 {
                preference 9
            }
            segment-routing {
                tunnel-table-pref 10
            }
        }
    }
}
```

Immediately verify cutover on every PE:

```text
# Active IP routes now owned by IS-IS (Pref 9 < OSPF 10)
show router route-table 10.255.0.0/24 longer

# Active MPLS tunnels now owned by sr-isis (TTM Pref 10 < sr-ospf 11)
show router tunnel-table

# BGP RR sessions stayed Established with zero uptime reset
show router bgp summary

# EVPN & VPRN services resolved over sr-isis
show service id 10100 bgp-evpn
show router 100 route-table
show router 999 route-table
```

Check the continuous pings running on `site3-custA` — packet loss should be **0%** (or at most 1 single packet during FIB rewrite if hardware updates asynchronously).

> [!TIP]
> **Instant Rollback**: If any unexpected path change is observed, immediately restore `isis 0 level 2 preference 18` and `isis 0 segment-routing tunnel-table-pref 15`. Forwarding snaps back to OSPF + SR-OSPF in milliseconds.

### Step A6 — Decommission OSPF & Normalize Preferences

Once soak testing confirms stable forwarding over IS-IS + SR-ISIS:

1. Remove `sr-ospf` from `auto-bind-tunnel resolution-filter` across `VPLS-100`, `VPLS-200`, `VPRN-100`, `VPRN-200`, and `VPRN-999` (and `bgp next-hop-resolution` on `rr1`/`rr2`).
2. Disable and delete OSPF on all 6 SR-1 PEs and 2 RRs:
   ```text
   configure {
       router "Base" {
           ospf 0 {
               admin-state disable
           }
       }
   }
   # After confirming zero impact:
   delete configure router "Base" ospf 0
   ```
3. (Optional) Restore IS-IS `level 2 preference 18` and `segment-routing tunnel-table-pref 11` back to SR OS defaults now that OSPF is gone.

---

## Part B — Phased Dual-Border Mutual Redistribution (Sites 1–2 on IS-IS, Site 3 on OSPF)

### When Part B Is Required & Architectural Topology

In real-world brownfield migrations, operators often migrate POPs in **regional waves** over days or weeks. In this scenario:

- **IS-IS Domain (Migrated)**: Site 1 (`site1-sr1a`, `site1-sr1b`), Site 2 (`site2-sr1a`, `site2-sr1b`), `rr1`, and `rr2`.
- **OSPF Domain (Not Yet Migrated)**: Site 3 (`site3-sr1a`, `site3-sr1b`).
- **Four Border Routers (Dual-Border Redundancy per Site)**: `site1-sr1a`, `site1-sr1b`, `site2-sr1a`, and `site2-sr1b` run:
  - **IS-IS Level-2** on all intra-site (`1/1/c1/1`), Site 1 ↔ Site 2 (`1/1/c2/1`), and RR (`1/1/c4/1`) links.
  - **OSPF Area 0** **only** on their Site 3 WAN links (`1/1/c3/1`) facing `site3-sr1a` / `site3-sr1b`.

```mermaid
flowchart TB
    subgraph ISIS_DOM["IS-IS Level-2 + SR-ISIS Domain (Sites 1 & 2 + RRs)"]
        RR1["rr1 (10.255.0.101 | SID 16101)"]
        RR2["rr2 (10.255.0.102 | SID 16102)"]
        S1A["site1-sr1a (BORDER)<br/>10.255.0.11 | SID 16011"]
        S1B["site1-sr1b (BORDER)<br/>10.255.0.12 | SID 16012"]
        S2A["site2-sr1a (BORDER)<br/>10.255.0.21 | SID 16021"]
        S2B["site2-sr1b (BORDER)<br/>10.255.0.22 | SID 16022"]
        RR1 -.-> S1A & S1B
        RR2 -.-> S2A & S2B
        S1A <--> S1B
        S2A <--> S2B
        S1A <--> S2A
        S1B <--> S2B
    end

    subgraph OSPF_DOM["OSPF Area 0 + SR-OSPF Domain (Site 3)"]
        S3A["site3-sr1a<br/>10.255.0.31 | SID 16031"]
        S3B["site3-sr1b<br/>10.255.0.32 | SID 16032"]
        S3A <--> S3B
    end

    S1A <==>|"OSPF Area 0 (cost 100)<br/>Tag 100 OSPF->ISIS / Tag 200 ISIS->OSPF"| S3A
    S1B <==>|"OSPF Area 0 (cost 100)"| S3B
    S2A <==>|"OSPF Area 0 (cost 110)<br/>Tag 100 OSPF->ISIS / Tag 200 ISIS->OSPF"| S3A
    S2B <==>|"OSPF Area 0 (cost 110)"| S3B
```

### The Four Mandatory Safeguards

Any multi-border mutual redistribution design **will loop or blackhole MPLS traffic** unless all four safeguards below are enforced on **all four border routers** (`site1-sr1a`, `site1-sr1b`, `site2-sr1a`, `site2-sr1b`):

1. **Strict `/32` Loopback Prefix-List Scoping**: Redistribute **only** `/32` core system loopbacks in `10.255.0.0/24`. Never redistribute P2P `/31` transit subnets, management subnets, or customer prefixes across the IGP border.
2. **Route Tags + Export Loop-Prevention Reject Rules**:
   - **OSPF → IS-IS**: Tag exported routes with **`tag 100`**. Explicitly **reject** any route already carrying **`tag 200`** so routes originated in IS-IS and pushed into OSPF by a sibling border router can never re-enter IS-IS.
   - **IS-IS → OSPF**: Tag exported routes with **`tag 200`**. Explicitly **reject** any route already carrying **`tag 100`** so routes originated in OSPF and pushed into IS-IS by a sibling border router can never re-enter OSPF.
3. **IGP Route-Preference Guard**: Keep native internal preferences strictly lower (more preferred) than external/redistributed preferences:
   - OSPF Internal (`10`) < IS-IS L2 Internal (`18`) << OSPF External (`150`) < IS-IS L2 External (`165`).
   - Because `10 < 165` and `18 < 150`, a border router will **always** prefer a native internal route inside its own domain over an external redistributed copy advertised by another border router—even before tags are evaluated.
4. **SR-MPLS SRGB Alignment + Prefix-SID Continuity Across the Boundary**:
   - Redistributing `10.255.0.31/32` from OSPF into IS-IS propagates the **IPv4 reachability**, **not** the OSPF Prefix-SID TLV!
   - Without SR-MPLS Prefix-SID advertisement (via **SR Mapping Server** on the border routers) or **BGP-LU** border stitching, `site3-sr1a/b` cannot resolve MPLS tunnels to `site1/2-sr1a/b`, breaking EVPN-MPLS (`VPLS 100/200`) and VPRN (`VPRN 100/200`).

---

### Step B1 — Configure `/32` Prefix-List & Tagged Loop-Prevention Policies (All 4 Border Routers)

Apply the following exact SR OS `26.10.R1` MD-CLI policy configuration on `site1-sr1a`, `site1-sr1b`, `site2-sr1a`, and `site2-sr1b`:

```text
configure {
    policy-options {
        # 1. Strict /32 core system loopback scope (10.255.0.11..102/32 only)
        prefix-list "PL-CORE-LOOPBACKS" {
            prefix 10.255.0.0/24 type range {
                start-length 32
                end-length 32
            }
        }

        # 2. Export OSPF -> IS-IS (Tags Site 3 loopbacks with 100; blocks Tag 200 feedback)
        policy-statement "POL-OSPF-TO-ISIS" {
            entry 10 {
                description "LOOP-GUARD: Reject IS-IS routes returning via OSPF"
                from {
                    protocol {
                        name [ospf]
                    }
                    tag 200
                }
                action {
                    action-type reject
                }
            }
            entry 20 {
                description "Redistribute native OSPF /32 core loopbacks into IS-IS with Tag 100"
                from {
                    protocol {
                        name [ospf]
                    }
                    prefix-list ["PL-CORE-LOOPBACKS"]
                }
                action {
                    action-type accept
                    tag 100
                    metric {
                        set 100
                    }
                }
            }
            default-action {
                action-type reject
            }
        }

        # 3. Export IS-IS (+ Border Self Loopback) -> OSPF (Tags with 200; blocks Tag 100 feedback)
        policy-statement "POL-ISIS-TO-OSPF" {
            entry 10 {
                description "LOOP-GUARD: Reject OSPF routes returning via IS-IS"
                from {
                    protocol {
                        name [isis]
                    }
                    tag 100
                }
                action {
                    action-type reject
                }
            }
            entry 20 {
                description "Redistribute native IS-IS /32 core loopbacks into OSPF with Tag 200"
                from {
                    protocol {
                        name [isis]
                    }
                    prefix-list ["PL-CORE-LOOPBACKS"]
                }
                action {
                    action-type accept
                    tag 200
                    type 1
                    metric {
                        set 100
                    }
                }
            }
            entry 30 {
                description "Advertise border router own system /32 loopback into OSPF with Tag 200"
                from {
                    protocol {
                        name [direct]
                    }
                    prefix-list ["PL-CORE-LOOPBACKS"]
                }
                action {
                    action-type accept
                    tag 200
                    type 1
                    metric {
                        set 10
                    }
                }
            }
            default-action {
                action-type reject
            }
        }
    }
}
```

> [!TIP]
> **Preserving Site 3's Primary/Backup FW Preference During Migration**:
> On the **Site 2 borders** (`site2-sr1a`, `site2-sr1b`), set `metric { set 120 }` in `POL-OSPF-TO-ISIS` entry `20` and `POL-ISIS-TO-OSPF` entry `20` (and `metric { set 20 }` in entry `30`), while keeping `metric { set 100 }` (and `10`) on the **Site 1 borders** (`site1-sr1a`, `site1-sr1b`). Combined with OSPF External **Type 1 (`type 1`)** metrics (which add internal OSPF link cost `100` toward Site 1 vs `110` toward Site 2), Site 3 deterministically prefers Site 1 borders for primary transit and fails over cleanly to Site 2 borders!

---

### Step B2 — Apply Policies & IGP Preference Guards on the 4 Border Routers

On `site1-sr1a`, `site1-sr1b`, `site2-sr1a`, and `site2-sr1b`:
- Keep **OSPF Area 0** active **only** on the Site 3 WAN link (`1/1/c3/1`), enable `asbr`, enforce `preference 10` / `external-preference 150`, and attach `export-policy ["POL-ISIS-TO-OSPF"]`.
- Keep **IS-IS Level-2** active on `system`, intra-site (`1/1/c1/1`), Site 1 ↔ Site 2 (`1/1/c2/1`), and RR (`1/1/c4/1`) links (NOT on `1/1/c3/1` toward Site 3), enforce `level 2 { preference 18 external-preference 165 }`, and attach `export-policy ["POL-OSPF-TO-ISIS"]`.

```text
# Example on site1-sr1a (Border Router between IS-IS Sites 1-2 and OSPF Site 3):
configure {
    router "Base" {
        ospf 0 {
            admin-state enable
            asbr {
                trace-path false
            }
            preference 10
            external-preference 150
            export-policy ["POL-ISIS-TO-OSPF"]
            segment-routing {
                admin-state enable
                prefix-sid-range {
                    global
                }
                tunnel-table-pref 11
            }
            area 0.0.0.0 {
                # Only Site 3 WAN facing interface remains in OSPF Area 0
                interface "to-site3-sr1a" {
                    interface-type point-to-point
                    metric 100
                }
            }
        }
        isis 0 {
            admin-state enable
            level-capability 2
            area-address [49.0001]
            advertise-router-capability area
            traffic-engineering true
            export-policy ["POL-OSPF-TO-ISIS"]
            level 2 {
                wide-metrics-only true
                preference 18
                external-preference 165
            }
            loopfree-alternate {
                ti-lfa {
                    max-sr-frr-labels 2
                }
            }
            segment-routing {
                admin-state enable
                prefix-sid-range {
                    global
                }
                tunnel-table-pref 11
            }
            interface "system" {
                passive true
                ipv4-node-sid {
                    index 11
                }
            }
            interface "to-site1-sr1b" {
                interface-type point-to-point
                level 2 {
                    metric 10
                }
            }
            interface "to-site2-sr1a" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
            interface "to-rr1" {
                interface-type point-to-point
                level 2 {
                    metric 100
                }
            }
        }
    }
}
```

> [!WARNING]
> **Why `external-preference` Must Always Exceed Both Internal Preferences**:
> Suppose `site1-sr1a` learns `10.255.0.31/32` natively via OSPF Internal (`pref 10`), redistributes it into IS-IS with `tag 100`, and `site2-sr1a` receives it via IS-IS External (`pref 165`). Because `site2-sr1a` ALSO hears `10.255.0.31/32` directly from `site3-sr1a` via OSPF Internal (`pref 10`), `10 < 165` guarantees `site2-sr1a` keeps the direct OSPF path and never routes around through IS-IS. Conversely, if `site2-sr1a`'s direct link to Site 3 fails, `site2-sr1a` safely falls back to the IS-IS External route (`pref 165`, `tag 100`) learned from `site1-sr1a`, and `POL-ISIS-TO-OSPF` Entry `10` (`from tag 100 -> reject`) guarantees `site2-sr1a` will **never** feed it back into OSPF!

---

### Step B3 — SR-MPLS Prefix-SID Continuity Across the OSPF ↔ IS-IS Boundary

Redistributing `/32` loopbacks in RTM establishes IP reachability (so BGP to `rr1`/`rr2` stays `Established`), **but EVPN-MPLS (`VPLS 100/200`) and VPRN (`VPRN 100/200`) require an end-to-end MPLS LSP in TTM!**

All 8 core routers already share the exact same SRGB (`16000–23999`), meaning every Node SID index maps to the identical MPLS label on both sides of the border:

| Domain | Nodes | System Loopbacks | SID Indices | MPLS Labels |
|---|---|---|---|---|
| **IS-IS Domain** | `site1-sr1a/b`, `site2-sr1a/b`, `rr1`, `rr2` | `10.255.0.11`, `.12`, `.21`, `.22`, `.101`, `.102` | `11, 12, 21, 22, 101, 102` | `16011–16022`, `16101–16102` |
| **OSPF Domain** | `site3-sr1a/b` | `10.255.0.31`, `.32` | `31, 32` | `16031–16032` |

#### Method 1 — Segment Routing Mapping Server (SRMS) on Border Routers

To advertise Prefix-SID bindings for redistributed loopbacks across the boundary, configure **SR Mapping Server (`mapping-server`)** on the border routers (redundant on both `site1-sr1a/b` and `site2-sr1a/b`):

```text
# On the 4 Border Routers (site1-sr1a/b, site2-sr1a/b):
configure {
    router "Base" {
        # Advertise Site 3 (OSPF) Prefix-SIDs into the IS-IS domain
        isis 0 {
            segment-routing {
                mapping-server {
                    admin-state enable
                    node-sid-map 31 {
                        ip-prefix 10.255.0.31/32
                        range 2
                    }
                }
            }
        }
        # Advertise Site 1, Site 2, and RR (IS-IS) Prefix-SIDs into the OSPF domain
        ospf 0 {
            segment-routing {
                mapping-server {
                    admin-state enable
                    node-sid-map 11 {
                        ip-prefix 10.255.0.11/32
                        range 2
                    }
                    node-sid-map 21 {
                        ip-prefix 10.255.0.21/32
                        range 2
                    }
                    node-sid-map 101 {
                        ip-prefix 10.255.0.101/32
                        range 2
                    }
                }
            }
        }
    }
}
```

Ensure every PE has **both** `sr-isis true` and `sr-ospf true` enabled in `auto-bind-tunnel resolution-filter` on `VPLS-100`, `VPLS-200`, `VPRN-100`, `VPRN-200`, and `VPRN-999` (as in Step A2).

> [!NOTE]
> **SR OS Border Label Stitching Behavior & Seamless MPLS Alternative (BGP-LU)**:
> - When a border router receives a labeled packet destined to `10.255.0.31/32` (`label 16031`) from the IS-IS domain, its LFIB must stitch the incoming IS-IS SR ILM (`16031`) to the outgoing OSPF SR NHLFE (`16031` toward `site3-sr1a`). Always verify the stitched LFIB entry with `show router mpls-labels label 16031 16032` and `show router tunnel-table` on the border routers before removing OSPF from Sites 1–2!
> - **Production Alternative for Multi-IGP Domains**: If your SR OS release/design requires strict domain isolation without cross-IGP SRMS stitching, enable **BGP Labeled Unicast (`family { label-ipv4 true }`)** between the border routers and remote PEs/RRs (Seamless MPLS / RFC 8277) and add `bgp true` to `auto-bind-tunnel resolution-filter`. BGP-LU automatically allocates and stitches transport labels between `sr-isis` and `sr-ospf` domains without requiring IGP route redistribution at all.

---

### Step B4 — Complete Migration of Site 3 & Remove Redistribution

Once Site 3 (`site3-sr1a`, `site3-sr1b`) is ready for its maintenance window:

1. Bring up **IS-IS Level-2 + SR-ISIS** on `site3-sr1a` (Node SID `31`), `site3-sr1b` (Node SID `32`), and enable IS-IS on the four border routers' Site 3 WAN interfaces (`1/1/c3/1`) with `level 2 preference 9` and `tunnel-table-pref 10` (or follow Part A's overlay flip on Site 3).
2. Confirm `10.255.0.31/32` and `10.255.0.32/32` transition from **IS-IS External (`pref 165`, `tag 100`)** to **IS-IS Internal (`pref 18` / `9`)** on all Site 1 and Site 2 routers!
3. Remove `export-policy`, `mapping-server`, and `ospf 0` from all 4 border routers and Site 3 routers, then remove `sr-ospf` from service `resolution-filter` blocks.

---

## Verification & Loop-Detection Checklist

Run the following SR OS `26.10.R1` MD-CLI commands after either **Part A** or **Part B** to verify loop-free convergence and uninterrupted EVPN/VPRN/Internet forwarding:

### 1. Underlay IGP & Redistribution Loop Checks

```text
# Verify IS-IS Level-2 adjacencies & hold timers
show router isis adjacency

# Verify OSPF adjacencies (empty after Part A; Site 3 WAN only during Part B)
show router ospf neighbor

# Verify all 8 core /32 loopbacks, active protocol, preference, and route tags
# (In Part B: confirm zero Tag 200 routes in IS-IS and zero Tag 100 routes in OSPF!)
show router route-table 10.255.0.0/24 longer
show router isis routes 10.255.0.0/24 longer detail | match "Prefix|Tag|Metric|Level"
show router ospf routes 10.255.0.0/24 longer detail | match "Prefix|Tag|Metric|Type"

# Confirm rr1 & rr2 have overload set and carry zero transit traffic
show router isis database detail | match "LSP ID|Attributes"
```

### 2. SR-MPLS Tunnel Table & LFIB Continuity Checks

```text
# Verify SR-MPLS Prefix-SIDs and SRGB alignment (16000-23999)
show router mpls-labels label-range
show router isis prefix-sids
show router ospf prefix-sids

# Verify active transport tunnels (isis / ospf SR-MPLS) to all remote PEs (10.255.0.11..32)
show router tunnel-table
show router tunnel-table protocol isis
show router tunnel-table protocol ospf

# Verify TI-LFA backup paths exist for core /32 loopbacks
show router isis routes 10.255.0.31/32 detail
```

### 3. Overlay Control Plane & Service Forwarding Checks

```text
# Confirm iBGP sessions to rr1 (10.255.0.101) and rr2 (10.255.0.102) stayed Established
show router bgp summary

# Confirm EVPN-MPLS All-Active ESI and VPLS bindings resolved cleanly over SR-ISIS
show service system bgp-evpn ethernet-segment
show service id 10100 bgp-evpn
show service id 10200 bgp-evpn

# Confirm Customer VPRNs & Internet VPRN 999 routes resolved cleanly (Base remains clean!)
show router 100 route-table
show router 200 route-table
show router 999 route-table
show router route-table 1.1.1.1/32
# ^ Must return "No Matching Entries Found" in Base router!
```

### 4. End-to-End Customer Data-Plane Proof (Zero Disruption)

From `site3-custA` (`10.10.0.13` / LAN `10.10.13.1`):

```text
# Stretched EVPN L2 across Sites 3 -> 1 & 2 (VLAN 103 <-> 101/102 normalization)
ping 10.10.0.11 count 5
ping 10.10.0.12 count 5

# VPRN 100 L3 customer LAN across SR-MPLS
ping 10.10.11.1 source-address 10.10.13.1 count 5
ping 10.10.12.1 source-address 10.10.13.1 count 5

# Remote Internet breakout via SR-MPLS -> Site 1 FW (NAT 198.51.100.10) -> VPRN 999 -> isp1/isp2
ping 1.1.1.1 source-address 10.10.13.1 count 5
ping 8.8.8.8 source-address 10.10.13.1 count 5
```
