# core/Integration.gd — cross-module consistency harness (M18).
#
# The "does the whole thing actually cohere" layer. Every module below already
# passes its own headless unit test in isolation; M18 proves they INTERACT THROUGH
# SHARED STATE (§1), not scripted outcomes. One world, one set of authoritative
# dicts — every module reads and writes the same state:
#
#   * Crime     registers a gunfire (with evidence) -> routes to police ->
#               escalates by block wealth -> composes an ephemeral response.
#   * Utilities the same block's cameras / street lights / cell comms all sit
#     downstream of the power+data hub, so a utility strike is observed by Crime
#     (cameras are recording evidence), Awareness (cell comms need data) and the
#     HUD (a camera goes off). A cut is a STATE change, not a scripted one.
#   * Awareness a credible threat raises a cop's temperature; disposition x temp
#     selects the behaviour.
#   * FactionStrategy the unresolved crime presses official control (§8 public
#     order driver).
#   * Combat    the gunfire downs a target through the authoritative Combat model;
#               the mutation is then readable by the HUD projection.
#
#   var I = load("res://scripts/core/Integration.gd")
#   var w = I.build_world(12345)              # full world, every channel wired
#   var r = I.crisis(w, block_id)             # drive the cascade, observe state
#   var hud = I.hud_snapshot(w, gang_id)      # UIState status panel for a target
#
# Deterministic: pure over seeded world state. Arrays are iterated in order; any
# list returned is sorted before it is compared/hashed, so the report is
# byte-identical across two separate Godot processes.

extends RefCounted

const INF_POLICE := 0.35

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _npcs() -> Object: return load("res://scripts/core/NPCs.gd")
static func _build() -> Object: return load("res://scripts/core/Buildings.gd")
static func _utils() -> Object: return load("res://scripts/core/Utilities.gd")
static func _aware() -> Object: return load("res://scripts/core/Awareness.gd")
static func _crime() -> Object: return load("res://scripts/core/Crime.gd")
static func _combat() -> Object: return load("res://scripts/core/Combat.gd")
static func _faction() -> Object: return load("res://scripts/core/FactionStrategy.gd")
static func _hud() -> Object: return load("res://scripts/core/UIState.gd")

# --- world construction (all shared-state channels wired) ---------------------

# Assemble the whole world with every module reading the SAME seed so each derives
# its own independent sub-seed ("npcs" for identities, "crime"/"awareness"/"combat"/
# "faction"/"hacks" from the master). Returns the shared state under one key.
static func build_world(seed: int, player = null) -> Dictionary:
	var city = _topo().create(seed)
	var npc_full = _npcs().create(city, seed)
	var npc_state := {"seed": seed, "npcs": npc_full["npcs"], "ephemerals": npc_full["ephemerals"]}
	# the player (if any) joins the shared state so Combat attaches a profile to it
	# and every channel reads the same protagonist.
	if player != null:
		npc_state["player"] = player
	var bg = _build().generate(city)
	var g = _utils().build(city, bg["buildings"], bg["connectors"], bg["skywalks"], bg["tunnels"])
	_utils().propagate(g)
	var aware = _aware().create(city, npc_state)
	var crime = _crime().create(city, npc_state)
	var combat = _combat().create(city, npc_state)
	var faction = _faction().create(city, npc_state, aware, crime)
	return {"seed": seed, "city": city, "npc_state": npc_state, "buildings": bg["buildings"],
		"utils": g, "aware": aware, "crime": crime, "combat": combat, "faction": faction,
		"player": npc_state.get("player", null)}

# --- the crisis ---------------------------------------------------------------

# Drive a full cascade through the shared-state channels and return a report of the
# OBSERVED consequences. The test asserts on this report; nothing here hard-codes a
# expected outcome — every value is read back out of the modules' state.
static func crisis(world: Dictionary, block_id: int = -1) -> Dictionary:
	var city = world["city"]
	var g = world["utils"]
	var B = _pick_block(world, block_id)

	# (1) the gunfire is a real crime with real evidence.
	var cid = _crime().register(world["crime"], {"kind": "gunfire", "block_id": B,
		"severity": 3, "evidence": {"observation": true}})
	var crime_rec = world["crime"]["crimes_by_id"].get(cid, {})
	var routed = _crime().route(world["crime"], crime_rec)
	var response = _crime().respond(world["crime"], routed)

	# (2) strike the block's utility supply. Cameras / lights / cell comms are all
	# downstream of the hub, so this ONE cut is observed by three systems.
	var cut = _blackout_block(g, B)
	var cameras_off = _sorted_cameras_off(g, B)

	# (3) the threat raises cop temperature -> disposition x temp selects behaviour.
	var cop = _first_alive(world, str(B), "police")
	var gang = _first_alive(world, str(B), "gang")
	var cop_temp := 0.0
	var response_action := "calm"
	if cop != "":
		cop_temp = _aware().add_threat(world["aware"], cop, 0.7)
		response_action = _aware().response_for(world["aware"], cop, {"present": true})

	# (4) the unresolved crime presses official control (faction channel).
	var pressure = _faction().crime_pressure(world["faction"], B)

	# (5) the gunfire downs a target through the authoritative Combat model
	# (a cop clears the threatening gang member with a baton/club).
	var combat_result := {}
	if cop != "" and gang != "":
		combat_result = _combat().attack(world["combat"], cop, gang, "club")

	# (6) cell comms now require the block's data (gone); radios are independent.
	var cell_ok = true
	var radio_ok = false
	if cop != "":
		cell_ok = _aware().can_communicate(world["aware"], cop, "cell", g)
		radio_ok = _aware().can_communicate(world["aware"], cop, "radio", g)

	return {"block_id": B, "block_wealth": float(city["_indexes"]["wealth"].get(B, 0.0)),
		"gunfire": {"crime_id": cid, "routing": routed.get("routing"),
			"escalation": routed.get("escalation"), "units": response.get("units", [])},
		"power_cut": {"links_cuted": _sorted(cut), "cameras_off": cameras_off,
			"hub_outaged": _hub_outaged(g, B),
			"evidence_recording": not _has_live_camera(g, B)},
		"awareness": {"cop": cop, "temperature": cop_temp, "response": response_action},
		"comms": {"cell_ok": cell_ok, "radio_ok": radio_ok},
		"faction": {"crime_pressure": pressure},
		"combat": combat_result}

# HUD projection for a target after the crisis — closes M17's projection loop.
static func hud_snapshot(world: Dictionary, combat_player_id: String) -> Dictionary:
	var world_dict := {
		"combat": world["combat"],
		"combat_player_id": combat_player_id,
		"talents": {"search": 0.5, "hacking": 0.5, "strength": 0.5,
			"stealth": 0.5, "appraisal": 0.5, "driving": 0.5},
	}
	var Inv = _hud().inventory_panel(world_dict)
	return _hud().status_panel(world_dict, Inv)

# --- helpers ------------------------------------------------------------------

# Richest block that has a camera AND police presence; falls back to the richest
# block that merely has a camera. Deterministic (blocks iterated in id order).
static func _pick_block(world: Dictionary, block_id: int) -> int:
	var city = world["city"]
	var g = world["utils"]
	var cam_blocks := {}
	for did in g["device_ids"]:
		var c = g["comp_by_id"][did]
		if c["device"] == "camera":
			cam_blocks[c["block"]] = true
	var B := -1
	var best_w := -1.0
	var any_cam := -1
	for b in city["blocks"]:
		if cam_blocks.has(b["id"]):
			if any_cam < 0:
				any_cam = int(b["id"])
			if _topo().influence(city, "police", b["id"]) >= INF_POLICE and b["wealth"] > best_w:
				best_w = b["wealth"]
				B = int(b["id"])
	return B if B >= 0 else any_cam

# Cut the block's own supply links (feed + backbone) WITHOUT touching the
# downstream trunk branches, so the hub is isolated and everything downstream
# (cameras, lights, cell comms) outages as a consequence. Trunk links go hub ->
# building (they are demand, not supply) and are left intact.
static func _blackout_block(g: Dictionary, bid: int) -> Array:
	var hub_id = "hub_" + str(bid)
	var cut := []
	for lk in g["links"]:
		if (lk["from"] == hub_id or lk["to"] == hub_id) and lk["kind"] != "trunk":
			_utils().damage_link(g, lk["id"], int(lk["max_durability"]))
			cut.append(lk["id"])
	return cut

static func _sorted(arr: Array) -> Array:
	var out = arr.duplicate()
	out.sort()
	return out

# Camera ids on `bid` that are currently off (state read-back, not scripted).
static func _sorted_cameras_off(g: Dictionary, bid: int) -> Array:
	var off := []
	for did in g["device_ids"]:
		if g["comp_by_id"][did]["device"] == "camera" and g["comp_by_id"][did]["block"] == bid:
			if _utils().device_state(g, did) == "off":
				off.append(did)
	return _sorted(off)

static func _hub_outaged(g: Dictionary, bid: int) -> bool:
	var hub = g["comp_by_id"].get("hub_" + str(bid), {})
	# a hub's `outage` flag is never set (only devices compute it); isolation is
	# shown by the hub's supplied list being empty after propagate().
	return hub.get("supplied", []).is_empty() if hub.get("kind", "") == "hub" else false

# If every camera on the block is dark, there is no recording evidence left.
static func _has_live_camera(g: Dictionary, bid: int) -> bool:
	var total := 0
	var live := 0
	for did in g["device_ids"]:
		if g["comp_by_id"][did]["device"] == "camera" and g["comp_by_id"][did]["block"] == bid:
			total += 1
			if _utils().device_state(g, did) != "off":
				live += 1
	return total > 0 and live > 0

# First alive role NPC on `bid` with the given faction (or prefix, e.g. "gang").
static func _first_alive(world: Dictionary, bid: String, want: String) -> String:
	var ids := []
	for n in world["npc_state"]["npcs"]:
		var fac = str(n.get("faction", "")).to_lower()
		if n.get("alive", true) and (fac == want or fac.begins_with(want)) and str(n.get("block_id")) == bid:
			ids.append(n["id"])
	if ids.is_empty():
		return ""
	ids.sort()
	return str(ids[0])
