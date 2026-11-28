# Godot 4.x footguns — Night City Light (per-module lessons)

Prose lessons that bit the deterministic core. All modules are static-function,
seed-derived, and verified headlessly via `SmokeMainLoop.gd`
(`~/tools/Godot_v4.7.2-stable_linux.x86_64 --headless --path godot --script res://tests/SmokeMainLoop.gd`).

## GDScript type-inference (all modules)

- **`:=` refuses Variant-returning calls.** `var x := load("res://...")()` or
  `var x := SomeModule.func()` throws `Cannot infer the type of "x" ... Warning
  treated as error`. Module refs and `load()`-ed call results are `Variant`; use
  `=` for them, reserve `:=` for literals (`[]`, `{}`, typed values). The codebase
  convention is literally: "`=` (not `:=`) for load()-ed/call results."
- **`is_valid_int()` / `.keys()` return Variant** — don't `:=` them.
- **`str(dict_key)` in a typed context:** iterating `graph["nodes"]` `.keys()[0]`
  is fine (Variant) but never `:=` it.

## Movement / Nav (M6 + M19)

- **Assert *after* the mutation.** A test like `enter_building(me, ...)` then
  `assert room != null` must call `enter_building` FIRST. Checking the precondition
  before the action always fails and looks like a module bug.
- **Path, don't teleport.** `move_to_room` calls `Nav.find_path` and refuses (returns
  the unchanged player) when the graph has no route — never `set_room` blindly.
  `set_room` is for scripted/cutscene placement only.
- **Bogus blocks refused, not wrapped.** `set_block` on a nonexistent block_id is a
  no-op (the player must never teleport off-map). Always validate against the real
  block list.

## Determinism (all modules)

- **Snapshot before you mutate.** If you assert "same seed → identical entity" but
  you've already run economy/movement/quest ops on the first copy, the two snapshots
  differ. Create the comparison copy up front and snapshot immediately, OR compare
  two freshly-built copies.
- **Exclude internal refs from snapshots.** `player["city_ref"]` (a big dict kept for
  topology lookups) must NOT appear in `snapshot()` or any equality/hash — two cities
  from the same seed are otherwise never `==` by reference.

## Generation quirks (M2 Topology, surfaced M19)

- **A city may have zero residential blocks** (seed-dependent — seed 20261124 yields
  only commercial/corporate/ghetto/industrial). Any code that assumes a residential
  home must fall back to the cheapest block. `PlayerEntity._home_block_id` does exactly
  this: residential zone if present, else the lowest-wealth block.

## Player entity (M19)

- **The player is just another living agent.** `Combat.create` and `Skills.create`
  both take an optional `player` and attach a `combat`/`talents` profile to it. When
  wiring `Integration.build_world(seed, player = null)`, keep the player **opt-in**
  so existing `build_world(seed)` callers (IntegrationTest) get no surprise key.
- **Day-one balance is a feature:** broke (50 creds), unarmed (fists), no armour,
  all faction reputation 0.0, rookie talent spread. Don't let a module "helpfully"
  give the protagonist gear it shouldn't have yet.
