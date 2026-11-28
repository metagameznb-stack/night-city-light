# NIGHT CITY LIGHT — Design Documentation

*Single consolidated reference for the deterministic core. Organised by the
canonical architecture sections (Foundation → Generation → Simulation →
Intelligence → Presentation → Integration). Each entry covers: what the module
is, which spec § it implements, the data model it owns, the key rules/invariants,
how it is called, and how it is verified.*

> This file **consolidates** the per-module knowledge that was previously split
> across `README.md` (module one-liners + footguns), `../PLAN.md` (build plan +
> verification), and the top-of-file docstrings in each `scripts/core/*.gd`.
> The code comments themselves are the source of truth at runtime; this doc is
> the human-readable map. If they disagree, read the code.

---

## 0. How to read this

- **Static / functional core.** Every logic module is a set of `static func`s on
  a script resource that is `load()`-ed and called as `load("res://..").fn(...)`.
  There is no `class_name`, no instance, no autoload for the simulation — the state
  is an ordinary `Dictionary`. This is what makes the whole sim verifiable
  headlessly and swappable behind any renderer.
- **Authoritative state.** `WorldState.gd` is the only writer of canonical state;
  the persistence layer records *changes* as categorized deltas (§2.1). Read-only
  consumers (the narrative LLM) get an isolated `snapshot()` copy and never mutate.
- **Determinism.** Same master seed → identical derived seeds (§2.1) → identical
  PRNG stream → byte-identical output across separate Godot processes. 32-bit
  hashing (`Hashing.gd`) + xorshift PRNG (`RNG.gd`) keep every arithmetic result
  inside Godot's signed i64 with no overflow.
- **The renderer never writes.** `Renderer`/`RenderView`/`UIState`/`HUD`/`Visibility`
  are pure readers/projections of the state above. A future 3D port rewrites only
  presentation, never mechanics.

The full determinism, authoritative-state and storage conventions are in
`README.md` "Design notes"; the Godot-4.7 footguns that shaped every module are
in `README.md` "footguns". Both are quoted at the bottom of this file.

---

## §0 · FOUNDATION

### M0 — Godot scaffold + headless harness — `Boot.gd`
- **Spec:** §0 project config (Godot 4.3 target, nearest-neighbour pixel filter, GL compat).
- **Role:** game entry point. Loads `scenes/main.tscn`, which prints a **seeded world
  fingerprint** so any playthrough is reproducible and debuggable.
- **State:** none — it is the door into the seeded world.

### M1 — Determinism core: seeds, time, persistence
The four foundational services that every other module builds on.

**SeedBank.gd** — master seed → derived per-subsystem seeds (§2.1).
- **Spec:** §2.1 independent derived seeds (geography / architecture / interior /
  loot / npcs / economy / events / combat / skills / faction / property / quests…).
- **Data model:** `derive(master_seed, name)` → a stable per-subsystem seed. Each
  subsystem reads its *own* sub-seed so changing one never reshuffles unrelated
  content (e.g. generating NPCs must not re-derive the geography).
- **Why:** the independence guarantee is the whole determinism contract — the
  reason a fight, a search or a crime can mutate the world without corrupting the
  city.

**RNG.gd / Hashing.gd** — deterministic PRNG stream + FNV-1a32 hashing.
- **RNG:** functional state `{"state": int}`; a pure function of (seed, step) so the
  stream is reproducible.
- **Hashing:** 32-bit FNV-1a32 + xorshift32 — chosen so hashing/division can never
  overflow Godot's signed i64 (the reason all seeds/fingerprints are 32-bit).

**GameClock.gd** — deterministic in-game time.
- **Data model:** `{"secs": int}` = total game-seconds since day 1 00:00.
- **Key rule:** advancing time is pure addition, so **offscreen / out-of-range
  advance is trivially consistent** (§3.3, §4.1) — a block you aren't watching still
  ages exactly as if you were. All constants are tunables (balance, P1).

**WorldState.gd** — authoritative state store.
- **Data model:** a `Dictionary` of `section → data`, addressed with **dotted paths**
  via `write()`/`read()`; `snapshot()` hands an isolated deep copy to read-only
  consumers.
- **Invariant:** the engine is the *only* writer; nothing external mutates state
  directly. This is what lets persistence record deltas and the narrative never lie.

**Persistence.gd** — save/load with a categorized delta log (§2.1).
- **Data model:** `{"base": Dictionary, "deltas": Array}`. Categories: **GENERATED,
  OBSERVED, MODIFIED, QUEST_BOUND**.
- **Key rule:** store permanent structures + meaningful *changes*, not every citizen.
  The delta log makes incremental saves tiny. `normalize()` rewrites whole-valued
  floats back to ints on load so a reloaded world `==` the in-memory one (JSON turns
  every number into a float — §34/§35 footguns).

**Noise.gd** — deterministic value-noise helper (used by Topology for wealth/zoning
gradients and landmark placement). Pure, seed-derived, no mutable state.

> **Verified:** M1 → DetTest, ClockTest, PersistTest (§2.1 seed independence, §4.1
> offscreen time consistency, save/load round-trip + delta categories).

---

## §1 · GENERATION

### M2 — City topology — `Topology.gd` + `Noise.gd`
- **Spec:** §3.1 (§8 district wealth, §8 faction influence).
- **Role:** builds the compact city metadata a game needs at init — road grid +
  intersections (4 traversable approaches each), blocks with wealth/zoning, district
  wealth gradients, faction HQs + distance-attenuated influence, the utility
  backbone (feeds → block hubs), and anchor landmarks. All from the master seed via
  SeedBank. Pure data (no rendering; the Renderer reads it, a 3D port reuses it
  verbatim).
- **Invariants:** every intersection has 4 approaches; districts have a monotonic-ish
  wealth gradient; no overlap violations.
- **Data model:** `Topology.create(master_seed)` → `{meta, intersections, roads,
  blocks, districts, factions, landmarks, _block_zone, _block_wealth, _block_district}`
  with O(1) public indexes derived from the final block entries.
- **Verified:** TopologyTest (road grid, wealth/zoning, factions, utility, landmarks).

### M3 — Blocks & buildings + interior grammar + connectors — `Buildings.gd`
- **Spec:** §3.1 (every basement reaches a utility hub), §3.2 (interior grammar,
  vertical connectors).
- **Role:** for every block, generate a building — basement(s)/ground/upper/roof, an
  interior room grammar (lobby→1 room+hall, hall→≥2 rooms + circulation, *stairs never
  open into private rooms*, residential central-hall units, corporate
  reception→cubicle→exec gradient), vertical connectors (stairs between floors + to
  roof, never into private rooms), skywalks/bridges across roads, and basement
  tunnels so **every** basement reaches its block utility hub.
- **Key design note:** the interior grammar is **pure geometry**, so every invariant
  is *structurally* guaranteed (stairs always land on a hall/corridor, never a private
  room). The basement utility backbone is a snake Hamiltonian path over the block grid
  → connected, degree typically 2; police HQ double-basement is bridged internally so
  *every* basement reaches the hub.
- **Data model:** `generate(city)` → `{buildings, connectors, skywalks, tunnels}`.
- **Verified:** BuildingsTest (connectivity, interior grammar, skywalks, tunnels).
- **Footgun:** skywalks carrying power+data cross-power adjacent trunks (§3.3) — a
  single trunk cut cannot isolate a building; full isolation needs both links cut.

### M4 — Utility supply graph + damage propagation — `Utilities.gd`
- **Spec:** §3.3, §18.
- **Role:** builds a deterministic supply graph: city feeds → block hubs → building
  trunks → apartment feeds + devices (cameras, elevators, electronic security, street
  lighting, traffic signals, skywalk cables).
- **The core invariant — each utility has its OWN path.** Power, data, water and heat
  propagate on dedicated edges; *severing one never touches another* ("data does not
  carry power"). A device still needs its specific utilities (cameras/elevators need
  **both** power AND data), but those arrive over separate paths that can be severed
  separately. Any weapon can damage an exposed connection → graph recomputation →
  cascading loss. Wealthy buildings/HQs route through the **same hub on two
  cable-paths per utility** for redundancy.
- **Damage & repair:** dependents recompute deterministically off-screen; offscreen
  repair advances with in-game time, is wealth-responsive, and repeated damage resets
  the timer. Fail-open vs fail-secure is per-config.
- **Verified:** UtilitiesTest (supply graph, cascading outages, fail-open/secure,
  repair).

### M5 — NPC identities, roles, schedules, business memory — `NPCs.gd`
- **Spec:** §2.1 (persistence categories), §2.2 (identity & business memory),
  §4.1 (schedules & navigation), §7.2/§7.3 (reporting/vans).
- **Model (§2.2):**
  - **Routine citizens** are ephemeral: deterministic templates spawned with block
    activity, despawn on unload (§4.1). Not persisted.
  - **Role-bound NPCs** (owners, cops, gangsters, corp sec, fixers, workers) get
    stable identities and **can die** (not immortal).
- **Business memory:** businesses retain stock/ownership/reputation/grievance/
  suspension **independent of staffing**; reports & clues persist after despawn;
  stable roles resolve to individuals retroactively.
- **Determinism:** own "npcs" sub-seed **plus one per-block sub-seed** — a change here
  never perturbs geography/architecture/utility. Role resolution matches by
  occupation, faction, block and traits; `gang_0` affiliation covers both gang members
  **and** ghetto fixers (§2.2).
- **Verified:** NPCsTest (identities, roles, schedules, business memory, despawn).

> **Generation is complete & verified:** topology → buildings → utilities → NPCs.
> Navigation (§2) integrates these into a traversable graph.

---

## §2 · SIMULATION

### M6 — Navigation across 3 layers + pathfinding — `Nav.gd`
- **Spec:** §3.2, §3.3, §4.1.
- **Role:** the integrated 3-layer graph — underground basement/tunnel, street/ground
  floors, elevated skywalks. Nodes = rooms; edges = door adjacency + vertical
  connectors + skywalks + tunnels, weighted by Euclidean room-center distance.
- **Guarantees:** A* with a straight-line heuristic (admissible + consistent) ⇒
  **optimal** paths (cross-checked by Dijkstra). Layer transitions are via connectors
  only — doors/tunnels/skywalks stay within a floor, so blocking *every* connector
  traps each floor (§3.2); skywalks cross-link upper floors across roads; tunnels
  cross-link basements to every block hub.
- **Live damage (§3.3):** broken cover/pathways update movement immediately — A* avoids
  blocked rooms and re-routes, or returns `null` when genuinely cut; unblocking
  restores. A binary min-heap with deterministic tie-break keeps paths reproducible.
- **Verified:** NavTest (3-layer graph, A*, layer transitions, damage re-routing).

### M7 — Awareness: temperature, disposition, comms, group coordination — `Awareness.gd`
- **Spec:** §4.2 (temperature vs disposition, sense motive, comms), §4.3 (combat
  groups, morale, coordination).
- **Data model:** temperature (alertness) rises with threats, decays when safe;
  **disposition** (aggression/courage/fear/loyalty) drives response, not temperature
  alone. Low→cover/investigate/help; high→pursue/confront/ram. `read_intent` reads
  intent; `can_communicate` is outage-aware (§4.2 — outages interrupt cell comms,
  radios may still work).
- **Group coordination (§4.3):** same police/gang/corp cooperate; morale collapses
  near/below 50%; retreat/floor/surrender only to police. Morale state machine
  (steady→shaken→collapsing→rout); recalc on reinforcement.
- **Determinism:** dispositions are **stable traits**; temperature/morale/group
  membership are **mutable** simulation state. Independent "awareness" sub-seed
  (§2.1).
- **Verified:** AwarenessTest (dispositions, morale, memory, retreat, alliances).

### M8 — Combat: HP, weapon outcomes, armour, cyberware, statuses, cover — `Combat.gd`
- **Spec:** §5.1 (health & weapon outcomes), §5.2 (armour & cyberware), §5.3 (status
  effects).
- **Authoritative HP:** `combat.hp` is the single authoritative source; `create()`
  attaches a full profile (armour, weapon, skills, statuses) to **every** NPC so combat
  mutations are visible to every other module and persist as MODIFIED deltas.
- **Weapon outcome matrix:** unarmed/blunt 1 nonlethal; larger blunt 2; knife 1 lethal,
  sword 2; small arms 1 (50% fatal on down vs KO); long arms 1/2 + headshot lethal;
  heavy 2 (rare critical 3, always lethal on down even through nonlethal armour).
  Explosions: fixed damage, no falloff; heavy hits may chain.
- **Armour tiers 1–5:** budget split between expendable absorption points and extra
  durability; tier 1 has nonlethal-downing conversion but no points — conversion does
  **NOT** apply to heavy weapons or a deliberate execution of an already-downed target.
  Armour repair kit restores 1 absorption point; cyber repair restores 1 temp-protection
  point.
- **Statuses (§5.3):** stun/daze stacks to unconsciousness; poison lowers max HP 1/day
  (healing blocked, 50/50 death roll at 0 max); burn 1 dmg/30s bypassing armour,
  self-extinguish 50/75/100% by 60/100/120s, water ends instantly; electrical 1 dmg/30s
  bypassing armour, hits cyberware first, never stuns.
- **Determinism:** per-action rolls seeded from (combat_seed, actor, target, tick) ⇒
  scripted combat is byte-identical across processes.
- **Verified:** CombatTest (§5 + §6 kit-time reduction) — 1709/1709.

### M9 — Inventory, skills, search, locks & hacking
The universal skill system ties every §6/§9 verb together; the rest are focused tools.

**Skills.gd** — the universal skill resolver.
- **Role:** the **third axis** of the world on top of Temperature + Disposition (§4).
  Every verb (search, stealth, locks, driving, trade, medicine, repair) is a
  `Skills.resolve()` check on an independent "skills" sub-seed (§2.1, same convention
  as Combat's "combat"). Talent values ∈ [0,1] (0.5 neutral); factions/roles get sparse
  spreads (police alert+searching, gang street-smart, fixer smoother, civilian baseline).
  Rolls are keyed (skill, actor, context, difficulty, extra) ⇒ **order-independent** and
  byte-reproducible. Ranks (critical/success/fail/critical_fail) drive crit-success loot
  & crit-fail noise. `create(city, npc_state, player)` attaches a talent profile (rookie
  spread for the player-entity).

**Inventory.gd** — carry capacity.
- max = (15kg + 2kg/strength)·cyberware(20%) + overload(10kg); overcapacity penalty
  10% over→10% slower, 100%→immobile (§6). Vehicle storage effectively unlimited.

**Search.gd** — per container, 0–1 items/room by wealth/tier (loot generated up front,
the check **reveals** it); base 3s −10ms/search-level; **access precedes search**;
search noise → witness awareness via Stealth; +10s/alerted witness. Optional **Appraisal
reveal** (`search(..., reveal_appraisal=true)` / `appraise`) surfaces quality, local
price trend ("stable"/"hot") and a restricted-stolen flag via an Appraisal check. Shared
`search_time()` is the single source for the HUD progress bar.

**Stealth.gd** — actor-vs-observer detection (awareness × distance); overcapacity
betrays you (§6).

**Locks.gd** — mechanical (pick/break/power) vs electronic (hack/power); fail-safe
locks unlock on power loss unless reinforced; high-sec doors need BOTH bolts; tampering
permanently degrades (replace-only, intact reusable); opening sets the **access gate**
that Search checks (§6).

**Hacks.gd** — three faces of hacking (§6):
  - **data/lore:** terminals reveal extractable content (tag/tier/value); success
    unlocks the record; a critical surface adds a hidden lore layer; stealth masks the
    intrusion.
  - **security-device access:** cameras (disarm feed), electronic sec (override),
    alarms (disarm vs trip) — same `Skills.resolve` key, order-independent.
  - **utilities control (surgical):** strip `"data"` from every link delivering into a
    block; feeds have no `carries`, so severing a hub comp does **not** cut — the verified
    lever is the downstream trunks. Result: every data-dependent device (cameras, e-sec,
    elevators, alarms) goes dark while power-only devices (street lights, HVAC) stay lit.
    The cut is **reversible** (`repair_block_data`, tech crew / safe time, 1.5/h) — a real,
    repairable wound.
  - **intrusion + enforcement:** repeated tamper compounds; block `network_alert` tiers
    (quiet→elevated→alert→critical); at alert tier, `dispatch_response` raises a threat on
    every LE present, dispatches a tech crew, and files an owner report + clue that
    persists after witnesses despawn.
- **Verified:** M9 (5061/5061), HacksTest (1794/1794 baseline +39).

### M10 — Economy: trade, theft, laundering, delivery vans — `Economy.gd`
- **Spec:** §7 (trade §7.1, stolen §7.2, vans §7.3).
- **§7.1 trade:** vendors buy any item; sell 25%→max75% (Charisma), buy 100% (Charisma
  discount ≤25%); **no same-stall arbitrage.** Block supply/demand per category/tier →
  price factor + restock equilibrium; conflict raises weapon/armour demand. Fences: legit
  stock daily, fence stock every 2–3d, rare tier-4/5 at 150–250%.
- **§7.2 stolen:** *reported-stolen only via discovery/report* (never omniscience);
  ledgers link seller; slow-fading suspicion surcharge up to 50% despite Charisma.
- **§7.3 van:** one delivery van per merchant block/night; one theft/night; discovered at
  dawn even without witnesses; looted → reported-stolen.
- **Determinism:** independent "economy" sub-seed; pure functions of (city, npc_state,
  seed); byte-identical economy trace.

### M11 — Crime, police, faction response, escalation — `Crime.gd`
- **Spec:** §8.
- **Role:** evidence needs observation/discovery/id/record/report. Fine/restitution,
  harm scales, murder/repeat→jail, detention can confiscate. **Alarm routing:**
  residential→police, corp HQ→corp sec + possible police, gang→gang, **gunfire→police
  independent of owner routing**. Recursive escalation: 1 officer→pair→vehicle→precinct
  (precinct stable, patrol ephemeral). Wealth-sensitive patrol/response; accidents,
  damage, hit-and-runs get attendance. Faction influence attenuates with distance, may
  overlap; gang day/night schedule + resource constraints.
- **Verified:** CrimeTest (evidence, routing, escalation, faction response).

### M11b — Faction strategy: territorial control — `FactionStrategy.gd`
- **Spec:** §12.3 (P1).
- **Role:** the fourth frontier of §8 — influence now **contests, expands, retreats, is
  eroded by crime, sustained by morale, shaped by neighbourhood reputation, and disturbed
  by the player.**
- **Four drivers:** (1) neighbourhood *reputation*; (2) *public order* — unresolved crime
  pressure erodes official control, lifts gangs where official presence is weak; (3)
  *faction morale* (§4.3); (4) *player interference* (recorded in faction memory).
- **Contest resolution:** when 2+ factions hold a block it's contested; home-field (HQ on
  the block) wins decisively; evenly-matched get a mild nudge; tight clusters converge to a
  stable equilibrium.
- **Contiguous territory (§12.3):** a faction holds only blocks reachable from its HQ
  through blocks it holds (the held core) plus one outer frontier ring. Control is pruned
  outside that set each tick, so a rival can never appear on a far block — rivals only
  advance from adjacent own ground; a faction's hold on any block is **single and coherent**.
- **Verified:** FactionStrategyTest (14 suites, four drivers, contiguous invariant,
  determinism).

### M12 — Vehicles, traffic, repair, incapacitation, ejection — `Vehicles.gd`
- **Spec:** §9.
- **§9.1 traffic/driving/collisions:** signals w/ pedestrian phase; temp→speed/tailgating/
  risk. veh→ped 2d + Stun 50/50 lethal-vs-KO (even with armour); veh→obstacle 1d + Stun to
  driver+occupants; veh→veh per-occupant. In-car shooting (driver one-handed only).
  Ordinary windows shatter from anything; armoured glass ignores small-arms only.
- **§9.2 ownership/carjacking/stolen-wanted:** report/identification+LOS, not omniscience.
  Durability tiers (4 civilian/gang, 6 police/corp/heavy); repair kit = **exactly one of**
  (restore 1 body / repair both windows of one side / repaint) — repaint clears stolen/
  *wanted appearance only*, never damage or grievance. 0 durability+engine → explosion
  schedule (heavy blast 2 lethal, 30s intervals, →100% by 120s; engine-off prevents;
  cannot restart below 1 durability).
- **§9.3** driver incapacitation → coast (drag); passenger emergency steer (Driving check
  vs speed → swerve). **§9.4** jump-from-moving: single Agility roll, best-of-3 cumulative
  thresholds (Dazed/core-HP→nonlethal→none).
- **Authoritative:** occupant HP/Dazed/death/KO flow through the authoritative **Combat**
  model (§13). Independent "vehicles" sub-seed.
- **Verified:** VehiclesTest.

### M13 — Property, security, upkeep — `Property.gd`
- **Spec:** §10.
- **Role:** ownership + security persist at business/apartment/vehicle scale; installed
  hardware protects only **compatible** entries (mechanical=door, windows=window,
  electronic=both, guard=whole premise, via boolean `tiers` + `_entry_types`); the ladder
  mechanical→protected windows→electronic→guards is installed per block from
  wealth/crime/fear with a **corporate floor of at least electronic**; debt ceiling gates
  upgrades and accrues upkeep; owner transition preserves **commercial** grievance.
- **Deferred (§10):** the player acquisition/leasing/deeds/upkeep/tax/eviction economy is
  NOT designed yet — this module exposes persistence + the upgrade-pacing lever with
  **provisional (P1)** cost numbers so the M19 economy can plug in later.
- **Verified:** PropertyTest (32 assertions; security tiers, grievance survives transfer,
  determinism).

### M14 — Quests, information, discovery — `Quests.gd`
- **Spec:** §11.126–128.
- **Typed grammar:** a quest = a **giver** + a **typed objective** (locate/retrieve/
  deliver/investigate/neutralize/escort) + a **locator** + **clue sites**. Origins map to
  real sources (fixer requests, businesses, faction activity, a reported crime).
- **Deterministic target binding (§11.126/§13.151):** each objective's descriptor binds to
  a *real* entity (live NPC, business, block) — or an explicitly-supported
  **world-state fallback** so the player is never stranded. Unbindable quests are discarded
  before entering the list.
- **Continuity (§11.127):** survives the giver/target dying/disappearing/changing.
  `ensure_continuity()` rebuilds clue sites onto surviving entities; the fixer **redirects,
  never blocks** — a redirected quest still validates.
- **Locators & `ask_for_directions` (§11.128):** resolves persons/places/markets/
  precincts/HQs near an asker; quality is knowledge-weighted by the asker's block wealth.
- **Verified:** QuestsTest (18 suites; determinism).

> **Simulation is complete & verified:** Nav → Awareness → Combat → (Inventory/Skills/
> Search/Stealth/Locks/Hacks) → Economy → Crime → FactionStrategy → Vehicles → Property →
> Quests.

---

## §3 · INTELLIGENCE (M15)

### The narrative layer — read-only interpretation
- **ContextCompactor.gd** — deterministic snapshot of **TRUE, player-visible facts** for
  a conversation (§2.3, §15). **Invariant (tested):** every field is a value read directly
  from world state, or null/"unknown". It *never* fabricates an entity id, position,
  witness or fact. Unknowns stay unknown.
- **EventLog.gd** — canonical append-only log of narratively meaningful world events
  (killings, blackouts, heists, gang fights, arrests…). The LLM's single source of "what
  has happened"; bounded (oldest drop off), fully deterministic.
- **Narrative.gd / NarrativeQuest.gd / NarrativeLLM.gd** — runtime local gateway (:8084);
  template fallback so dialogue works with no model; phased rollout (ambient reactions →
  validated quest leads). **The LLM only reads `snapshot()`; it never writes state (§13).**

### M15 addendum — org-driven quest givers — `OrgGoals.gd`
- Assigns **one** quest giver per **(block, goal-archetype)** from that archetype's present
  NPCs on a modified percentile (baseline 0.50). Four archetypes, each weighting the block
  by what it stands to gain: **org** (police/corp/gang — HQ presence + distance),
  **vendor** (owners — market traffic bonus), **fixer**, and **civilian** (need scales
  **inversely** with block wealth — a cold apartment in a poor block reaches for a
  solution).
- `derive_goals(giver_type, wealth, temp)` is pure: goals = the archetype's WHAT; methods
  = the archetype's HOW coloured by temperature band; ambition tiered street/mid/high by
  wealth. Vendors/fixers/civilians are first-class task sources, not just org reps; an org
  rep + a vendor/fixer/civilian can share one block.
- **Verified:** OrgGoalsTest (42 assertions).

---

## §4 · PRESENTATION

### M16 — Rendering, camera, streaming/draw range — `Renderer.gd` + `RenderView.gd`
- **Renderer.gd** — a *thin reader* over Topology (§13), pure/deterministic, no RNG.
  `player_block` (nearest), `draw_range` (blocks within radius, sorted centre-to-centre by
  distance then id for deterministic load order), `update` streaming engine (loads on
  approach, unloads at the edge, generates interiors on a wider **APPROACH** frontier —
  cumulative, never un-built). `on_screen` camera cull + `cull_layer` active-floor culling.
  Fixed DRAW_RADIUS=3 / APPROACH_RADIUS=4 block units (§16 exact LOD is P2).
- **RenderView.gd** — Node2D that paints `Renderer.renderables()` as coloured rects (§16
  presentation).
- **Verified:** RendererTest (18 assertions: nearest-block, draw-radius bound + ordering,
  monotonic radius, load/unload/cumulative generation, camera cull, layer-cull subset,
  determinism).

### M17 — UI, HUD, menus — `UIState.gd` + `HUD.gd`
- **UIState.gd** — the **load-bearing** half: a pure function turning a `world` dict into a
  flat HUD-state dict of typed panels — **status** (HP from authoritative Combat, armour,
  heat, money, speed-penalty, skills), **inventory** (weight/max_carry/load_ratio/
  overweight/immobilized via Inventory carry math), **comms**, **map** (player block + all
  blocks sorted by distance), **quest** (active list filtered from the Quests grammar),
  **dialogue** (options, cursor clamped both bounds), **progress** (search bar from real
  `Search.search_time`; hack bar from device security + `network_alert` tier), **vehicle**
  overlay, **clock** (GameClock), plus `selected_panel`, `resolve_key`, `menu_nav`,
  `menu_select`, `fingerprint`. **The HUD never fabricates** — every panel reads a real
  source and defaults safely on partial state (`build({})` never crashes).
- **HUD.gd** — the presentation Node2D that paints `UIState.build()` as ratio-encoded bars;
  routes Godot input through the keymap (never `chr()`). Movement AND menu arrows resolve
  through the `KEYMAP` dict; selection clamps on **both** bounds. Godot 4.7 `Key.KEY_*`
  form baked in.
- **Verified:** UIStateTest (49 assertions: every panel data source, cursor clamp,
  search/hack bar math, vehicle overlay, input resolution incl. empty/`{}` guards,
  partial-state safety, determinism).

### Supporting presentation helpers
- **Visibility.gd** — what one view entity (camera/NPC) can actually see; frustum/line-of-
  sight over the loaded blocks. Pure, deterministic.
- **RateLimiter.gd** — throttles repeated actions/events to a cadence (anti-spam / pacing).
  Pure, seed-derived.

> **Presentation is complete & verified:** Renderer/RenderView (streaming+camera+
> culling) and UIState/HUD (panels+input), both byte-identical across processes.

---

## §5 · INTEGRATION (the playable game)

### M18 — Cross-module consistency harness — `Integration.gd`
- **Spec:** §1.
- **Role:** proves the modules **interact through shared state (§13), not scripted
  outcomes.** One world, one set of authoritative dicts. `build_world(seed)` assembles ONE
  world through Topology→NPCs→Buildings→Utilities→Awareness→Crime→Combat→FactionStrategy,
  each deriving its own independent sub-seed so nothing reshuffles anything.
- **`crisis(world, block)`** drives a full cascade and returns only values **read back out
  of module state:** (1) gunfire → evidence → routes `violence_police` → escalates
  (vehicle/precinct) → composes response; (2) a utility strike cuts the block's supply
  links (feed+backbone, NOT the downstream trunks) so the hub isolates → cameras dark +
  recording evidence vanishes + cell comms drop while radios stay up — observed by Crime,
  Awareness and the HUD at once; (3) a cop's temp rises → disposition selects an active
  response; (4) unresolved crime presses official control (pressure == severity); (5)
  Combat downs a target through the authoritative model and the HUD reflects it.
  `_pick_block` picks the richest police-influenced camera block. Partial-state safe
  (empty-npc world still returns a well-formed report).
- **Verified:** IntegrationTest (27 assertions incl. a HUD tie-in, untouched-control,
  empty-npc integrity).

### M19 — Player entity — the protagonist — `PlayerEntity.gd`
- **Spec:** M19.
- **Role:** the entity the whole world runs around. `create_player()` returns **"Rook"** —
  a **neutral** mercenary on **day one** (faction `neutral`, 50 creds, fists + basic
  lockpicks, no armour, every faction reputation 0.0, rookie talent spread via
  `Skills.player_talents`); placed in an affordable home (residential zone when the city
  has one, else the cheapest block).
- **Pure ops:** `money/earn/pay/can_afford`, `rep_for/rep_change` (clamp [-1,1]),
  `set_block/enter_building/move_to_room/set_room` over the REAL Nav graph (path-finds,
  refuses off-map/bogus blocks), `schedule_advance` drives a day-night loop,
  `accept/complete/active_quests`, `hp/alive`. `snapshot()` is a clean HUD view (excludes
  the internal city ref). `Integration.build_world(seed, player)` threads the player into
  shared state.
- **Verified:** PlayerTest (26 assertions incl. determinism across two Godot processes).

### M20 — Playable slice — the deterministic game loop — `GameLoop.gd`
- **Spec:** M20.
- **Role:** the glue that turns "a simulation you can seed" into "a game you can play" —
  the single hand-off point the Godot runtime paints. One pure tick: `frame(state, player,
  clock, input)` resolves a keypress into a player action, advances the clock, and
  re-projects the live HUD + camera from the new state.
  - **HUD bridge:** `hud_world` maps Rook's authoritative state into the UIState world
    dict; `skills` maps the rookie talent spread onto the projected skill keys.
  - **Camera bridge:** `player_world_pos` follows Rook street-or-room.
  - **Input:** directional movement over the real block graph, `interact`→`enter_building`
    (ground hall), `advance`→clock+schedule, panel switching (M/I/Q/C).
- **Output:** `{hud, camera, player, clock, day, phase, panel, applied, detail}` — pure
  over seeded state, no city_ref in output → **byte-identical frames across processes.**
  The runtime paints it: `HUD.gd` reads `frame.hud`; `RenderView.gd` centres on
  `frame.camera`.
- **Verified:** GameLoopTest (19 assertions: HUD reflects day-one identity, camera follows
  street+indoors, directional movement in-city, enter lands in ground hall, schedule home
  at night, clock panel tracks in-game time, accepted gig shows on the board, M selects the
  map panel, determinism).

> **Integration is complete & verified:** M18 cohesion → M19 protagonist → M20 playable
> slice. **Full smoke 6300/6300**, byte-identical across processes.

---

## §6 · OPEN (planned, not built)
- **M21 Numeric balancing** (P1): speed-vs-Agility ejection thresholds, emergency-steer
  checks, vehicle 0-durability explosion schedule, cover/armour edge cases, day length &
  service rates; close the M13 ownership economy. Tuned against the M20 slice.
- **M22 Edge-case QA matrix** (P2): dispatch overlap, unloaded-world crime/repairs,
  poison-unconscious states, lethal ejection, armour bypass, utility failures, broken
  streets, quest-critical NPC death. Every P2 case runs in an automated matrix.

---

## Cross-cutting conventions (every module honours)
- **Static funcs on load()-ed scripts**; `=` (not `:=`) for load()-ed/call results and
  `Dictionary.keys()`; only literal initializers qualify for `:=`.
- **Ternary** is `a if cond else b` (the C-style `a ? cond : b` is a parse error).
- **Variant return** for accessors that may signal "no result" (e.g. A* pathfinder →
  `null`); never annotate a possibly-null return as `-> Array`.
- **Storage keys are strings** (JSON can't preserve non-string keys); `normalize()` fixes
  whole-valued floats on load.
- **Authoritative state only.** Modules mutate shared dicts; presentation never does.
- **Determinism-by-construction:** independent sub-seeds (§2.1), ordered iteration,
  sorted-before-compare, pure functions over seeded state → byte-identical across
  processes. See `../PLAN.md §0–§2` for the full build-order dependency diagram and the
  per-module verification counts.
