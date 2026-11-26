# core/Renderer.gd — M16: draw-range streaming + camera + layer culling.
#
# A thin reader over authoritative Topology (§13: the engine owns state, the
# renderer only reads it). Implements §2.1 streaming: blocks stream IN as they
# enter draw range, unload when they leave; building interiors generate on
# APPROACH (a wider radius than draw range) so they exist before the block is
# fully on screen. Camera follows the player and culls off-screen blocks; layer
# culling shows only the active traversal floor (basement / ground / skywork).
#
# Deterministic (§2.1): pure function of (city, player world pos, radii). Load
# order is sorted by distance then block id — reproducible across processes.
# No RNG. The visual draw (economical 2D-isometric rects) is a separate node that
# consumes these sets; this module is the logic and is headlessly testable.
#
#   var R = load("res://scripts/core/Renderer.gd")
#   var city = Topology.create(seed)
#   var in_range = R.draw_range(city, 450.0, 650.0, R.DRAW_RADIUS)   # [bid,...]
#   var stream = R.update(city, 450.0, 650.0, loaded, stream_state)  # {in,out,generated,visible}
extends RefCounted

# Fixed draw/approach radii in block units (§16: exact LOD/range are P2 — start
# with a fixed draw range, expand later). Interior generation reaches one block
# farther than draw so rooms exist before the block fully on-screen.
const DRAW_RADIUS := 3.0
const APPROACH_RADIUS := 4.0

static func _sb() -> Object: return load("res://scripts/core/SeedBank.gd")
static func _topo() -> Object: return load("res://scripts/core/Topology.gd")

# distance between two blocks, in block units (1.0 == one block apart centre-to-centre)
static func distance_blocks(city: Dictionary, a: int, b: int) -> float:
	var ca = _topo().block_center(int(a))
	var cb = _topo().block_center(int(b))
	var dx = ca[0] - cb[0]
	var dy = ca[1] - cb[1]
	return sqrt(dx * dx + dy * dy) / _topo().BLOCK_SIZE

# nearest block to a world position (the block the player is "in")
static func player_block(city: Dictionary, wx: float, wy: float) -> int:
	var best := -1
	var best_d := 1e9
	for b in city.get("blocks", []) as Array:
		var c = _topo().block_center(int(b["id"]))
		var d = (c[0] - wx) * (c[0] - wx) + (c[1] - wy) * (c[1] - wy)
		if d < best_d:
			best_d = d
			best = int(b["id"])
	return best

# all block ids within `radius` (block units) of the player, sorted by distance
# then id — deterministic load order.
static func draw_range(city: Dictionary, wx: float, wy: float, radius: float) -> Array:
	var out: Array = []
	var pb = player_block(city, wx, wy)
	for b in city.get("blocks", []) as Array:
		var bid = int(b["id"])
		if distance_blocks(city, pb, bid) <= radius:
			out.append([distance_blocks(city, pb, bid), bid])
	out.sort_custom(func(a, c): return a[0] < c[0] or (a[0] == c[0] and a[1] < c[1]))
	var ids: Array = []
	for pair in out:
		ids.append(pair[1])
	return ids

# --- streaming engine --------------------------------------------------------
# `stream` is the mutable per-run state: {"loaded": [block ids], "generated": [block ids]}.
#   "loaded"  = blocks streamed in (draw range).
#   "generated" = blocks whose interiors have been built (approach range).
# update() returns the deltas for this tick: {"in":[...], "out":[...], "generated":[...], "visible":[...]}.
static func update(city: Dictionary, wx: float, wy: float, stream: Dictionary,
		draw_r: float = DRAW_RADIUS, approach_r: float = APPROACH_RADIUS) -> Dictionary:
	var loaded = (stream.get("loaded", []) as Array).duplicate()
	var generated = (stream.get("generated", []) as Array).duplicate()
	var in_range = draw_range(city, wx, wy, draw_r)
	var reach = draw_range(city, wx, wy, approach_r)

	var to_load: Array = []
	for bid in in_range:
		if not loaded.has(bid):
			to_load.append(bid)
			loaded.append(bid)
	var just_generated: Array = []
	for bid in reach:
		if not generated.has(bid):
			just_generated.append(bid)
			generated.append(bid)

	var to_unload: Array = []
	for bid in loaded.duplicate():
		if not in_range.has(bid):
			to_unload.append(bid)
			loaded.remove_at(loaded.find(bid))

	stream["loaded"] = loaded
	stream["generated"] = generated
	return {"in": to_load, "out": to_unload, "generated": just_generated, "visible": loaded}

# convenience: advance streaming in one call (creates/returns a fresh stream)
static func fresh_stream() -> Dictionary:
	return {"loaded": [], "generated": [], "_gen_prev": []}

static func loaded(city: Dictionary, wx: float, wy: float, stream: Dictionary, draw_r: float = DRAW_RADIUS) -> Array:
	return draw_range(city, wx, wy, draw_r)

# --- camera ------------------------------------------------------------------
# A block is on screen if its centre is within `view_radius` (world units) of the
# camera (which follows the player). Off-screen blocks are not drawn.
static func on_screen(city: Dictionary, cam_wx: float, cam_wy: float, bid: int, view_radius: float) -> bool:
	var c = _topo().block_center(int(bid))
	var dx = c[0] - cam_wx
	var dy = c[1] - cam_wy
	return (dx * dx + dy * dy) <= view_radius * view_radius

# --- layer culling -----------------------------------------------------------
# `floors` maps bid -> array of floor indices present in that block (§3.2:
# basement, ground, second, roof). The camera shows one active layer at a time;
# cull() returns the on-screen blocks that actually have the active floor.
static func cull_layer(city: Dictionary, cam_wx: float, cam_wy: float, floors: Dictionary,
		active_layer: int, view_radius: float) -> Array:
	var out: Array = []
	for b in city.get("blocks", []) as Array:
		var bid = int(b["id"])
		if not on_screen(city, cam_wx, cam_wy, bid, view_radius):
			continue
		var fl = floors.get(bid, []) as Array
		if fl.has(active_layer):
			out.append(bid)
	return out

# --- rendering (thin reader) -------------------------------------------------
# Pure screen-space projection the render node consumes: for every on-screen,
# in-range, layer-culled loaded block, emit a draw primitive {bid, x, y, w, h,
# zone} in camera-relative screen coords (camera at player => block offset from
# screen centre). The Node2D draws these; nothing here touches a display, so it
# is headlessly testable. `active_layer`/`floors` filter which floor is visible.
static func renderables(city: Dictionary, cam_wx: float, cam_wy: float,
		loaded: Array, floors: Dictionary, active_layer: int, view_radius: float) -> Array:
	var out: Array = []
	for b in city.get("blocks", []) as Array:
		var bid = int(b["id"])
		if not loaded.has(bid):
			continue
		var c = _topo().block_center(bid)
		if not on_screen(city, cam_wx, cam_wy, bid, view_radius):
			continue
		if not floors.get(bid, []).has(active_layer):
			continue
		out.append({"bid": bid, "x": c[0] - cam_wx, "y": c[1] - cam_wy,
			"w": _topo().BLOCK_SIZE, "h": _topo().BLOCK_SIZE, "zone": b.get("zoning", "")})
	return out

# --- determinism -------------------------------------------------------------
# stable hash of the in-range set + generation frontier — used to prove the
# streaming is byte-identical across processes (like the other modules' fingerprints).
static func fingerprint(city: Dictionary, wx: float, wy: float, stream: Dictionary) -> int:
	var H = load("res://scripts/core/Hashing.gd")
	var in_ids = draw_range(city, wx, wy, DRAW_RADIUS)
	var gen_ids = stream.get("generated", []) as Array
	var seed = H.fnv1a_32(str(in_ids) + "|" + str(gen_ids))
	return seed
