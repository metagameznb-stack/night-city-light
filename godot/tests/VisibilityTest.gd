# tests/VisibilityTest.gd — M20: lighting & visibility field (logic).
# Lit sources come from the physics graph and go dark when power is cut; ambient,
# vision modes, effective radius, concealment and camera detection are all pure
# functions of (physics g, city, vision state, hour) => deterministic/byte-identical.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var U = load("res://scripts/core/Utilities.gd")
	var B = load("res://scripts/core/Buildings.gd")
	var V = load("res://scripts/core/Visibility.gd")

	var city = Topo.create(20261124)
	var npc_state = {"seed": 20261124, "npcs": [], "ephemerals": []}
	var bg = B.generate(city)
	var g = U.build(city, bg["buildings"], bg["connectors"], bg["skywalks"], bg["tunnels"])
	U.propagate(g)

	var hour := 23.0  # deep night — ambient dominated by artificial light

	# --- light sources are read from physics, placed at real coords ------------
	var srcs = V.light_sources(g, city)
	TOP.call("light_sources: at least one street light is lit at build time", srcs.size() >= 1)
	var has_sl = false
	for s in srcs:
		if s["device"] == "street_light":
			has_sl = true
			if not s.has("x") or not s.has("y"):
				TOP.call("light_source: carries world coordinates", false)
			if float(s["radius"]) <= 0.0:
				TOP.call("light_source: positive radius", false)
	TOP.call("light_sources: street lights present", has_sl)
	# every source is actually lit (powered) at build time
	for s in srcs:
		if U.device_state(g, s["id"]) != "on":
			TOP.call("light_source "+s["id"]+" is powered/on", false)
	TOP.call("light_sources: all listed sources are powered/on", true)

	# --- determinism: identical cities => identical lit field ------------------
	var city2 = Topo.create(20261124)
	var bg2 = B.generate(city2)
	var g2 = U.build(city2, bg2["buildings"], bg2["connectors"], bg2["skywalks"], bg2["tunnels"])
	U.propagate(g2)
	TOP.call("determinism: identical light source sets across two fresh cities",
		V.light_sources(g, city) == V.light_sources(g2, city2))
	TOP.call("determinism: identical fingerprint across two fresh cities",
		V.fingerprint(g, city, hour) == V.fingerprint(g2, city2, hour))
	# identical physics => identical visibility field (both fully lit, pre-cut)
	var fb = [0.0, 3.0 * Topo.BLOCK_SIZE, 0.0, 3.0 * Topo.BLOCK_SIZE]
	TOP.call("determinism: identical compute_field across two fresh cities",
		V.compute_field(g, city, V.default_vision(), hour, fb[0], fb[1], fb[2], fb[3], 50.0)
			== V.compute_field(g2, city2, V.default_vision(), hour, fb[0], fb[1], fb[2], fb[3], 50.0))

	# --- ambient follows time of day -------------------------------------------
	TOP.call("ambient_at_hour: night is darker than midday",
		V.ambient_at_hour(3.0) < V.ambient_at_hour(13.0))
	TOP.call("ambient_at_hour: night floor is very low", V.ambient_at_hour(23.0) < 0.12)

	# --- ambient is higher under a lamp than in open darkness (night) ----------
	# find a still-lit source and compare its centre to a far, lightless point
	var lit_center := [0.0, 0.0]
	var far_point := [0.0, 0.0]
	for s in V.light_sources(g, city):
		lit_center = [float(s["x"]), float(s["y"])]
		break
	# a point half a block (50u) east — equidistant between two lamps, just past
	# either lamp's radius => genuinely dark at night (lamps sit every 100u).
	far_point = [lit_center[0] + 50.0, lit_center[1]]
	var near = V.ambient_at(g, city, V.default_vision(), lit_center[0], lit_center[1], hour)
	var away = V.ambient_at(g, city, V.default_vision(), far_point[0], far_point[1], hour)
	TOP.call("ambient_at: under a lamp is brighter than open darkness at night", near > away)
	TOP.call("ambient_at: a lit point is above the bare night floor", near > V.ambient_at_hour(hour))

	# --- vision modes ----------------------------------------------------------
	var bare = V.default_vision()
	TOP.call("vision_mode: midday is 'day' for bare eyes",
		V.vision_mode(bare, V.ambient_at_hour(13.0)) == "day")
	TOP.call("vision_mode: bare eyes at night are 'dark'",
		V.vision_mode(bare, V.ambient_at_hour(23.0)) == "dark")
	var torch = V.with_torch(V.default_vision())
	TOP.call("vision_mode: torch on at night => 'torch'",
		V.vision_mode(torch, 0.03) == "torch")
	var nvg = V.with_night_vision(V.default_vision())
	TOP.call("vision_mode: NVG at night => 'night_vision'",
		V.vision_mode(nvg, 0.03) == "night_vision")
	var th = V.with_thermal(V.default_vision())
	TOP.call("vision_mode: thermal at night => 'thermal'",
		V.vision_mode(th, 0.03) == "thermal")
	# equipment-less flags behave: has_thermal off even if the toggle is set off
	var no_gear = V.default_vision()
	TOP.call("vision_mode: thermal toggle off + no optics => 'dark' (no fake vision)",
		V.vision_mode(no_gear, 0.03) == "dark")

	# --- effective visibility radius ordering ----------------------------------
	var night_ambient := 0.03
	TOP.call("visibility_radius: bare eyes at night are stumbling-blind",
		V.visibility_radius(bare, night_ambient) < 15.0)
	TOP.call("visibility_radius: torch sees farther than bare eyes at night",
		V.visibility_radius(torch, night_ambient) > V.visibility_radius(bare, night_ambient))
	TOP.call("visibility_radius: NVG sees farther than a torch at night",
		V.visibility_radius(nvg, night_ambient) > V.visibility_radius(torch, night_ambient))
	TOP.call("visibility_radius: midday beats every optic",
		V.visibility_radius(bare, V.ambient_at_hour(13.0)) > V.visibility_radius(nvg, night_ambient))

	# --- concealment: dark + no torch hides you; light + torch exposes you -------
	var dark_no_torch = V.default_vision()
	var lit_bare = V.default_vision()
	var lit_torch = V.with_torch(V.default_vision())
	TOP.call("concealment: standing in a lamp makes you hard to miss",
		V.concealment(lit_bare, 0.2, true) < V.concealment(dark_no_torch, 0.03, false))
	TOP.call("concealment: a torch lowers concealment even in the light",
		V.concealment(lit_torch, 0.05, true) < V.concealment(lit_bare, 0.05, true))
	TOP.call("concealment: fully dark, bare, off-lamp => well concealed",
		V.concealment(dark_no_torch, 0.03, false) > 0.5)

	# --- camera detection bridges visibility back to security ------------------
	# find a camera; test a player hidden in darkness vs one standing in a lamp
	var cam_id = ""
	var cam_pos = [0.0, 0.0]
	var by = g["comp_by_id"]
	for cid in g["device_ids"]:
		if by.has(cid) and by[cid].get("device") == "camera":
			cam_id = cid; cam_pos = [float(by[cid]["x"]), float(by[cid]["y"])]
			break
	TOP.call("camera: a camera exists in the graph", cam_id != "")
	if cam_id != "":
		# (a) player tucked in deep darkness, away from lamps => concealed
		var hidden_pt = [cam_pos[0] + 3.0 * Topo.BLOCK_SIZE, cam_pos[1] + 3.0 * Topo.BLOCK_SIZE]
		var hid = V.camera_sees(g, city, V.default_vision(), cam_id, hidden_pt[0], hidden_pt[1], hour)
		# (b) player standing right under a lit lamp near the camera => exposed
		var lit_src = {"x": cam_pos[0], "y": cam_pos[1]}
		for s in V.light_sources(g, city):
			var d2 = sqrt(pow(s["x"] - cam_pos[0], 2) + pow(s["y"] - cam_pos[1], 2))
			if d2 < s["radius"] + 40.0:
				lit_src = s; break
		var lit_pt = [float(lit_src["x"]), float(lit_src["y"])]
		var seen = V.camera_sees(g, city, V.default_vision(), cam_id, lit_pt[0], lit_pt[1], hour)
		TOP.call("camera_sees: hidden-in-darkness player is NOT registered", not hid["seen"])
		TOP.call("camera_sees: a player in a lamp IS registered by the camera", seen["seen"])
		TOP.call("camera_sees: clarity is higher when the player is in the light",
			seen["clarity"] > hid["clarity"])

	# --- cutting power goes dark (the coupling Mike sketched) ------------------
	var sl_id = ""
	for s in V.light_sources(g, city):
		if s["device"] == "street_light":
			sl_id = s["id"]; break
	var link_id = ""
	for lk in g["links"]:
		if lk["to"] == sl_id and lk.get("carries", []).has("power"):
			link_id = lk["id"]
			break
	TOP.call("power_test: found the street light + a power link to cut", sl_id != "" and link_id != "")
	if link_id != "":
		U.damage_link(g, link_id, 5)   # sever the power path; propagate runs inside
		TOP.call("power_cut: the severed street light reports 'dark'",
			U.device_state(g, sl_id) == "dark")
		var lit_now = false
		for s in V.light_sources(g, city):
			if s["id"] == sl_id:
				lit_now = true
		TOP.call("power_cut: a dark street light is no longer a light source", not lit_now)

	# --- compute_field: a clean rectangular grid of status cells ----------------
	var field = V.compute_field(g, city, V.default_vision(), hour,
		0.0, 3.0 * Topo.BLOCK_SIZE, 0.0, 3.0 * Topo.BLOCK_SIZE, 50.0)
	var rows = field.size()
	var cols := 0
	if rows > 0:
		cols = field[0].size()
	TOP.call("compute_field: rectangular grid (rows==cols for a square bbox)", rows == cols)
	TOP.call("compute_field: every cell carries mode + radius + ambient",
		rows > 0 and field[0][0].has("mode") and field[0][0].has("radius") and field[0][0].has("ambient"))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}
