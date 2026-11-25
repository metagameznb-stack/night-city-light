# NIGHT CITY LIGHT — Build Plan & Modular Task Breakdown

*Master spec baseline: "Night City Light Master Game Design & Systems Specification", 19 Nov 2026.*
*Plan prepared for Mike — modular tasks, build order, verification per module, and time estimates grounded in actual code-gen throughput.*

*Built for Godot **4.7.2** (headless binary at `~/tools/Godot_v4.7.2-stable_linux.x86_64`).*

## Build status

| Module | Name | Status | Verified |
|---|---|---|---|
| M0 | Godot scaffold + headless tooling | ✅ done | 12/12 scripts parse; scene imports |
| M1 | Determinism core (seeds, clock, persistence) | ✅ done | **23/23** smoke tests pass, exit 0 |
| M2 | City topology (roads, districts, wealth, factions, utility, landmarks) | ✅ done | **38/38** smoke tests pass; cross-process byte-identical city |
| M3 | Block & building generator + interior grammar + vertical connectors | ✅ done | **1508/1508** smoke tests pass; cross-process byte-identical buildings (429 KB) |
| M4 | Utility graph + damage propagation | ✅ done | **1526/1526** smoke tests pass; cross-process byte-identical graph (719 KB) |
| M5 | NPC identities, roles, schedules, business memory | ✅ done | **1568/1568** smoke tests pass; cross-process byte-identical NPC state (1.36 MB) |
| M6 | Navigation across 3 layers + pathfinding guarantees | ✅ done | **1594/1594** smoke tests pass; cross-process byte-identical nav graph (A*, optimal + re-routing) |
| M7 | Awareness: dispositions, temperature, morale, retreat, alliances | ✅ done | **1635/1635** smoke tests pass; cross-process byte-identical awareness layer (202 KB fingerprint) |
|| M8 | Combat: HP, weapon outcomes, armour, cyberware, status, cover/suppression | ✅ done | **1709/1709** smoke tests pass (10 suites); scripted combat sequence cross-process byte-identical (494 KB fingerprint) |
|| M9 | Inventory, skills, search, locks & hacking | ✅ done | **1794/1794** smoke tests pass (12 suites); universal skills resolver deterministic & order-independent; cross-process byte-identical hack+repair+response |

Full detail (scope, key spec rules, verification, estimate per module) is below.

---

## 0. How the estimates were made (basis, no fluff)

Estimates are **generation + headless-verification + iteration** hours per module, based on how fast a working, tested module of this kind ships:

- **Low complexity** (tables/config, thin glue, single rule set): **3–6h**
- **Medium complexity** (one subsystem, several interacting rules, needs tests): **6–14h**
- **High complexity** (deep interlocking rules + many spec edge-cases, e.g. combat status, vehicle physics, economy anti-arbitrage, pathfinding guarantees): **14–26h**

This spec's §13 consistency rules (§2 authority, §11 quest continuity, §7 anti-resell loop, §5 lethal-vs-KO math) raise the real cost — each system must reconcile against the authoritative state model, not just "work in isolation."

**Rule: build & verify each module headlessly BEFORE presentation sits on top.** Pure logic is proven with synthetic drives and invariant asserts (see skill: local-2d-game-dev). The renderer is only ever presentation layered over verified systems.

---

## 1. Architecture decisions baked in (tell me if you want to change any)

1. **Engine: Godot 4.x** (spec mandates it for rendering+physics). Project set for the stylized blocky target.
2. **Perspective: layered 2D (top-down) with stacked traversal layers** (basement / ground / skywork) modeled as overlay tile-graphs — or 2.5D isometric. 2D-first keeps assets tiny and hits the **<1GB** economical-art target; verticality is data (layer index + connectors), not a full 3D scene graph. *Open: confirm 2D-top-down vs 2.5D-isometric — does not block foundation work.*
3. **Determinism-first:** all world facts flow from a master seed + derived per-subsystem seeds (§2.1). Simulation tick is deterministic and testable without a display.
4. **Authoritative state = the engine.** LLM (§15) only generates narrative/quests that a validation gate checks against true world state — it never writes state back directly (§13).
5. **Persistence:** deterministic base state + sparse delta log of *generated/observed/modified/quest-bound* facts (§2.1), not per-citizen snapshots.
6. **Verification ladder:** headless smoke test → synthetic full-drive invariant asserts → screen-read a rendered frame only at the presentation layer.
7. **Decoupled sim + swappable renderer.** Simulation is pure data + rules, engine-agnostic (verified headlessly). Presentation (2D-isometric now → procedural 3D later) is a thin reader of that state, so a future 3D port is a *renderer rewrite*, NOT a mechanics rewrite. Start 2D-isometric to fill the world fast; keep the renderer a drop-in swap.
8. **Integrated narrative LLM = read-only interpretation.** The engine owns all world state; the LLM only generates reaction/dialogue/leads from a tightly-bounded, *true* context snapshot (§2.3/§13). It never writes state. Freshness comes from world state feeding tone+content; determinism stays entirely in the sim.

---

## 2. Build order (dependency diagram)

```
M0 Scaffold ──▶ M1 Determinism/Time/Persist ──┬─▶ M2 City topology
                                              ├─▶ M5 NPC/roles/schedules
                                              │
M3 Blocks/interior ──▶ M4 Utility graph ──────┤
                                              ▼
M6 Navigation ◀──(M3+M4 connectivity guarantees)────────────┐
                                                             ▼
M7 Awareness/group      M8 Combat/HP/armour/M10 Economy      │
   \      |             /        |          /                ▼
    \     |            /         |         /              M11 Crime/factions
     \    |           /          |        /                   ▲
      \   |          /           |       /               ◀────┘
       ▼  ▼         ▼            ▼      ▼                  (shared state)
      M9 Inventory  M12 Vehicles   M13 Property
                                       │
                                       ▼
M15 LLM contract ◀── M14 Quest grammar ──▶ M16 Rendering / M17 UI
                                       │
                                       ▼
M18 Integration ──▶ M19 Balancing ──▶ M20 Edge-case QA matrix
```

Foundation (M0–M1) and generation (M2–M5) must be solid before simulation, because everything streams off seeded world facts.

---

## 3. Modules (each: scope → key spec rules → verification → estimate)

### 🏗 Foundation

**M0 — Godot scaffold + tooling + headless harness** *(6–10h)*
- project.godot (4.x target, pixel-art texture filter=nearest, low-res render target for blocky look), scene graph skeleton, build/pack pipeline, git init, and the **dummy-driver smoke harness** (render a frame without a display).
- Verification: headless `godot --headless` runs the smoke test; a frame renders via SDL/dummy driver.

**M1 — Determinism core: seed management, in-game time, delta persistence** *(10–16h)*
- Master seed → derived per-subsystem RNG (geography/arch/interior/loot/NPC/economy/events) so one subsystem change doesn't reshuffle the world (§2.1). Day/night clock. Deterministic simulation tick. Save/load: base state + sparse deltas by category (§2.1).
- Verification: same seed → identical world facts across runs (repro test); save/load round-trips deltas.

### 🌆 Generation

**M2 — City topology generator** *(10–16h)* — ✅ **DONE**
- Deterministic road grid, intersections (4 approaches, walk signals), district wealth gradients + zoning, faction HQ placement, anchor landmarks, utility feeds (§3.1, §8).
- Verification: every intersection has 4 traversable approaches; districts have monotonic-ish wealth gradient; no overlap violations.
- Delivered: `scripts/core/Topology.gd` + `Noise.gd`, `tests/TopologyTest.gd`. 14 assertions pass; cross-process byte-identical city (76 KB) across separate Godot runs — reproducible for save/load.

**M3 — Block & building generator + interior grammar + vertical connectors** *(14–22h)* — ✅ **DONE**
- Blocks stream in/out at draw range (§2.1). Buildings: basement/ground/2nd/roof (+special HQs). Interior grammar: lobby→1 room+hall, hall→≥2 rooms, **stairs never open into private rooms**, residential central-hall units, corporate reception→cubicle→exec floors (§3.2). Three connected traversal layers + skywalk/bridge endpoints; **every basement reaches a utility hub** (§3.1). Roof stairs are normal, not teleports.
- Verification: connectivity asserts — every room reachable via corridors/stairs, every skywalk has valid endpoints, every basement tunnel reaches a hub, no lock-by-magic-bypass.
- Delivered: `scripts/core/Buildings.gd` (static, deterministic geometry — no RNG), `tests/BuildingsTest.gd`. **1508/1508** smoke assertions pass; cross-process byte-identical building output (429 KB) across separate Godot runs — reproducible for save/load.
- Key design notes: interior grammar is pure geometry so every invariant is structurally guaranteed (stairs always connect to a hall/corridor, never a private room). Basement utility backbone is a snake Hamiltonian path over the block grid → connected, degree typically 2 (occasionally 1 at path ends). Police HQ double-basement is bridged internally so *every* basement reaches the hub. Skywalks connect the top upper-floor hall of adjacent blocks across roads.

**M4 — Utility graph + damage propagation** *(8–14h)* — ✅ **DONE**
- Power/data/water/heat from feeds → block hubs → building trunks → per-apartment feeds (§3.3). Cameras/elevators/security need power+data; fail-open vs fail-secure by config. Removing both power+data disables dependent e-sec. Any weapon can damage exposed utilities → graph recomputation → cascading loss; wealthy buildings may route to SAME hub for redundancy. Offscreen repair with in-world time, wealth-responsive, repeated damage resets timer (§3.3).
- Verification: cut a link → dependents recompute deterministically off-screen; repair timers advance without player present.
- Delivered: `scripts/core/Utilities.gd`, `tests/UtilitiesTest.gd`. **1526/1526** smoke tests pass (all 6 suites); cross-process byte-identical graph (719 KB). Skywalks cross-power adjacent trunks when they carry power+data (§3.3); wealth-responsive repair only completes once accumulation reaches a component's durability.

**M5 — NPC identities, roles, schedules, business memory** *(10–16h)* — ✅ **DONE**
- Ephemeral citizens spawn with block activity, schedules (AM/PM commutes), despawn on unload (§4.1). Quest/role NPCs get stable identities and can die (not immortal) (§2.2). Businesses retain stock/ownership/reputation/grievance/suspension independent of staffing; reports & clues persist after despawn; stable roles resolvable to individuals retroactively (§2.2).
- Verification: business state survives NPC turnover; clue→role binding resolves even after witness despawn.
- Delivered: `scripts/core/NPCs.gd`, `tests/NPCsTest.gd`. **1568/1568** smoke tests pass (all 7 suites). NPC state is cross-process byte-identical (1.36 MB). §2.1 independent sub-seed ("npcs", per-block) keeps NPC generation from reshuffling geography/architecture/utility. Role resolution matches by occupation, faction, block, and traits. Gang affiliation (faction `gang_0`) covers both gang members *and* ghetto fixers (§2.2) — vehicle attachment is scoped to actual gang members.

### ⚔ Simulation

**M6 — Navigation across 3 layers + pathfinding guarantees** *(12–20h)* — ✅ **DONE**
- Integrated 3-layer graph from Topology+Buildings: basement/tunnel backbone, street/ground floors, elevated skywalks. Nodes = rooms; edges = door adjacency + vertical connectors (stair/elevator) + skywalks + tunnels, each weighted by Euclidean room-center distance. A* with straight-line heuristic (admissible + consistent) ⇒ optimal paths; Dijkstra cross-check confirms optimality.
- Layer transitions via connectors: doors/tunnels/skywalks stay within a floor, so blocking every connector traps each floor (§3.2). Skywalks cross-link upper floors across roads; tunnels cross-link basements to every block hub (§3.1).
- Broken cover/pathways immediately update movement (§3.3): live node/edge blocking — A* avoids blocked rooms and re-routes, or returns null when the graph is genuinely cut; unblocking restores.
- Verification: A* path exists between connected points; cost == Dijkstra optimum; admissible (≥ straight-line); completeness (null iff disconnected); every building interior reachable from its lobby; all basements one component; all skywalks+tunnels valid; layer transitions used; damage re-routes/blocks and unblock restores.
- Delivered: `scripts/core/Nav.gd`, `tests/NavTest.gd`. **1594/1594** smoke tests pass (all 8 suites); nav graph cross-process byte-identical. Deterministic geometry (no RNG). Binary min-heap A* with deterministic tie-break keeps paths reproducible.

**M7 — Awareness, temperature, disposition + group combat coordination** *(10–16h)* — ✅ **DONE**
- Temperature (alertness) rises with threats, decays when safe; disposition (aggression/courage/fear/loyalty) drives response, not temperature alone (§4.2). Low→cover/investigate/help; high→pursue/confront/ram. Sense Motive to read intent. Info exchange needs comms (outages interrupt, radios may work) (§4.2). Group coord: same police/gang/corp cooperate; morale collapses near/below 50%; retreat/floor/surrender to police only (§4.3).
- Verification: disposition baselines per faction (police low-fear/high-loyalty, corp, gang high-aggression, civilians); temperature accumulate/decay; morale state machine (steady→shaken→collapsing→rout) with panic threshold; group morale recalc on reinforcement; retreat/surrender decisions; alliance coordination; determinism (same seed → byte-identical across 2 processes, 202 KB).
- Delivered: `scripts/core/Awareness.gd`, `tests/AwarenessTest.gd`. **1635/1635** smoke tests pass. `read_intent`/`response_for`/`can_communicate` drive the narrative LLM feed (§15.1); disposition is the anchor for Sense Motive and faction-coordination.

**M8 — Combat, HP, armour, cyberware, status effects, cover & suppression** *(16–26h)* — ✅ **DONE**
- Player 3 core HP; NPCs fall in 1–2 hits. Core HP, temporary protection (cyber shield), statuses, unconsciousness and death are distinct authoritative states. Weapon outcome matrix: unarmed/blunt 1 nonlethal, larger blunt 2; knife 1 lethal, sword 2; small arms 1 (50% fatal on down vs KO), long arms 1/2 headshot lethal, heavy 2 (rare critical 3, always lethal on down even through nonlethal armour) (§5.1). Explosions: fixed damage no falloff to people/cars/utilities/cover; heavy hits may chain (§5.1). Single burst = one resolution sequence with weapon-defined size, DoS partial hits and suppressive effects; only heavy weapons degrade physical cover (§5.1). Accuracy factors: weapon proficiency, range, aim, movement, cover, cyberware, skill. Armour tiers 1–5: budget split between expendable absorption points and extra durability; tier 1 has nonlethal-downing conversion but no points; conversion does NOT apply to heavy weapons or deliberate execution of an already-downed target (§5.2). Armour repair kit restores 1 absorption point; cyber repair restores 1 temp-protection point. Statuses: stun/daze stacks to unconsciousness; poison lowers max HP by 1/day (healing blocked until cured, 50/50 death roll at 0 max HP); burn 1 dmg/30s bypassing armour eating structure first, self-extinguish 50%/75%/100% by 60/100/120s, water ends it instantly; electrical 1 dmg/30s bypassing armour hitting cyber first, never stuns (§5.3).
- Verification: full attack-resolution unit tests across every weapon class; down→fatal/KO distributions (small arms ~50%, long arms/heavy 100%, unarmed 0%, tier-1 conversion ~0%); armour absorption ordering (temp→absorb→core), point-by-point consumption, budget splits, nonlethal conversion + execution bypass; each status effect's numeric schedule (poison max-hp sink, burn tick/extinguish timeline, electrical ticks, daze threshold); explosion fixed damage + chain flags; accuracy/cover/suppression directional tests; determinism — a scripted combat sequence is byte-identical across two separate Godot processes (494 KB fingerprint).
- Delivered: `scripts/core/Combat.gd`, `tests/CombatTest.gd`. HP lives in the combat profile (`combat.hp`) as the single authoritative source; `create()` attaches a full profile (armour, weapon, skills, statuses) to every npc in npc_state, so combat mutations are visible to every other module and persist as modified-delta facts (§2.1).

**M9 — Inventory, skills, search, locks & hacking** *(10–16h)* — ✅ DONE (full layer)
- **Universal skill system + resolver (built):** every §6/§9 verb is a `Skills.resolve()` check on an independent "skills" sub-seed (§2.1, same convention as Combat's "combat" sub-seed). Talent values [0,1] (0.5 neutral — matches Combat weapon-skill default); factions/roles get sparse spreads: police alert+searching, gang street-smart, fixer smoother, civilian baseline. Rolls are keyed (skill, actor, context, difficulty, extra) ⇒ order-independent and byte-reproducible across processes; ranks (critical/success/fail/critical_fail) drive crit-success loot & crit-fail noise.
- **Carry (Inventory.gd):** max = (15kg + 2kg/strength-point)·cyberware(20%) + overload(10kg); overcapacity penalty 10% over→10% slower, 100%→immobile (§5.2/§6). Vehicle storage still effectively unlimited (M12).
- **Search (Search.gd):** per container, 0–1 items/room by wealth/tier (loot generated up front, the check reveals it); base 3s −10ms/search-level (floor 0.5s); **access precedes search**; search noise → witness awareness via Stealth; +10s/alerted witness (§6).
- **Stealth (Stealth.gd):** actor-vs-observer detection (awareness × distance); overcapacity betrays you (§6).
- **Locks (Locks.gd):** mechanical (pick/break/power) vs electronic (hack/power); fail-safe locks unlock on power loss unless reinforced; high-sec doors need BOTH bolts; tampering permanently degrades (replace-only, intact reusable); opening sets the access gate that Search checks (§6).
- **Hacking — data/lore (Hacks.gd):** terminals reveal extractable content (tag/tier/value); success unlocks the record, re-hacking yields nothing, a critical surface adds a hidden lore layer. Skillful netrunner extracts far more than an amateur; high stealth masks the intrusion (§6).
- **Hacking — security-device access:** cameras (disarm feed), electronic sec (override), alarms (disarm vs trip on fail). Same `Skills.resolve` key, order-independent; failed tamper logs intrusions.
- **Hacking — utilities control (surgical, per the daisy-chain model):** each block's utilities flow hub→tunnels→buildings along wires carrying power+data+water+heat; cutting a wire kills everything downstream from the source. The verified lever is to strip `"data"` from every link delivering into a block (feeds have no `carries`; severing a hub comp does NOT cut — Utilities `propagate` re-supplies). Result: every data-dependent device in the block (cameras, e-sec, elevators, alarms) goes dark while power-only devices (street lights, HVAC) stay lit — the stealthy netrunner play, not a loud blackout. `hack(..., g)` mutates the caller's Utilities graph and re-propagates; no Utilities.gd change. The cut is tracked as link damage and is **reversible**: `Hacks.repair_block_data(g, block, hours)` (tech crew / safe time, 1.5/h) eats the damage and re-feeds `data` once exhausted — so tamper is a real, repairable wound, not a permanent one.
- **Hacking — intrusion + enforcement response (§6):** repeated tamper intrusions compound on the device; block `network_alert` tiers (quiet→elevated→alert→critical). Once a hub is tampered to alert tier, `Hacks.dispatch_response` fires a response — raises a credible threat on every LE npc present in the block (Awareness → investigate/confront), dispatches a tech-team repair crew, and files an owner report + clue (§2.2) that persists after witnesses despawn.
- **Verification:** `tests/HacksTest.gd` — determinism + registry (sub-seed independent of skills/combat), data/lore extract+critical-hidden+directional, camera/sec/alarm exact outcomes, utilities-control REAL data cut on the graph (camera off, street light on, surgical) + reversible repair (crew/safe-time re-feeds data), intrusion compounding + network_alert aggregate, stealth masking directional, enforcement response (dispatch + tech crew + LE escort + report/clue trail), cross-process byte-identical hack+repair+response. **1794/1794 smoke (baseline 1755 untouched, +39 new); 12 suites.**
- **Follow-ons (not built):** Appraisal XP on first meaningful find, Driving/Medicine/Armour-Repair/Cyberware-Repair skills wired to their verbs, item catalog (items.md: category/tier/name tables), player-entity integration into `Skills.create`, Charisma→M10 economy linkage. Provisional P1 values (§12): talent spreads, 10ms search rate, carry weights.

**M10 — Economy, trade, theft, laundering, delivery vans** *(10–16h)*
- Vendors buy any item; sell 25%→max75% (Charisma), buy 100% (Charisma discount ≤25%); **no same-stall arbitrage** (§7.1). Block supply/demand per category/tier → prices, restock equilibrium; conflict raises weapon/armour demand (§7.1). Legit stock daily; fence stock every 2–3d, fences 10–25%, tier-4/5 1–2 items at 150–250% (§7.1). Item becomes *reported stolen* only via discovery/report or designed event (not omniscience); ledgers link seller; damages persist with slow-fading suspicion, up to 50% surcharge despite Charisma (§7.2). Night delivery van per merchant block once; one theft/night; discovered at dawn even w/o witnesses; looted→reported-stolen (§7.3).
- Verification: arbitrage invariants (no deterministic profit), price convergence, theft-report chain, van schedule + discovery timing.

**M11 — Crime, police, faction response, escalation** *(12–20h)*
- Evidence needs observation/discovery/id/record/report (§8). Fine/restitution for theft; harm scales; murder/repeat→jail; detention can confiscate. Wealth-sensitive patrol/response; accidents, damage, hit-and-runs get attendance (§8). Alarm routing: residential→police; corp HQ→corp sec + possible police; gang→gang; gunfire→police independent of owner routing (§8). Recursive escalation: 1 officer→pair→vehicle→precinct; precinct is stable, patrol ephemeral (§8). Faction influence attenuates w/ distance, may overlap; gang day/night schedule & resource constraints (§8).
- Verification: each crime type routes correctly; escalation ladder steps; faction influence falloff; unloaded-world crime still processes.

**M12 — Vehicles, traffic, repair, incapacitation, ejection** *(12–20h)*
- Signals w/ pedestrian phase; power-failure behaviour; commute-heavy traffic; temp→speed/tailgating/risk (§9.1). Collisions: veh→ped 2d+Stun 50/50 lethal; veh→obstacle 1d+Stun; veh→veh per-occupant 1d+Stun (§9.1). Pursuit: low-temp roadblock/contain, high-temp ram/shoot; in-car shooting (driver 1h, passenger 1/2h, no heavy from ordinary cars); window protection (§9.1). Ownership/carjacking; stolen/wanted = report+id+line-of-sight, not omniscience (§9.2). Durability 4 (civilian)/6 (police/corp/heavy); small-arms ignore panels, non-small-arms rifle +1, heavy +2; repair kit = exactly ONE of (restore 1 body / repair both windows of one side / repaint) (§9.2). 0 durability+engine → explosion schedule; repaint doesn't fix damage/grievance (§9.2). Driver incapacitation → vehicle coasts, may hit things; passenger emergency steer (Driving check vs speed, causes swerve); must relocate to driver seat (§9.3). Jump-from-moving: single Agility roll vs speed, best-of-3 thresholds T1/T2/T3 (Dazed/core-HP→nonlethal→none); braking improves odds (§9.4).
- Verification: every collision matrix row; durability→degradation; repair-kit one-function rule; ejection threshold probabilities; coast-on-driver-down physics.

**M13 — Property, security, upkeep** *(6–10h)*
- Ownership + security levels persist at business/apartment/vehicle scale; installed hardware protects compatible entries; wealth/crime/fear/debt drive installs (§10). Security ladder mechanical→protected windows→e- devices→guards; upkeep/debt pace. Owner transition doesn't wipe commercial grievance (§10). *Player acquisition/leasing/deeds/upkeep/tax/eviction is NOT yet designed (§10) — build the persistence hooks now, defer the economy of ownership to M19.*
- Verification: security tiers apply to right entries; grievance survives ownership change; install/remove integration with M6/M9 locks.

**M14 — Quest grammar, binding, validation, continuity** *(12–20h)*
- Typed quest grammar; prereq checking; target binding to **real generated entities or deterministic binding** (§11). Continuity if quest NPC dies/disappears: essential clues on person/in home/at work/alternative sites; fixer redirects, never blocks (§11). Locators provided (job/clothing/name/address); ask-NPCs for directions/places/markets/HQs (§11). *Objective graph, weights, rewards, fail/recovery, difficulty scaling, systemic validation algorithm NOT yet designed (§12 P0).*
- Verification: every quest references/binds real entities; failure states fall back to a viable alternative; continuity survives NPC death.

### 🧠 Intelligence

**M15 — Integrated narrative LLM (read-only) + quest-contract** *(10–16h, phased)*
- **Context compactor (deterministic):** snapshots only *true, player-visible* facts relevant to a conversation — NPC identity/role/faction, their temperature/disposition (M7), player's local reputation/grievance (M10/M11), recent events on their block, active quests (M14). This small bound is what makes the LLM feel 'in the world' without ever lying about it (§2.3).
- **Runtime:** local dev gateway (:8084) for iteration; ship an embedded quantized small model (llama.cpp-style) for offline play — fits the 'all-math, tiny footprint' ethos and the <1GB target (model is the one optional size cost, excluded from the base build per spec). Template fallback so dialogue works with no model at all.
- **Phased rollout (freshness vs risk):** (a) NPC *reactions/ambient* off world state first — low risk, biggest freshness win, pure flavor. (b) *Quest leads/candidate quests* only once the validation gate (M14/M15 gate) exists. LLM proposes; engine validates existence/reachability/permissions/chronology/effects and binds to real entities; narrative never writes state (§13).
- **Freshness mechanics:** temperature/disposition drive tone (a guarded cop in a rich block is cocky, in a gang block nervous), world facts drive content (mentions a recent robbery, notices the player's wanted level). Same NPC reads differently as the world changes — exactly the 'talk to any NPC, reacts to world state' goal — with zero state-inconsistency risk.
- Verification: compactor outputs only true facts; LLM-generated leads that violate world truth are rejected by the gate in tests; no path lets the LLM mutate HP/inventory/wanted/quest state.

### 🎨 Presentation

**M16 — Rendering, camera, streaming/draw range** *(12–20h)*
- Block streaming in/out, building-internal generation at approach (§2.1), stylized economical graphics, camera + layer culling. *Procedural LOD & exact draw range are P2 (§12) — start with a fixed draw range, expand later.*
- Verification: streamed blocks generate/discard correctly; draw-range transitions; frame renders and reads back.

**M17 — UI, HUD, menus** *(8–14h)*
- HP/status, inventory, comms, map, dialogue/quest UI, search/hack progress bars, vehicle controls overlay.
- Verification: screen-read each HUD state; input (arrow keys via keymap, not `chr()`) resolves correctly.

### 🔧 Integration

**M18 — Cross-module consistency harness** *(12–20h)*
- Wire shared-state channels (power, economy, witnesses, territorial influence, damage) so systems interact through state not scripted outcomes (§1). The "does the whole thing actually cohere" layer.
- Verification: a scripted crisis (gunfire in rich district → power cut → cameras down → police escalation → media) plays out via systems, not scripts.

**M19 — Numeric balancing (P1 open items)** *(10–18h)*
- Speed-vs-Agility ejection thresholds, emergency-steer checks, vehicle 0-dur explosion schedule, cover/armour edge cases, day length & service rates (§12 P1). Also closes M13 ownership economy.
- Verification: balance spreads + playtests against target feel; arbitrage remains impossible.

**M20 — Edge-case test matrix & QA (P2 open items)** *(12–20h)*
- Police/corp/gang dispatch overlap, unloaded-world crime & repairs, poison-unconscious states, lethal vehicle ejection, armour bypass, utility failures, broken streets, quest-critical NPC death (§12 P2).
- Verification: every P2 case runs in an automated matrix and passes.

---

## 4. Total effort & honest framing

- **Sum of midpoints ≈ 290–350 generation-hours** for a *complete, verified* build. That's ~4–5 months of full-time solo work, or many long sessions. No sugarcoating — this is a full commercial-scale immersive-sim, compressed to a stylized 2D scope.
- **What's realistically shipable in phases** (see below) is far more valuable than "everything, never."

## 5. Recommended path: vertical slice first, then layer

**Slice 1 — "Walk in, survive, get paid" (≈120–180h):** M0, M1, M2, M3, M4, M5, M6, M7, M8(combat core), M9, M16(render). Result: a small streamed city block you can walk through three layers, sneak past NPCs, fight with real weapon/armour/status rules, search & pick locks — *playable-and-rough beats rough-and-unplayable.*

Then layer: M10 economy + M11 crime + M12 vehicles → a living district. Then M13/14/15 property/quests/LLM → persistent story. Then M17 UI, M18 integration, M19 balance, M20 QA → polished.

## 6. Open decisions I need from you (only these block fast progress)

1. **Perspective:** 2D top-down (cheapest, fastest to fill the world) vs 2.5D isometric (nicer vertical reads) — or leave for M16 and prototype in plain 2D now?
2. **Scope guardrail:** the spec leaves Property-economy (M13), Quest grammar details (M14), faction strategy (P1), and balancing (P1/P2) *open*. Confirm you're OK building the persistence hooks now and deferring the deep design to the later phases?
3. **First milestone:** start at **M0 + M1** (deterministic scaffold + seed/time/persist)? That's the load-bearing foundation every other module streams off.

---

## 7. Next step (my recommendation)

Start **M0 + M1** now: Godot 4.x project, nearest-neighbor blocky render target, dummy-driver smoke harness, master-seed → derived-seed RNG, in-game clock, and a save/load delta core — all headlessly verified. That gives you a *deterministic, reproducible foundation* before any art or gameplay is layered on, exactly the order this spec rewards (§2.1, §13).

Tell me to go and I'll scaffold it and come back with a runnable deterministic core. ◕‿◕
