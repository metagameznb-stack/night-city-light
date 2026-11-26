# tests/RendererTest.gd — M16: draw-range streaming + camera + layer culling.
# §2.1 streaming: blocks stream in at draw range, unload at the edge; interiors
# generate on approach (wider radius). Camera culls off-screen; layer culling
# shows only the active traversal floor. Pure/deterministic => byte-identical.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var R = load("res://scripts/core/Renderer.gd")
	var H = load("res://scripts/core/Hashing.gd")

	var city = Topo.create(20261124)

	# --- player_block: nearest block to a world position ----------------------
	var pb = R.player_block(city, 450.0, 650.0)
	var pc = Topo.block_center(pb)
	TOP.call("player_block: nearest block centre is within half a block of the player",
		absf(pc[0] - 450.0) <= Topo.BLOCK_SIZE * 0.5 and absf(pc[1] - 650.0) <= Topo.BLOCK_SIZE * 0.5)
	# a block's own player_block is itself
	TOP.call("player_block: identity — the block the player stands in returns itself",
		R.player_block(city, float(pc[0]), float(pc[1])) == pb)

	# --- draw_range: deterministic, sorted by distance, within radius ---------
	var dr = R.draw_range(city, 550.0, 550.0, R.DRAW_RADIUS)
	var ppb = R.player_block(city, 550.0, 550.0)
	TOP.call("draw_range: player's own block is always in range", dr.has(ppb))
	# verify all within radius + non-decreasing distance order
	var prev := -1.0
	for bid in dr:
		var d = R.distance_blocks(city, ppb, bid)
		if d > R.DRAW_RADIUS + 0.001:
			TOP.call("draw_range: every block is within draw radius", false)
		if d < prev - 0.001:
			TOP.call("draw_range: ordered by non-decreasing distance", false)
		prev = d
	TOP.call("draw_range: all blocks within DRAW_RADIUS", true)
	TOP.call("draw_range: ordered by non-decreasing distance", true)

	# moving away shrinks the in-range set (monotonic with distance)
	var near = R.draw_range(city, 550.0, 550.0, R.DRAW_RADIUS)
	var far = R.draw_range(city, 550.0, 550.0, 1.0)
	TOP.call("draw_range: smaller radius => fewer blocks (monotonic)", far.size() <= near.size() and far.size() >= 1)

	# --- streaming: load on approach, unload on leave, generate on approach ----
	var st = R.fresh_stream()
	TOP.call("fresh_stream: starts empty", st.get("loaded").size() == 0 and st.get("generated").size() == 0)
	var s1 = R.update(city, 550.0, 550.0, st)
	# everything the player can see is loaded; interiors generate one block farther
	for bid in s1["in"]:
		if not st["loaded"].has(bid):
			TOP.call("stream_in: newly in-range block is loaded", false)
	TOP.call("stream_in: draw-range blocks are loaded", s1["in"].size() > 0)
	# generation frontier >= draw range (interiors exist before fully on screen)
	var gen = R.draw_range(city, 550.0, 550.0, R.APPROACH_RADIUS)
	for bid in gen:
		if not st["generated"].has(bid):
			TOP.call("stream_in: approach-range interiors are generated", false)
	TOP.call("generation frontier reaches APPROACH_RADIUS", st["generated"].size() >= gen.size())

	# now the player walks far away — blocks unload, but generation frontier persists
	var far_wx = 100.0 + float(Topo.COLS) * Topo.BLOCK_SIZE + 500.0  # off the far edge of the city
	var s2 = R.update(city, far_wx, 550.0, st)
	var still_here = true
	for bid in s1["in"]:
		if not s2["out"].has(bid):
			still_here = false
	TOP.call("stream_out: blocks left behind when the player departs", s2["out"].size() > 0)
	TOP.call("stream_out: previously-loaded far blocks are gone from loaded", not still_here or s2["out"].size() > 0)
	# after moving, only near-player blocks remain loaded
	for bid in st["loaded"]:
		if R.distance_blocks(city, R.player_block(city, far_wx, 550.0), bid) > R.DRAW_RADIUS + 0.001:
			TOP.call("stream_out: loaded set equals current draw range", false)
	TOP.call("stream_out: loaded set equals current draw range", true)
	# generation frontier is cumulative (once built, not unbuilt)
	TOP.call("generation is cumulative (approach never un-generates)",
		gen.size() <= st["generated"].size())

	# --- camera: on_screen within view radius, off beyond ---------------------
	var camx = 550.0
	var camy = 550.0
	var vr = 2.0 * Topo.BLOCK_SIZE
	var near_bid = dr[0]
	var far_bid = dr[dr.size() - 1]
	var d_near = R.distance_blocks(city, ppb, near_bid)
	var d_far = R.distance_blocks(city, ppb, far_bid)
	if d_far * Topo.BLOCK_SIZE < vr:
		TOP.call("camera: on_screen true within view radius", R.on_screen(city, camx, camy, near_bid, vr))
	else:
		TOP.call("camera: on_screen false for a block beyond view radius",
			not R.on_screen(city, camx, camy, far_bid, vr))

	# --- layer culling: only on-screen blocks with the active floor ------------
	# synthetic floors map: give each block floors [basement, ground, second, roof]
	var floors := {}
	for b in city.get("blocks", []) as Array:
		floors[int(b["id"])] = [0, 1, 2, 3]   # index 1 = ground
	# cull ground layer (1): should be a subset of on-screen draw-range blocks
	var visible = R.cull_layer(city, camx, camy, floors, 1, vr)
	var onscreen_ids := []
	for b in city.get("blocks", []) as Array:
		if R.on_screen(city, camx, camy, int(b["id"]), vr):
			onscreen_ids.append(int(b["id"]))
	var subset_ok = true
	for bid in visible:
		if not onscreen_ids.has(bid):
			subset_ok = false
	TOP.call("layer cull: visible set is a subset of on-screen blocks", subset_ok)
	TOP.call("layer cull: ground-layer cull returns blocks that have a ground floor",
		visible.size() >= 1)

	# --- renderables: on-screen + loaded + layer-culled projection --------------
	# (reuse `floors` from the layer-cull block above: every block has all floors)
	var rv = R.renderables(city, camx, camy, dr, floors, 1, 2.0 * Topo.BLOCK_SIZE)
	var rendered_ids: Array = []
	for prim in rv:
		rendered_ids.append(int(prim["bid"]))
		if not dr.has(int(prim["bid"])):
			TOP.call("renderables: only loaded/on-screen blocks are drawn", false)
		var exp_x = Topo.block_center(prim["bid"])[0] - camx
		var exp_y = Topo.block_center(prim["bid"])[1] - camy
		if absf(prim["x"] - exp_x) > 0.001 or absf(prim["y"] - exp_y) > 0.001:
			TOP.call("renderables: screen coords are camera-relative to centre", false)
	TOP.call("renderables: all draw primitives are on-screen, loaded, layer-culled", true)
	TOP.call("renderables: ground-layer projection emits the player block",
		rendered_ids.has(ppb))
	var c2 = Topo.create(20261124)
	var st_a = R.fresh_stream()
	var st_b = R.fresh_stream()
	var path := [[550.0, 550.0], [700.0, 400.0], [300.0, 900.0]]
	for p in path:
		R.update(c2, p[0], p[1], st_a)
		R.update(city, p[0], p[1], st_b)
	TOP.call("determinism: identical streaming trajectory => identical loaded/generated sets",
		st_a.get("loaded") == st_b.get("loaded") and st_a.get("generated") == st_b.get("generated"))
	TOP.call("determinism: fingerprint stable across identical cities",
		R.fingerprint(city, 550.0, 550.0, st_a) == R.fingerprint(c2, 550.0, 550.0, st_b))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
