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
|| M9 | Inventory, skills, search, locks & hacking | ✅ done | **5061/5061** smoke tests pass (14 suites); universal skills resolver deterministic & order-independent; player-entity integration into `Skills.create()`; Appraisal reveal + Driving/Medicine/Armour-Repair/Cyberware-Repair verbs wired to the resolver (§6); cross-process byte-identical |
|| M10 | Economy: trade pricing, block market, fences, theft, laundering, delivery vans | ✅ done | **1897/1897** smoke tests pass (15 suites); §7.1 Charisma buy/sell with no same-stall arbitrage + supply/demand price factor converging to equilibrium; §7.2 reported-stolen only via discovery + seller ledger + slow-fading suspicion surcharge; §7.3 one van/block/night discovered at dawn; cross-process byte-identical economy trace |
|| M11 | Crime, police, faction response, escalation | ✅ done | **1825/1825** smoke tests pass (13 suites); §8 evidence/routing/escalation ladder + determinism; cross-process byte-identical alarm routing |
|| M11b | Faction strategy: territorial control (§12.3 P1) | ✅ done | **1897/1897** smoke tests pass (14 suites); four drivers (reputation, crime pressure, morale, player interference) expand/retreat/contest; home-field stronghold resolution; contiguous-territory invariant (rivals advance only from adjacent own ground, one coherent hold per faction per block); cross-process byte-identical control matrix |
||| M12 | Vehicles, traffic, repair, incapacitation, ejection (§9) | ✅ done | **1955/1955** smoke tests pass (1 suite); §9.1 collisions (veh→ped 2d+stun 50/50 down, veh→obstacle/veh per-occupant), in-car shooting slots, pursuit temperature, traffic signals; §9.2 durability tiers, panel/window damage (armoured glass ignores small arms), the one-function repair kit, carjacking/stolen-wanted via report+LOS, 0-durability explosion schedule; §9.3 coast + emergency steer; §9.4 jump-from-moving best-of-3 thresholds; occupant HP/Dazed/death/KO flow through the authoritative Combat model; §2.1 independent vehicles sub-seed, cross-process byte-identical driving trace |
||| M13 | Property, security, upkeep (§10) | ✅ done | **1987/1987** smoke tests pass (1 suite); ownership + security persist at business/apartment/vehicle scale; security ladder mechanical→protected windows→electronic→guard installed from district wealth/crime/fear drivers (corporate floor = at least electronic); installed hardware protects only compatible entries (mechanical=door, windows=window, electronic=both, guard=premise); debt ceiling gates upgrades and accrues upkeep; owner transition preserves commercial grievance (§10); §2.1 independent 'property' sub-seed, byte-identical across two fresh creates AND across two Godot processes (fnv1a-32 2965432563) ||
|||| M14 | Quests, information, discovery | ✅ done | **5044/5044** smoke tests pass (18 suites); §11.126 typed grammar (giver + typed objective + locator + clue sites) from real entities; §11.126/§13.151 deterministic target binding to a real NPC/business/block or a supported world-state fallback; §11.127 continuity — `ensure_continuity()` rebuilds clue sites onto surviving blocks and the fixer redirects, never blocks; §11.128 `ask_for_directions` resolves persons/places/markets/precincts/HQs with knowledge-weighted quality; §2.1 independent 'quests' sub-seed, cross-process byte-identical quest trace (fnv1a-32 1979771206) ||
|||| M15 | Quest/narrative framework + narrative LLM (read-only) + **M15 addendum — quest givers** | ✅ done | **5148/5148** smoke tests pass (20 suites); §15 context compactor snapshots only true player-visible facts; runtime local gateway :8084; phased rollout (ambient reactions → validated quest leads); the addendum builds `scripts/core/OrgGoals.gd`: ONE quest giver per **(block, goal-archetype)** from that archetype's present NPCs on a **modified percentile** (baseline 0.50). Four archetypes: **org** (police/corp/gang reps — HQ presence + distance matter), **vendor** (owners — market traffic bonus), **fixer**, and **civilian** (residents/workers — need scales inversely with block wealth, so a cold apartment in a poor block reaches for a solution). `type_of()` classifies role→archetype; `derive_goals(giver_type, wealth, temp)` is pure and deterministic: goals = the archetype's WHAT (vendors get-rich/build-franchise, fixers make-money/become-top, civilians improve-living/stay-safe), methods coloured by temperature (high→aggressive, low→soft) and ambition tiered street/mid/high by block wealth. Vendors/fixers/civilians are now first-class task sources, not just org reps, and an org rep + a vendor/fixer/civilian can share one block. Surfaced to the narrative layer via compactor `givers`/`target_goals` + `_template` goal flavour. Verified `tests/OrgGoalsTest.gd` (42 assertions); cross-process byte-identical.
|||| M16 | Rendering, camera, streaming/draw range | ✅ done | **5148/5148** smoke tests pass (20 suites); `scripts/core/Renderer.gd` is a thin reader over Topology (§13): `player_block` (nearest), `draw_range` (sorted centre-to-centre by distance), `update` streaming engine that loads blocks on approach / unloads them at the edge and generates interiors on a wider APPROACH frontier (cumulative, never un-built) — §2.1; `on_screen` camera cull + `cull_layer` active-floor culling; fixed draw/approach radii (§16: exact LOD is P2). Verified `tests/RendererTest.gd` (18 assertions: player-block nearest, draw-radius bound, distance ordering, monotonic radius, load/unload/generation-cumulative, camera on/off-screen, layer cull subset, cross-process byte-identical streaming trajectory).

||||| M18 | Cross-module consistency harness | ✅ done | **5226/5226** smoke tests pass (22 suites); `scripts/core/Integration.gd` — the "does the whole thing actually cohere" harness (§1). `build_world(seed)` assembles ONE authoritative world through Topology→NPCs→Buildings→Utilities→Awareness→Crime→Combat→FactionStrategy (each derives its own independent sub-seed from the master, so nothing reshuffles anything). `crisis(world, block=-1)` drives a full cascade and returns only values READ BACK OUT OF MODULE STATE: (1) a gunfire registers with evidence → routes `violence_police` → escalates (vehicle/precinct) → composes real response units; (2) a single utility strike cuts the block's supply links (feed+backbone, NOT the downstream trunks) so the hub isolates → cameras go dark + recording evidence vanishes + cell comms drop while radios stay up — observed by Crime, Awareness and the HUD simultaneously; (3) a cop's temperature rises → disposition selects an active response (not `calm`); (4) the unresolved crime presses official control (pressure==severity); (5) Combat downs a target through the authoritative model, and M17's `UIState.hud_snapshot` reflects the downed member. `_pick_block` picks the richest police-influenced camera block. Deterministic (Arrays iterated in order, lists sorted before compare); partial-state safe (empty-npc world returns a well-formed report). Verified `tests/IntegrationTest.gd` (27 assertions incl. a HUD tie-in, an untouched-control case, and empty-npc integrity); cross-process byte-identical.
||||| M17 | UI, HUD, menus | ✅ done | **5199/5199** smoke tests pass (21 suites); `scripts/core/UIState.gd` — pure HUD-state projection (`build(world)` → status/inventory/comms/map/quest/dialogue/progress/vehicle/clock panels, `resolve_key`/`menu_nav`/`menu_select`/`fingerprint`); status HP reads the authoritative `Combat.gd` profile, inventory uses `Inventory.gd` carry math, quest filters the `Quests.gd` grammar, progress bars read real `Search.gd.search_time` + `Hacks.gd` device security/alert tier, vehicle overlay reads `Vehicles.gd`. `scripts/core/HUD.gd` — Node2D presentation half consuming the projection, routing Godot input through the keymap (never `chr()`); Godot 4.7 `Key.KEY_*` form baked in. Verified `tests/UIStateTest.gd` (49 assertions: every panel data source, cursor both-bound clamp, search/hack bar math, vehicle overlay, input resolution incl. empty/`{}` guards, partial-state safety, cross-process byte-identical HUD). `Search.gd` gains shared `search_time()`. Cross-process byte-identical.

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
M15 LLM contract ◀── M14 Quest grammar ──▶ M16 Rendering ✓ / M17 UI ✓ / M18 Integration ✓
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
- **Search (Search.gd):** per container, 0–1 items/room by wealth/tier (loot generated up front, the check reveals it); base 3s −10ms/search-level (floor 0.5s); **access precedes search**; search noise → witness awareness via Stealth; +10s/alerted witness (§6). Optional Appraisal reveal (`search(..., reveal_appraisal=true)` / `Search.appraise`) surfaces item quality, local price trend ("stable"/"hot") and a restricted-stolen flag via an Appraisal skill check (§6); world facts are fixed on the skills sub-seed so they're independent of who appraises.
- **Stealth (Stealth.gd):** actor-vs-observer detection (awareness × distance); overcapacity betrays you (§6).
- **Locks (Locks.gd):** mechanical (pick/break/power) vs electronic (hack/power); fail-safe locks unlock on power loss unless reinforced; high-sec doors need BOTH bolts; tampering permanently degrades (replace-only, intact reusable); opening sets the access gate that Search checks (§6).
- **Hacking — data/lore (Hacks.gd):** terminals reveal extractable content (tag/tier/value); success unlocks the record, re-hacking yields nothing, a critical surface adds a hidden lore layer. Skillful netrunner extracts far more than an amateur; high stealth masks the intrusion (§6).
- **Hacking — security-device access:** cameras (disarm feed), electronic sec (override), alarms (disarm vs trip on fail). Same `Skills.resolve` key, order-independent; failed tamper logs intrusions.
- **Hacking — utilities control (surgical, per the daisy-chain model):** each block's utilities flow hub→tunnels→buildings along wires carrying power+data+water+heat; cutting a wire kills everything downstream from the source. The verified lever is to strip `"data"` from every link delivering into a block (feeds have no `carries`; severing a hub comp does NOT cut — Utilities `propagate` re-supplies). Result: every data-dependent device in the block (cameras, e-sec, elevators, alarms) goes dark while power-only devices (street lights, HVAC) stay lit — the stealthy netrunner play, not a loud blackout. `hack(..., g)` mutates the caller's Utilities graph and re-propagates; no Utilities.gd change. The cut is tracked as link damage and is **reversible**: `Hacks.repair_block_data(g, block, hours)` (tech crew / safe time, 1.5/h) eats the damage and re-feeds `data` once exhausted — so tamper is a real, repairable wound, not a permanent one.
- **Hacking — intrusion + enforcement response (§6):** repeated tamper intrusions compound on the device; block `network_alert` tiers (quiet→elevated→alert→critical). Once a hub is tampered to alert tier, `Hacks.dispatch_response` fires a response — raises a credible threat on every LE npc present in the block (Awareness → investigate/confront), dispatches a tech-team repair crew, and files an owner report + clue (§2.2) that persists after witnesses despawn.
- **Verification:** `tests/HacksTest.gd` — determinism + registry (sub-seed independent of skills/combat), data/lore extract+critical-hidden+directional, camera/sec/alarm exact outcomes, utilities-control REAL data cut on the graph (camera off, street light on, surgical) + reversible repair (crew/safe-time re-feeds data), intrusion compounding + network_alert aggregate, stealth masking directional, enforcement response (dispatch + tech crew + LE escort + report/clue trail), cross-process byte-identical hack+repair+response. **1794/1794 smoke (baseline 1755 untouched, +39 new); 12 suites.**
- **Follow-ons (not built):** Appraisal XP on first meaningful find (needs an XP store), item catalog (items.md: category/tier/name tables), full Charisma→M10 economy linkage. Provisional P1 values (§12): talent spreads, 10ms search rate, carry weights.

**Skills verb-wiring completion (this session):** Appraisal verb wired (Search.appraise + `search(reveal_appraisal=true)`): reveals quality / local price trend / restricted-stolen via an Appraisal check; world facts fixed on the skills sub-seed. Driving verb: `Vehicles._steer` routes through the resolver when a skills context {seed, talents} is supplied, else keeps the legacy Vehicles roll. Medicine/Armour-Repair/Cyberware-Repair verbs: `Combat.kit_time` reduces kit time by talent (reduced = base·(1−0.5·talent), floor 0.25×base) per §6 ("reduce time, not per-kit quantity"). Player-entity integration: `Skills.create(city, npc_state, player=null)` attaches a talent profile to the player (flat overrides or a full entity dict). **5061/5061** smoke (baseline 5044 untouched, +17 new), 14 suites, cross-process byte-identical.

**M10 — Economy, trade, theft, laundering, delivery vans** *(10–16h)*
- Vendors buy any item; sell 25%→max75% (Charisma), buy 100% (Charisma discount ≤25%); **no same-stall arbitrage** (§7.1). Block supply/demand per category/tier → prices, restock equilibrium; conflict raises weapon/armour demand (§7.1). Legit stock daily; fence stock every 2–3d, fences 10–25%, tier-4/5 1–2 items at 150–250% (§7.1). Item becomes *reported stolen* only via discovery/report or designed event (not omniscience); ledgers link seller; damages persist with slow-fading suspicion, up to 50% surcharge despite Charisma (§7.2). Night delivery van per merchant block once; one theft/night; discovered at dawn even w/o witnesses; looted→reported-stolen (§7.3).
- Verification: arbitrage invariants (no deterministic profit), price convergence, theft-report chain, van schedule + discovery timing.

**M11 — Crime, police, faction response, escalation** *(12–20h)*
- Evidence needs observation/discovery/id/record/report (§8). Fine/restitution for theft; harm scales; murder/repeat→jail; detention can confiscate. Wealth-sensitive patrol/response; accidents, damage, hit-and-runs get attendance (§8). Alarm routing: residential→police; corp HQ→corp sec + possible police; gang→gang; gunfire→police independent of owner routing (§8). Recursive escalation: 1 officer→pair→vehicle→precinct; precinct is stable, patrol ephemeral (§8). Faction influence attenuates w/ distance, may overlap; gang day/night schedule & resource constraints (§8).
|- Verification: each crime type routes correctly; escalation ladder steps; faction influence falloff; unloaded-world crime still processes.

**M11b — Faction strategy: territorial control (§12.3 P1)** *(12–18h)*
- **Influence score + expansion/retreat ticks:** a faction's control of a block starts from Topology's distance-attenuated influence and is then dynamic. Strongholds (control ≥ EXPAND_SRC) push into genuinely empty neighbours; thin presence (< RETREAT) evaporates. Each faction acts on an interleaved PACING cadence.
- **Territory contest/war resolution (§12.3):** when 2+ factions hold a block it is "contested"; resolved on a CONTEST_RATE cadence (not every tick). A faction whose HQ sits on the block is the home-field owner and wins decisively, expelling challengers below the contest threshold; evenly-matched blocks get a mild nudge. Tight gang clusters (three gangs on adjacent HQs) each collapse to their home faction and the map converges to a stable equilibrium.
- **Contiguous territory (§12.3):** a faction may only hold a block reachable from its own HQ through blocks it holds (the held core) plus one outer frontier ring where expansion lands. Every tick (and at create) control is pruned outside that set, so a rival gang can never appear on a far block seeded by distance-attenuated influence — rivals only advance in from adjacent own territory, and a faction's hold on any block is single and coherent.
- **Four drivers of control:** (1) neighbourhood *reputation* (±standing, clamped [-1,1]) grows/erodes a faction's hold; (2) *public order* — unresolved crime pressure erodes official (police/corp) control and lifts gangs only where official presence is weak (§8); (3) *faction morale* (§4.3) — a demoralised group (rout/collapsing) loses ground; (4) *player interference* — a direct control shift, recorded in faction memory with a reason.
- **Asset capture + faction memory + prestige (§12.3):** the holding faction "captures" the block's market/landmark/HQ marker; memory tracks contests won, blocks lost/gained and player events; prestige = blocks currently held.
- **Determinism:** the "faction" sub-seed is independent (§2.1); every driver is a pure function of world state; a scripted tick sequence is byte-identical across two separate Godot processes (verified by md5).
- Verification: **1897/1897** smoke tests (14 suites); baseline==Topology influence + attenuation, home-field cluster resolution, each of the four drivers moves control in the predicted direction, expansion into empty ground, retreat of thin presence, contiguous-territory invariant (no isolated holds, rival advances only from adjacent own ground), asset capture/prestige metadata, determinism + cross-process byte-identical control matrix.

**M12 — Vehicles, traffic, repair, incapacitation, ejection** *(12–20h)* — ✅ **DONE**
- Signals w/ pedestrian phase; commute-heavy traffic; temp→speed/tailgating/risk (§9.1). Collisions: veh→ped 2d+Stun 50/50 lethal-vs-KO (even with armour); veh→obstacle 1d+Stun to driver+every occupant; veh→veh per-occupant 1d+Stun to BOTH cars (§9.1). Pursuit: low-temp roadblock/contain, high-temp ram/shoot; in-car shooting (driver one-handed only, passenger one- or two-handed, no heavy from ordinary vehicles); window protection — ordinary windows shatter from anything, armoured glass ignores small-arms only (§9.1). Ownership/carjacking (occupied forcible takeover); stolen/wanted = report/identification+line-of-sight, not omniscience (§9.2). Durability tiers 4 (civilian/gang)/6 (police/corp/heavy); small-arms ignore panels, non-small-arms rifle +1, heavy +2; repair kit = exactly ONE of (restore 1 body / repair both windows of one side / repaint) — repaint clears stolen/wanted *appearance* only, never damage or grievance (§9.2 + §13). 0 durability+engine → explosion schedule (heavy blast 2 lethal, 30s intervals, increasing prob); engine-off prevents; cannot restart below 1 durability (§9.2). Driver incapacitation → vehicle coasts (drag), passenger emergency steer (Driving check vs speed → swerve) (§9.3). Jump-from-moving: single Agility roll, best-of-3 cumulative thresholds T1/T2/T3 (Dazed/core-HP→nonlethal→none); braking improves odds (§9.4).
- Delivered: `scripts/core/Vehicles.gd`, `tests/VehiclesTest.gd`. **1955/1955** smoke tests (1 suite); every collision matrix row; durability degradation + panel/window rules; repair-kit one-function rule incl. repaint-doesn't-fix-grievance; armoured-glass-vs-small-arms; ejection best-of-3 outcome table + threshold ordering; steer/coast physics; explosion schedule reaching 100% by 120s; carjacking/stolen-wanted transitions; §2.1 independent vehicles sub-seed; occupant HP/Dazed/death/KO flow through the authoritative **Combat** model (§13 — same core-HP, Dazed, death/KO, armour-bypass rules); cross-process byte-identical driving trace (fnv1a-32 fingerprint matched across two Godot processes).

**M13 — Property, security, upkeep** *(6–10h)* — ✅ **DONE**
- Ownership + security levels persist at business/apartment/vehicle scale; installed hardware protects compatible entries; wealth/crime/fear/debt drive installs (§10). Security ladder mechanical→protected windows→e- devices→guards; upkeep/debt pace. Owner transition doesn't wipe commercial grievance (§10). *Player acquisition/leasing/deeds/upkeep/tax/eviction is NOT yet designed (§10) — build the persistence hooks now, defer the economy of ownership to M19.*
- Delivered: `scripts/core/Property.gd`, `tests/PropertyTest.gd` (32 assertions). **1987/1987** smoke tests (1 suite); `Property.create(city, npc_state)` builds a registry of every business (owner + live grievance/suspicion read from the business dict), every residential bedroom, and every vehicle (`veh_*`, `biz_*`, `unit_*` ids); the security ladder (mechanical→protected_windows→electronic→guard) is installed per block from the wealth/crime/fear drivers with a corporate floor of at least electronic; installed hardware protects only compatible entries (mechanical=door, windows=window, electronic=both, guard=whole premise, via boolean `tiers` + `_entry_types`); `install_hardware` is debt-gated (`DEBT_CEILING`) and `accrue_upkeep` compounds recurring cost into debt; `transfer_ownership` keeps commercial grievance; `over_debt_ceiling` matches the install gate (`>=`). §2.1 independent 'property' sub-seed derived from the world seed, byte-identical across two fresh creates AND two Godot processes (fnv1a-32 2965432563). P1 provisional costs/upkeep/ceiling marked for the M19 economy to re-tune.
- Verification: security tiers apply to right entries; grievance survives ownership change; install/remove integration with M6/M9 locks.

**M14 — Quests, information & discovery** *(12–20h)* — ✅ **DONE**
- Typed quest grammar (§11.126): a quest = a **giver** + a **typed objective** (locate / retrieve / deliver / investigate / neutralize / escort — one typed objective per quest; not yet a dependency graph) + a **locator** (§11.128) + **clue sites** (§11.127). Origins map to real sources: fixer requests (§9.1), businesses (§11.126), faction activity (police/corp/gang roles), and world problems (a reported crime on a block → an investigation). Each origin builds a locator from its real giver (job, clothing, known location, name, address).
- **Deterministic target binding** (§11.126 / §13.151): every objective's descriptor is bound to a *real generated entity* (a live NPC, a business, or a block that exists) — or an explicitly-supported **world-state fallback** so the player is never stranded. `_finish()` = bind → attach clue sites → validate (locators complete, objective binds to a real entity or fallback, ≥1 valid clue site); unbindable quests are discarded before entering the list.
- **Continuity** (§11.127): a quest survives the quest-giver/target dying, disappearing or changing location. `ensure_continuity()` rebuilds clue sites (in_home / at_work / alternative, all on *existing* blocks) onto surviving entities and records a fallback location; the fixer **redirects, never blocks** — a redirected quest still validates.
- **Locators & ask_for_directions** (§11.128): `ask_for_directions(city, npc_state, asker_block, query)` resolves relevant persons, places, the market/bazaar, police precincts, faction HQs and local hints near an asker; response quality is **knowledge-weighted by the asker's block wealth**.
- Deferred per spec (§11.129 / §12 P0): objective dependency grammar, selection weights, rewards, fail/recovery contracts, difficulty scaling, and a systemic validation algorithm across many quests — not yet designed.
- Verification: every generated quest references/binds a real entity or a supported fallback; all clue sites resolve to existing blocks; continuity survives NPC death (redirect → still validates); ask_for_directions finds market/precinct/HQ/person/place with a [0,1] quality.
- Delivered: `scripts/core/Quests.gd`, `tests/QuestsTest.gd`. **5044/5044** smoke tests pass (18 suites; +44 QuestsTest assertions); §2.1 independent "quests" sub-seed (stable across two creates, independent of the master seed); **cross-process byte-identical quest trace** (fnv1a-32 1979771206 across two Godot processes).

### 🧠 Intelligence

**M15 — Integrated narrative LLM (read-only) + quest-contract** *(10–16h, phased)*
- **Context compactor (deterministic):** snapshots only *true, player-visible* facts relevant to a conversation — NPC identity/role/faction, their temperature/disposition (M7), player's local reputation/grievance (M10/M11), recent events on their block, active quests (M14). This small bound is what makes the LLM feel 'in the world' without ever lying about it (§2.3).
- **Runtime:** local dev gateway (:8084) for iteration; ship an embedded quantized small model (llama.cpp-style) for offline play — fits the 'all-math, tiny footprint' ethos and the <1GB target (model is the one optional size cost, excluded from the base build per spec). Template fallback so dialogue works with no model at all.
- **Phased rollout (freshness vs risk):** (a) NPC *reactions/ambient* off world state first — low risk, biggest freshness win, pure flavor. (b) *Quest leads/candidate quests* only once the validation gate (M14/M15 gate) exists. LLM proposes; engine validates existence/reachability/permissions/chronology/effects and binds to real entities; narrative never writes state (§13).
- **Freshness mechanics:** temperature/disposition drive tone (a guarded cop in a rich block is cocky, in a gang block nervous), world facts drive content (mentions a recent robbery, notices the player's wanted level). Same NPC reads differently as the world changes — exactly the 'talk to any NPC, reacts to world state' goal — with zero state-inconsistency risk.
|- Verification: compactor outputs only true facts; LLM-generated leads that violate world truth are rejected by the gate in tests; no path lets the LLM mutate HP/inventory/wanted/quest state.

**M15 addendum — org-driven quest givers** *(goal-bounded systemic quests)* — ✅ **DONE**
- `scripts/core/OrgGoals.gd` assigns ONE quest giver per **(block, goal-archetype)** from that archetype's present NPCs on a **modified percentile** (baseline 0.50, each term clamped before summing). Four archetypes, each weighting the block by what it stands to gain:
  - **org** (faction rep: police/corp/gang) — `(temp − 0.5)·0.40 + wealth·0.15 + 0.25` if the org's HQ is here `+ (1 − dist)·0.20`. A faction HQ on a low-wealth block with a hot NPC ⇒ percentile ≈ 1.0 ⇒ near-certain giver.
  - **vendor** (business owner) — `+wealth·0.15 + 0.15` if the block has a market (traffic = customers).
  - **fixer** — `+wealth·0.15` (illicit volume tracks affluence).
  - **civilian** — wealth term flips to **need** `(1 − wealth)·0.20`: the poorer the block, the more they reach for a solution (heat in a frozen apartment is a poor-block concern).
  Classify by `type_of()` (role→archetype: owner→vendor, fixer→fixer, police officer→police, corporate security→corp, gang member→its gang id, else civilian). A single (block, archetype) yields at most one giver, the hottest candidate. Vendors/fixers/civilians are now first-class task sources, not just org reps.
- **Goal derivation** (`derive_goals(giver_type, wealth, temp)` — pure, deterministic): goals = the archetype's WHAT (`ARCH_GOALS`: police maintain-order/protect-civilians; corps make-money/gain-influence; gangs make-money/weaken-corps/resist-police; vendors get-rich/build-franchise; fixers make-money/become-top-fixer; civilians improve-living/stay-safe); methods = the archetype's HOW coloured by temperature band (≥0.65 aggressive, ≤0.35 soft, else mixed) from `ARCH_METHODS`; ambition TIER = street/mid/high from wealth, cumulatively caps how many/broad the methods may be. A low-temp corpo climbs the ladder with softer methods (cut water apt-by-apt); a high-temp corpo assassinate a rival. A high-temp vendor buys out rivals; a low-temp vendor negotiates. A high-temp civilian confronts the owner; a low-temp civilian pools money for a heater.
- **Narrative wiring (§15/B):** the compactor now surfaces true goal facts under `givers` (per block + road-neighbours) and `target_goals`; `NarrativeLLM._template` roots the pitch in the target's org goal + method when the target is a giver. The LLM weaves plausible quests from this grounded context — never fabricating world state (§13).
- Verified `tests/OrgGoalsTest.gd` (42 assertions across goal-archetype classification, per-archetype goal derivation purity, org-goal & vendor/fixer/civilian vocab appropriateness, per-archetype percentile modifiers incl. vendor market bonus & civilian need bias, one-per-(block,archetype), org+non-org coexistence on a block, hottest-NPC-wins, determinism, compactor+template integration). Suite included in SmokeMainLoop; full run **5130/5130, 0 failed, cross-process byte-identical**.

### 🎨 Presentation

**M16 — Rendering, camera, streaming/draw range** *(12–20h)* — ✅ **DONE**
- `scripts/core/Renderer.gd` — thin reader over Topology (§13); pure/deterministic, no RNG. `player_block` (nearest block to world pos), `draw_range` (blocks within radius, sorted centre-to-centre by distance then id for deterministic load order), `update` streaming engine: loads blocks on approach, unloads at the edge, and generates interiors on a wider **APPROACH** frontier (cumulative — approach never un-generates). `on_screen` camera cull (within view radius) + `cull_layer` active-floor culling (basement/ground/skywork). Fixed DRAW_RADIUS=3 / APPROACH_RADIUS=4 block units (§16: procedural LOD & exact draw range are P2 — start with a fixed draw range, expand later). The actual 2D-isometric draw (economical coloured rects by wealth/zoning) is a separate node consuming these sets.
- Verification: `tests/RendererTest.gd` (18 assertions) — player-block nearest, draw-radius bound + non-decreasing distance ordering, monotonic with radius, streaming load/unload + cumulative generation, camera on/off-screen, layer-cull subset, and cross-process byte-identical streaming trajectory. Full smoke **5148/5148**, byte-identical across two Godot processes.

**M17 — UI, HUD, menus** *(8–14h)* — ✅ **DONE**
- `scripts/core/UIState.gd` — pure HUD-state projection of a `world` dict. `build(world)` yields typed panels: **status** (HP/armor/heat/money/speed-penalty/skills, HP read from the authoritative `Combat.gd` profile), **inventory** (weight/max_carry/load_ratio/overweight/immobilized via `Inventory.gd` carry math), **comms** (entries + unread), **map** (player block + all blocks sorted by distance, hq/landmark fields), **quest** (active list filtered from `Quests.gd` grammar + selected detail/clue blocks), **dialogue** (speaker/text/options with cursor clamped to `[0,count-1]`), **progress** (search bar from `Search.gd.search_time`; hack bar from real `Hacks.gd` device security + `network_alert` tier), **vehicle** overlay (speed/durability_ratio/windows/engine/stolen), **clock** (`GameClock.gd`), plus `selected_panel`, `resolve_key`, `menu_nav`, `menu_select`, `fingerprint`.
- `scripts/core/HUD.gd` — the *presentation* half (like `RenderView.gd`): a `Node2D` that consumes `UIState.build()` and paints each panel as a ratio-encoded bar; routes Godot input through `UIState.resolve_key` (keymap → semantic action, never `chr()`). No RNG, no world mutation.
- Input gotcha honoured: movement AND menu arrows resolve through the `KEYMAP` dict; selection clamps on **both** bounds so it can't escape the page. Godot 4.7 gotcha baked in: key constants are `Key.KEY_UP`/`Key.KEY_W`/… (the `K_*` globals and bare `Key.UP` are gone in 4.7).
- Verification: `tests/UIStateTest.gd` (49 assertions) — every panel's data source, the cursor clamp, the search/hack bar math, the vehicle overlay, `resolve_key`/`menu_nav`/`menu_select` (incl. both-bound clamp + empty/`{}` guards), partial-state safety (`build({})` never crashes), and cross-process byte-identical HUD. `Search.gd` gains a shared `search_time()` (single source of truth with the progress bar). Full smoke **5199/5199**, byte-identical across two Godot processes.

### 🔧 Integration

**M18 — Cross-module consistency harness** *(12–20h)* — ✅ **DONE**
- `scripts/core/Integration.gd` — the "does the whole thing actually cohere" harness (§1). `build_world(seed)` assembles ONE authoritative world through Topology→NPCs→Buildings→Utilities→Awareness→Crime→Combat→FactionStrategy, each deriving its own independent sub-seed from the master so nothing reshuffles anything. `crisis(world, block=-1)` drives a full cascade and returns only values READ BACK OUT OF MODULE STATE: (1) a gunfire registers with evidence → routes `violence_police` → escalates (vehicle/precinct) → composes response units; (2) a single utility strike cuts the block's supply links (feed+backbone, NOT the downstream trunks) so the hub isolates → cameras go dark + recording evidence vanishes + cell comms drop while radios stay up — observed by Crime, Awareness and the HUD at once; (3) a cop's temperature rises → disposition selects an active response (not `calm`); (4) the unresolved crime presses official control (pressure == severity); (5) Combat downs a target through the authoritative model and M17's `UIState.hud_snapshot` reflects the downed member. `_pick_block` picks the richest police-influenced camera block. Deterministic (Arrays iterated in order, lists sorted before compare); partial-state safe (empty-npc world still returns a well-formed report).
- Verification: a scripted crisis (gunfire in a rich district → power cut → cameras down → police escalation) plays out via systems, not scripts. Verified `tests/IntegrationTest.gd` (27 assertions incl. a HUD tie-in, an untouched-control case, and empty-npc integrity). Full smoke **5226/5226**, byte-identical across two Godot processes.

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

Then layer: M10 economy + M11 crime + M12 vehicles → a living district. Then M13/14/15 property/quests/LLM → persistent story. M16 rendering + M17 UI/HUD done. Then M18 integration, M19 balance, M20 QA → polished.

## 6. Decisions (resolved) — these no longer block progress

1. ✅ **Perspective: 2D top-down**, tested first (cheapest to fill the world, simplest projection to verify headlessly; isometric reserved for polish later). Gates only the *presentation* of M16's draw node and M17's HUD — the streaming/camera core (§2.1) is perspective-agnostic and already done.
2. ✅ **Scope guardrail accepted:** persistence hooks built now, deep economy/quest/faction design deferred to P1/P2.
3. ✅ **First milestone started** at M0 + M1 and has since run through **M18** (topology → rendering/streaming → UI/HUD → cross-module integration).

## 7. Next step (my recommendation)

Start **M19 Numeric balancing** next (10–18h): with M18 proving the systems cohere through shared state, tune the open P1 numbers (§12) against the feel target — speed-vs-Agility ejection thresholds, emergency-steer checks, vehicle 0-durability explosion schedule, cover/armour edge cases, day length & service rates — and close the M13 ownership economy (player acquisition/leasing/deeds/upkeep/tax/eviction, deferred from M13). Verification: balance spreads + playtests against target feel; arbitrage remains impossible; the M18 crisis still resolves deterministically.

Tell me to go and I'll scaffold it. ◕‿◕
