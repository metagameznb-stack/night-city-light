# NIGHT CITY LIGHT — Godot project

Godot 4.7.2 project scaffold + deterministic core through M20 (topology, buildings, utilities, NPCs, navigation, awareness, combat, inventory, economy, crime, faction strategy, vehicles, property, quests, narrative LLM, quest givers, rendering/streaming, UI/HUD, cross-module integration, player entity, playable slice). See
`../PLAN.md` for the full modular build plan and estimates. See [`docs/DESIGN.md`](docs/DESIGN.md) for the single consolidated design doc — every section and module, with purpose / spec § / data model / invariants / usage / verification.

## Layout

```
project.godot          # 4.3 scaffold config, nearest-neighbor pixel filter, GL compat
scenes/main.tscn       # main scene -> core/Boot.gd (prints a seeded world fingerprint)
scripts/
  core/
    Hashing.gd         # FNV-1a32 + xorshift32 (32-bit-safe; no overflow on Godot's i64)
    RNG.gd             # deterministic PRNG stream (functional state: {"state": int})
    SeedBank.gd        # master seed -> derived per-subsystem seeds (§2.1)
    GameClock.gd       # deterministic in-game time (§3.3, §4.1)
    WorldState.gd      # authoritative state store, dotted paths (§13)
    Persistence.gd     # base state + categorized delta log, JSON round-trip (§2.1)
    Topology.gd        # city topology: roads, districts, wealth, factions, utility, landmarks (M2)
    Buildings.gd       # per-block buildings + interior grammar + vertical connectors (M3)
    Utilities.gd       # utility supply graph + damage propagation + repair; §18 terminals (power/data/water/heat), armour/hidden per building, data backup gens, market connectors (nearest building trunk or manhole)
    NPCs.gd            # NPC identities, roles, schedules, business memory (M5)
    Nav.gd             # 3-layer nav graph + A* pathfinding + damage re-routing (M6)
    Awareness.gd       # dispositions, morale, memory, retreat, alliances (M7)
    Combat.gd          # HP, weapon outcomes, armour, cyberware, status, cover/suppression, kit time reduction (§5, §6)
    Inventory.gd       # carry, inventory (§6)
    Search.gd          # search & loot, appraisal reveal, shared search_time() HUD bar (§6)
    Stealth.gd         # detection & stealth (§6)
    Locks.gd           # mechanical/electronic locks (§6)
    Hacks.gd           # hacking: data/lore, device access, intrusion response (§6)
    Skills.gd          # universal skill resolver + player-entity integration (§6)
    Economy.gd         # trade, block market, fences, theft, laundering, delivery vans (§7)
    Crime.gd           # evidence, alarm routing, response escalation (M11)
    FactionStrategy.gd # territorial control: influence, contests, faction memory, player interference (§12.3 P1)
    Vehicles.gd        # vehicles, traffic, repair, incapacitation, ejection, driving-check resolution (§9)
    Property.gd        # property registry + security ladder: ownership, hardware, upkeep, grievance (§10)
    Quests.gd          # quest grammar + deterministic target binding + continuity + locators/ask_for_directions (§11)
    Renderer.gd        # draw-range streaming + camera + layer culling + renderables (§2.1, §16)
    RenderView.gd      # Node2D: paints Renderer.renderables() as coloured rects (§16 presentation)
    UIState.gd         # HUD-state projection: status/inventory/comms/map/quest/dialogue/progress/vehicle/clock panels + input resolution (§17)
    HUD.gd             # Node2D: paints UIState.build() as ratio-encoded bars; routes Godot input through the keymap (§17 presentation)
    Integration.gd     # cross-module consistency harness: one world, shared state — power/crime/comms/damage flow between systems (§18)
    PlayerEntity.gd    # the protagonist: neutral operator, day one — money/rep/movement(Nav)/schedule/quests/health; threads through Skills+Combat (§19)
    GameLoop.gd        # M20 playable slice: deterministic frame — input→action→live HUD + camera + clock; bridges PlayerEntity ↔ UIState/Renderer
    Boot.gd            # game entry point
tests/
  DetTest.gd           # determinism / hashing / PRNG / state authority (static verify())
  ClockTest.gd         # time advance, day rollover, offscreen consistency
  PersistTest.gd       # save/load round-trip + delta categories
  TopologyTest.gd      # road grid, wealth/zoning, factions, utility, landmarks
  BuildingsTest.gd     # building connectivity, interior grammar, skywalks, tunnels (M3)
  UtilitiesTest.gd     # supply graph, cascading outages, fail-open/secure, repair (M4)
  NPCsTest.gd          # identities, roles, schedules, business memory, despawn (M5)
  NavTest.gd           # 3-layer graph, A*, layer transitions, damage re-routing (M6)
  AwarenessTest.gd     # dispositions, morale, memory, retreat, alliances (M7)
  CombatTest.gd        # §5 combat + §6 kit-time reduction: weapon outcomes, armour, statuses, cover/suppression
  M9Test.gd            # §6 inventory/skills/search/locks/hacking + stealth; player-entity integration, appraisal reveal
  HacksTest.gd         # §6 hacking: data/lore extraction, device access, intrusion response
  CrimeTest.gd         # evidence, alarm routing, escalation, faction response (M11)
  FactionStrategyTest.gd # territorial control, contests, four drivers, faction memory (§12.3 P1)
  VehiclesTest.gd        # §9 vehicles: collisions, repair kit, windows/panels, ejection, resolved driving steer, explosion
  PropertyTest.gd        # §10 property: ownership + security ladder, compatible-entry hardware, debt-paced upgrades, grievance survives transfer
  QuestsTest.gd          # §11 quests: typed grammar + deterministic binding to real entities/fallbacks + continuity (redirect, never block) + ask_for_directions
  RendererTest.gd        # §2.1/§16 draw-range streaming, load/unload, approach generation, camera + layer culling, determinism
  UIStateTest.gd         # §17 HUD: every panel data source, cursor clamp, search/hack bars, vehicle overlay, keymap input resolution, determinism
  IntegrationTest.gd     # §18 cross-module consistency: gunfire→route/escalate, utility cut→cameras/comms/HUD, cop threat→response, crime→faction pressure, combat→HUD, control + empty-npc integrity
  PlayerTest.gd          # §19 player entity: day-one operator identity, money/rep/movement(Nav)/schedule/quests/health, determinism, threads through Skills+Combat+Integration
  GameLoopTest.gd        # §20 playable slice: HUD reflects the live player, camera follows street+indoors, directional movement in-city, enter ground hall, schedule home at night, determinism
  SmokeMainLoop.gd       # headless orchestrator (MainLoop, writes /tmp/ncl_test_result.txt)
```

## Run the tests (headless, no display needed)

```bash
GODOT=~/tools/Godot_v4.7.2-stable_linux.x86_64
$GODOT --headless --path godot --script res://tests/SmokeMainLoop.gd --quit-after 1
cat /tmp/ncl_test_result.txt    # RESULT: N passed, M failed
```

`--quit-after 1` is required: on this build a `MainLoop._process` `return false`
does **not** terminate the process (it just keeps looping). The harness does all
work on the first `_process` call, flushes results to a file, then returns false;
`--quit-after 1` forces the clean exit (GODOT exit code 0). Any test failure is
reported in the RESULT line; the process still exits.

## Run the game entry

```bash
$GODOT --path godot          # needs a display; loads scenes/main.tscn -> Boot.gd
```

## Design notes

- **Determinism-first.** Same master seed -> identical derived seeds and PRNG
  stream, every run. 32-bit primitives chosen so arithmetic never overflows
  Godot's signed i64.
- **Static / functional core.** Scripts expose `static func`s and are called on
  the loaded script resource (`load("res://..").fn(...)`) rather than via
  `class_name`/instances. This is what makes the whole simulation verifiable
  headlessly before any renderer sits on top — and a future 3D port rewrites only
  the presentation layer, never the mechanics.
- **Authoritative state.** `WorldState` is the only writer; persistence records
  changes as categorized deltas. The narrative LLM (§15) reads `snapshot()` only.
- **Storage keys are strings.** JSON cannot preserve non-string dict keys, and the
  persistence layer normalizes whole-valued floats back to ints on load
  (`normalize()`), so a reloaded world matches the in-memory one.

## Godot 4.x footguns learned (do not re-discover)

These cost real time; they are now baked into the code above.

1. **`//` is a comment, not integer division.** Use `/` (Godot 4 ints divide to ints).
2. **`String.utf8()` / `ord()` / `chr()` do not exist.** Iterate chars with
   `for c in s:` and map via a lookup table (`CODE_MAP.find(c)`).
3. **`load()` returns untyped `Variant`.** Use `var x = obj.method()` (not `:=`)
   for any result of a call on a load()-ed resource.
4. **No `.instance()` on load()-ed scripts headless.** Use static functions instead.
5. **Native statics like `FileAccess.string_to_file()` may not resolve.** Use
   `FileAccess.open(path, mode)` + `store_string()` / `get_as_text()`.
6. **`.tscn` needs a `uid=` on the `[gd_scene]` header**, else `ext_resource`
   attributes fail to parse.
7. **`MainLoop._process` `return false` does not quit headless.** Use
   `--quit-after N` on the CLI.
8. **`float.floor()` was removed in 4.7.x.** Use `int(v) == v`.
9. **JSON turns every number into a float on parse.** Dicts with numeric values
   won't `==` their int-literal originals without normalization (see `normalize()`).
10. **`imax`/`imin` (int max/min) aren't globals in 4.7.x.** Add a 2-line helper
    (GDScript has no ternary operator).
11. **`var x :=` needs an inferrable type.** Results of calls on a `load()`-ed
    (untyped) resource need `=`; `const` still uses `:=`.
12. **The ternary is `a if cond else b`, not `a ? cond : b`** (that C-style form
    is a parse error). GDScript's `if/else` is an expression.
13. **`Dictionary.get(key)` requires an explicit default.** `dict.get(k, null)`
    — omitting the default throws "Too few arguments".
14. **Dictionary keys are type-sensitive.** `d[int_key]` and `d[str(key)]` are
    DIFFERENT keys. `hub_by_block[b["id"]]` (int) vs `hub_by_block[str(nb)]`
    (string) miss each other → "Invalid access to property '1'". Keep key types
    consistent across the map.
15. **`_add_comp` must inject `"broken": false`.** Only links get a `broken`
    flag by construction; comps don't. Reading `c["broken"]` on a comp without it
    throws. Add it in the central `_add_comp`.
16. **Don't reset `repair_progress` unconditionally in `_repair_one`.** Reset it
    only inside the `>= max_durability` block; otherwise every call zeroes it and
    repair never accumulates (links stay broken forever).
17. **Headless Godot buffers stdout.** `print()` can vanish; write fingerprints /
    results to a file via `FileAccess` and `cat` it after the run.
18. **Skywalks carrying power+data cross-power adjacent trunks (§3.3).** A single
    trunk cut cannot isolate a building — the neighbor's skywalk keeps it live. To
    force a real outage you must fully isolate (cut trunk links AND skywalk links).
19. **GDScript closures capture value types by copy but reference types by
    reference.** A `var TOP = func(msg, cond): ...` lambda that does `passed += 1`
    will NOT update an outer `var passed = 0` (int reassignment is lost); a shared
    `Dictionary` counter mutated inside the lambda DOES propagate. Route counters
    through a `stats = {"passed":0,"failed":0}` Dictionary.
20. **Static methods on a `load()`-ed script take the state dict as their first
    argument.** Call `N.method(state, ...)` — do NOT call them as instance methods
    on the state object (`state.method()`), and do not use string-keyed
    `state["method"]()` on a base that isn't the script class.
21. **Every role NPC (owners included) needs a `schedule` + registered stable
    role.** `location_at()` and retroactive `resolve_role()` read these; an owner
    created without a schedule throws "Invalid access ... 'schedule'". Owners are
    also quest roles (§2.2) so they must be appended to the roles index.
22. **Faction membership can cover multiple occupancies (§2.2).** `gang_0`
    affiliation matches both gang members *and* ghetto fixers — scope role
    resolution by occupation when a test needs only one.
23. **A `-> Array` function cannot `return null`.** Returning `null` from a
    function annotated `-> Array` throws "Trying to return Nil from Array" at
    runtime. Annotate the pathfinding accessor as an untyped `Variant` return
    (drop `-> Array`) so `null` legitimately signals "no path"; callers test
    `path == null`.
24. **`OS.get_cmd_line_args()` does not exist in Godot 4.7.2.** Cross-process
    determinism probes can't read CLI tags this way — use a fixed output path and
    run the script in two separate processes, then byte-compare the files.
25. **`Dictionary.keys()` is untyped.** `var k := dict.keys()` fails "Cannot
    infer the type" — use `var k = dict.keys()`. Same for any `load()`-ed method
    result (§3); only literal initializers qualify for `:=`.
26. **Connectors are the only cross-floor edges.** Doors, tunnels and skywalks
    all stay within a single floor level, so blocking *every* vertical connector
    traps each floor — use that as the layer-transition invariant rather than
    assuming a specific building has a single stair.
27. **`{"a","b"}` is a DICTIONARY literal, not an Array, in Godot 4.7.2.** A brace
    with only strings/numbers and no `key: value` pair errors "Expected ':' or '='
    after dictionary key" (it wants `{"a":0,"b":0}`). Use square brackets `["a","b"]`
    for arrays; `.has(v)`/`.size()` need an Array literal.
28. **A `var x = func(): ...` is a Callable, not a callable.** Invoke with
    `x.call(...)` — bare `x(...)` throws "Function 'x()' not found". Prefer inlining
    the body over a one-call helper rather than juggling a Callable local.
29. **`mini(a,b)` / `maxi(a,b)` are INTEGER min/max in Godot 4.7.2** — they
    truncate float args to int, so `maxi(0.0, 0.91)` is `maxi(0,0)=0` and
    `mini(0.91,5.0)=0`. Use the float-capable `min()` / `max()` for any price,
    stock, fraction or demand arithmetic (§10 Economy.gd restock + buy-from-
    vendor stock reduction both broke silently on this). Verify with
    `typeof()` if unsure.
30. **GDScript has NO list comprehensions** (`[f(x) for x in xs]` is a parse
    error). Build arrays with an explicit `for` loop and `.append()`. Filter the
    same way — no `[x for x in xs if cond]`.
31. **Dot-access on a missing Dictionary key RAISES** (`d.missing` →
    "Invalid access to property 'missing'"); bracket access (`d["missing"]`)
    returns null. When a dict key may be absent use `get()` / bracket, and always
    initialise nested arrays (`out[vid] = {"occupants": []}`) before `.append`.
32. **`Array.has(v)` and `[a, b].has([x])` test exact-element equality, not
    membership.** `[rich_plan, poor_plan].has(["mechanical"])` asks whether the
    2-element array *contains an element equal to* `["mechanical"]` — always false
    here. Use the `in` operator (`"mechanical" in rich_plan`) or the Array method
    (`rich_plan.has("mechanical")`) to test whether a scalar is a member.
33. **A tier's presence is its boolean VALUE, not key existence.** `tiers.get(t)`
    with a key present but `false` reads as "installed" if you test `.has(t)` —
    test the value (`bool(tiers.get(t, false))`) when deciding whether a security
    tier, flag or list-entry is actually active.
34. **Godot 4.7 dropped the `K_*` globals and bare `Key.UP`.** The key constants are now `Key.KEY_UP`, `Key.KEY_DOWN`, `Key.KEY_W`/`Key.KEY_A`/`Key.KEY_S`/`Key.KEY_D` (the `K_UP`/`K_W` names and the bare `Key.UP` are gone). Hardcode a `Key.KEY_*` map for input.
35. **`CanvasLayer`/`Layer` does not expose `draw_rect` in 4.7.** Canvas-draw methods and `queue_redraw` live on `Node`/`CanvasItem`; a drawing overlay needs a `Node2D` base (as `RenderView.gd` and `HUD.gd` do), not `CanvasLayer`.
36. **Don't wrap a `void` method in a ternary** (`f() if c else g`). Godot reports "Trying to get a return value of a method that returns 'void'" — the ternary tries to use the method's (nonexistent) result. Use a plain `if/else` statement.
37. **`and`/`or` in GDScript do NOT behave like Python booleans — they return a typed value coerced to bool in expression position.** `x and dict` yields a `bool`, not `dict`, so `Topo.influence(x and city, ...)` passes a bool where a `Dictionary` is expected → "Invalid type in function 'influence'... Cannot convert argument 1 from bool to Dictionary". Pass the plain object. **There is no `try`/`except` in GDScript** — a script error (wrong arg type, missing property) aborts the running function and surfaces as a `SCRIPT ERROR` on stderr; to prove "no crash on sparse state" assert the returned state is well-formed (e.g. `safe.has("block_id")`), never wrap a call in try/except.
