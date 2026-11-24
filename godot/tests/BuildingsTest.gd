# tests/BuildingsTest.gd — building + interior grammar + vertical connectors (M3).
# Verifies determinism, §3.2 interior grammar, §3.1 vertical traversal + skywalks,
# and the "every basement reaches a utility hub" invariant.
static func verify() -> Dictionary:
	var passed = 0
	var failed = 0
	var details = []

	var Topo = load("res://scripts/core/Topology.gd")
	var B = load("res://scripts/core/Buildings.gd")
	var c1 = Topo.create(12345)
	var c2 = Topo.create(12345)
	var c3 = Topo.create(999)
	var out1 = B.generate(c1)
	var out2 = B.generate(c2)
	var out3 = B.generate(c3)

	# ---- determinism (§2.1) ----
	if JSON.stringify(out1) == JSON.stringify(out2):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: same seed -> different buildings")
	if JSON.stringify(out1) != JSON.stringify(out3):
		passed += 1
	else:
		failed += 1
		details.append("FAIL: different seeds -> same buildings")

	var buildings: Array = out1["buildings"]
	var connectors: Array = out1["connectors"]
	var skywalks: Array = out1["skywalks"]
	var tunnels: Array = out1["tunnels"]
	var nblocks = c1["blocks"].size()

	# one building per block
	if buildings.size() == nblocks:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: building count " + str(buildings.size()) + " != blocks " + str(nblocks))

	# ---- flat indexes ----
	var room_by_id := {}
	var conn_by_room := {}
	var building_by_id := {}
	var block_by_id := {}
	for b in buildings:
		building_by_id[b["id"]] = b
		block_by_id[b["block_id"]] = b
	for b in buildings:
		for f in b["floors"]:
			for r in f["rooms"]:
				room_by_id[r["id"]] = {"room": r, "bid": b["id"], "floor": f["level"], "li": f["level_index"]}
				conn_by_room[r["id"]] = []

	for cn in connectors:
		if not conn_by_room.has(cn["from_room"]):
			conn_by_room[cn["from_room"]] = []
		if not conn_by_room.has(cn["to_room"]):
			conn_by_room[cn["to_room"]] = []
		conn_by_room[cn["from_room"]].append(cn)
		conn_by_room[cn["to_room"]].append(cn)

	var PRIVATE := {"bedroom": true, "private": true, "bathroom": true, "unit": true, "store": true, "workshop": true}

	# ---- per-building checks ----
	var any_fail = false
	for b in buildings:
		var floor_by_level := {}
		for f in b["floors"]:
			floor_by_level[f["level"]] = f
		# basement + ground exist
		if floor_by_level.has("basement") and floor_by_level.has("ground"):
			passed += 1
		else:
			failed += 1
			any_fail = true
			details.append("FAIL: " + b["id"] + " missing basement/ground")

		# ground lobby -> exactly one room + hall
		var ground = floor_by_level.get("ground")
		if ground != null:
			var lobby_id := ""
			for r in ground["rooms"]:
				if r["type"] == "lobby":
					lobby_id = r["id"]
					break
			var hall_n = 0
			var other_n = 0
			for d in room_by_id[lobby_id]["room"]["doors"]:
				if room_by_id[d]["room"]["type"] == "hall":
					hall_n += 1
				else:
					other_n += 1
			if lobby_id != "" and hall_n == 1 and other_n == 1 and room_by_id[lobby_id]["room"]["doors"].size() == 2:
				passed += 1
			else:
				failed += 1
				any_fail = true
				details.append("FAIL: " + b["id"] + " ground lobby -> " + str(hall_n) + " hall / " + str(other_n) + " room")

		# every circulation room reaches >=2 rooms + a stairwell
		for f in b["floors"]:
			var circ = room_by_id[f["hallroom"]]
			if circ == null:
				continue
			var n = circ["room"]["doors"].size()
			var has_stair = false
			for d in circ["room"]["doors"]:
				if room_by_id[d]["room"]["type"] == "stairwell":
					has_stair = true
			if n >= 2 and has_stair:
				passed += 1
			else:
				failed += 1
				any_fail = true
				details.append("FAIL: " + b["id"] + " floor " + str(f["level_index"]) + " circulation weak (n=" + str(n) + ",stair=" + str(has_stair))

		# stairs open onto circulation, never private rooms
		for f in b["floors"]:
			var st = room_by_id[f["stairroom"]]
			if st == null:
				continue
			var bad = false
			var hits_circ = false
			for d in st["room"]["doors"]:
				var t = room_by_id[d]["room"]["type"]
				if PRIVATE.has(t):
					bad = true
				if t == "hall" or t == "corridor":
					hits_circ = true
			if not bad and hits_circ:
				passed += 1
			else:
				failed += 1
				any_fail = true
				details.append("FAIL: " + b["id"] + " stair opens into private / no circulation")

		# whole building connected from ground lobby (doors + vertical connectors)
		if ground != null:
			var lobby_id := ""
			for r in ground["rooms"]:
				if r["type"] == "lobby":
					lobby_id = r["id"]
					break
			var visited := {}
			var stack := [lobby_id]
			while stack.size() > 0:
				var rid = stack.pop_back()
				if visited.has(rid):
					continue
				visited[rid] = true
				for d in room_by_id[rid]["room"]["doors"]:
					if not visited.has(d):
						stack.append(d)
				for cn in conn_by_room.get(rid, []):
					var nxt = cn["to_room"] if cn["from_room"] == rid else cn["from_room"]
					if not visited.has(nxt):
						stack.append(nxt)
			var total = 0
			for f in b["floors"]:
				total += f["rooms"].size()
			# +1 roof room on the top floor
			total += 1
			if visited.size() >= total - 1 and visited.has(lobby_id):
				passed += 1
			else:
				failed += 1
				any_fail = true
				details.append("FAIL: " + b["id"] + " not fully connected (visited=" + str(visited.size()) + ", rooms=" + str(total) + ")")

		# roof reachable by stair
		var has_roof = false
		for cn in connectors:
			if cn["to_floor"] == "roof" and cn["type"] == "stair" and building_by_id[b["id"]] != null:
				has_roof = true
		if has_roof:
			passed += 1
		else:
			failed += 1
			any_fail = true
			details.append("FAIL: " + b["id"] + " no stair to roof")

		# residential: central hall, units on both sides
		if b["zoning"] == "residential":
			var ups := []
			for k in floor_by_level.keys():
				if k.is_valid_int() and int(k) >= 1:
					ups.append(int(k))
			if ups.size() > 0:
				var hf = floor_by_level[str(ups[ups.size() - 1])]
				var left := false
				var right := false
				for d in room_by_id[hf["hallroom"]]["room"]["doors"]:
					if room_by_id[d]["room"]["type"] == "bedroom":
						var rx = room_by_id[d]["room"]["x"]
						if rx < 50.0:
							left = true
						else:
							right = true
				if left and right:
					passed += 1
				else:
					failed += 1
					any_fail = true
					details.append("FAIL: " + b["id"] + " residential units not on both sides")
			else:
				passed += 1
		else:
			passed += 1

		# corporate: reception/service below, cubicles, exec/private above (§3.2)
		if b["zoning"] == "corporate":
			var ground_floor = floor_by_level.get("ground")
			var ups := []
			for k in floor_by_level.keys():
				if k.is_valid_int() and int(k) >= 1:
					ups.append(int(k))
			ups.sort()
			var has_rec := false
			if ground_floor != null and _floor_has(b, ground_floor, "reception"):
				has_rec = true
			elif ups.size() > 0 and _floor_has(b, floor_by_level[str(ups[0])], "reception"):
				has_rec = true
			var has_cubicle = false
			for u in ups:
				if _floor_has(b, floor_by_level[str(u)], "cubicle"):
					has_cubicle = true
					break
			var top = floor_by_level[str(ups[ups.size() - 1])] if ups.size() > 0 else null
			var has_exec = ups.size() >= 2 and top != null and _floor_has(b, top, "private")
			var ok_c = has_rec and has_cubicle
			if ups.size() >= 2:
				ok_c = ok_c and has_exec
			if ok_c:
				passed += 1
			else:
				failed += 1
				any_fail = true
				details.append("FAIL: " + b["id"] + " corporate grammar (rec=" + str(has_rec) + ",cube=" + str(has_cubicle) + ",exec=" + str(has_exec) + ")")
		else:
			passed += 1

	# ---- basement tunnels: every basement reaches a hub (single connected graph) ----
	var tunnel_room_adj := {}
	for t in tunnels:
		if not tunnel_room_adj.has(t["room_a"]):
			tunnel_room_adj[t["room_a"]] = []
		if not tunnel_room_adj.has(t["room_b"]):
			tunnel_room_adj[t["room_b"]] = []
		tunnel_room_adj[t["room_a"]].append(t["room_b"])
		tunnel_room_adj[t["room_b"]].append(t["room_a"])
	var util_rooms := []
	for b in buildings:
		for uid in b["basements"]:
			util_rooms.append(uid)
	var start_room = util_rooms[0]
	var tvisited := {}
	var tstack := [start_room]
	while tstack.size() > 0:
		var rid = tstack.pop_back()
		if tvisited.has(rid):
			continue
		tvisited[rid] = true
		for n in tunnel_room_adj.get(rid, []):
			if not tvisited.has(n):
				tstack.append(n)
	if tvisited.size() == util_rooms.size():
		passed += 1
	else:
		failed += 1
		details.append("FAIL: basement tunnels not all connected to hub (visited=" + str(tvisited.size()) + "/" + str(util_rooms.size()) + ")")

	var link_ok = true
	for b in buildings:
		var n = b["tunnel_links"].size()
		if n < 1 or n > 3:
			link_ok = false
	if link_ok:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: some building has 0 or >3 tunnel links")
	var hub_ok = true
	for b in buildings:
		if not b["hub_reached"]:
			hub_ok = false
	if hub_ok:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: some building reports not hub-connected")

	# ---- skywalks have valid endpoints in valid buildings ----
	if skywalks.size() > 0:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: no skywalks generated")
	var sky_ok = true
	for s in skywalks:
		if not room_by_id.has(s["endpoint_a"]) or not room_by_id.has(s["endpoint_b"]):
			sky_ok = false
		elif not block_by_id.has(s["building_a"]) or not block_by_id.has(s["building_b"]):
			sky_ok = false
		elif s["over_road"] != true:
			sky_ok = false
	if sky_ok:
		passed += 1
	else:
		failed += 1
		details.append("FAIL: skywalk endpoints/buildings invalid")

	return {"passed": passed, "failed": failed, "details": details}

static func _floor_has(b: Dictionary, f: Dictionary, type: String) -> bool:
	for r in f["rooms"]:
		if r["type"] == type:
			return true
	return false
