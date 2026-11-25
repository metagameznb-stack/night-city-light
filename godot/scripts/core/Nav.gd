# core/Nav.gd — navigation graph across the 3 traversal layers + A* pathfinding (§3.2, §3.3, §4.1).
#
# Three linked layers (§3.2): underground basement/tunnel system, street/ground
# floors, and elevated skywalks linking upper floors. Movement + cover logic must
# update immediately when cover/pathways break (§3.3) — so the graph supports
# live node/edge blocking and A* re-routes around damage.
#
# Deterministic geometry => reproducible, no RNG. Every edge weight is the
# Euclidean distance between room centers, which makes straight-line distance an
# admissible (and consistent) A* heuristic and guarantees optimal paths.
#
#   var Nav = load("res://scripts/core/Nav.gd")
#   var g  = Nav.build_graph(city, B.generate(city))   # integrated 3-layer graph
#   var p  = Nav.find_path(g, start_room, goal_room)    # [rid,...] or null
#   Nav.block_room(g, rid) / Nav.block_edge(g, a, b)    # damage -> re-route
#
#   {"nodes": {rid: {x,y,blocked}}, "adj": {rid: {nb: weight}},
#    "floor_of": {rid: level_index}, "layer_of": {rid: layer}, "edges": [...],
#    "broken_edges": {}}

extends RefCounted

const LAYER_UNDERGROUND := "underground"   # basement
const LAYER_STREET := "street"            # ground
const LAYER_SKY := "sky"                  # upper floors + roof

# --- graph construction -----------------------------------------------------

static func build_graph(city: Dictionary, buildings_out: Dictionary) -> Dictionary:
	var buildings: Array = buildings_out["buildings"]
	var nodes := {}     # rid -> {"x":cx, "y":cy, "blocked":false}
	var adj := {}       # rid -> {nb: weight}
	var floor_of := {}  # rid -> level_index (int; basement is -1)
	var layer_of := {}  # rid -> layer constant
	var edges := []     # {a, b, type} for integrity checks / debugging
	var broken_edges := {}

	# register every room with its center, floor and layer
	for b in buildings:
		for f in b["floors"]:
			var li := int(f["level_index"])
			var layer := LAYER_SKY
			if f["level"] == "basement":
				layer = LAYER_UNDERGROUND
			elif f["level"] == "ground":
				layer = LAYER_STREET
			for r in f["rooms"]:
				var rid = r["id"]
				var cx := float(r["x"]) + float(r["w"]) / 2.0
				var cy := float(r["y"]) + float(r["h"]) / 2.0
				nodes[rid] = {"x": cx, "y": cy, "blocked": false}
				adj[rid] = {}
				floor_of[rid] = li
				layer_of[rid] = layer

	# interior door edges (adjacent rooms on the same floor)
	for b in buildings:
		for f in b["floors"]:
			for r in f["rooms"]:
				var rid = r["id"]
				for d in r["doors"]:
					_add_edge(adj, edges, nodes, rid, d, "door")

	# vertical connectors (stair / elevator) — layer transitions within a building
	for cn in buildings_out["connectors"]:
		_add_edge(adj, edges, nodes, cn["from_room"], cn["to_room"], cn["type"])

	# skywalks — cross-building links between upper floors (may be at different heights)
	for s in buildings_out["skywalks"]:
		_add_edge(adj, edges, nodes, s["endpoint_a"], s["endpoint_b"], "skywalk")

	# tunnels — cross-building links between basements (the §3.1 hub backbone)
	for t in buildings_out["tunnels"]:
		_add_edge(adj, edges, nodes, t["room_a"], t["room_b"], "tunnel")

	return {"nodes": nodes, "adj": adj, "floor_of": floor_of, "layer_of": layer_of,
			"edges": edges, "broken_edges": broken_edges}

static func _add_edge(adj: Dictionary, edges: Array, nodes: Dictionary, a: String, b: String, etype: String) -> void:
	if not nodes.has(a) or not nodes.has(b):
		return
	if adj[a].has(b):
		return  # door edges are added twice (once per endpoint); keep the first weight
	var na = nodes[a]
	var nb = nodes[b]
	var dx = na["x"] - nb["x"]
	var dy = na["y"] - nb["y"]
	var w = sqrt(dx * dx + dy * dy)
	adj[a][b] = w
	adj[b][a] = w
	edges.append({"a": a, "b": b, "type": etype})

# --- A* pathfinding (optimal; consistent heuristic) -------------------------

static func find_path(graph: Dictionary, start: String, goal: String):
	var r = _astar(graph, start, goal, true)
	return r["path"] if r["found"] else null

# Optimal cost via Dijkstra (A* with the heuristic disabled). -1 if unreachable.
static func shortest_cost(graph: Dictionary, start: String, goal: String) -> float:
	return _astar(graph, start, goal, false)["cost"]

static func _astar(graph: Dictionary, start: String, goal: String, use_heuristic: bool) -> Dictionary:
	var nodes = graph["nodes"]
	var adj = graph["adj"]
	if not nodes.has(start) or not nodes.has(goal):
		return {"found": false, "path": [], "cost": -1.0}
	if nodes[start]["blocked"] or nodes[goal]["blocked"]:
		return {"found": false, "path": [], "cost": -1.0}
	if start == goal:
		return {"found": true, "path": [start], "cost": 0.0}

	var heap := []
	var g_score := {start: 0.0}
	var came_from := {}
	var closed := {}
	_heap_push(heap, [_h(nodes, start, goal, use_heuristic), 0.0, start])

	while heap.size() > 0:
		var top = _heap_pop(heap)
		if top == null:
			break
		var node = top[2]
		if closed.has(node):
			continue
		closed[node] = true
		if node == goal:
			break
		var nbrs = adj.get(node)
		if nbrs == null:
			continue
		var cur_g = g_score[node]
		for nb in nbrs.keys():
			if nodes[nb]["blocked"]:
				continue
			var tent = cur_g + nbrs[nb]
			if not g_score.has(nb) or tent < g_score[nb]:
				g_score[nb] = tent
				came_from[nb] = node
				_heap_push(heap, [tent + _h(nodes, nb, goal, use_heuristic), tent, nb])

	if not came_from.has(goal):
		return {"found": false, "path": [], "cost": -1.0}

	var path = [goal]
	var cur = goal
	while cur != start:
		cur = came_from[cur]
		path.push_front(cur)
	return {"found": true, "path": path, "cost": g_score[goal]}

static func _h(nodes: Dictionary, a: String, b: String, enabled: bool) -> float:
	if not enabled:
		return 0.0
	var na = nodes[a]
	var nb = nodes[b]
	var dx = na["x"] - nb["x"]
	var dy = na["y"] - nb["y"]
	return sqrt(dx * dx + dy * dy)

# --- dynamic pathways: damage blocks rooms and edges, A* re-routes instantly (§3.3)

static func block_room(graph: Dictionary, rid: String) -> void:
	if graph["nodes"].has(rid):
		graph["nodes"][rid]["blocked"] = true

static func unblock_room(graph: Dictionary, rid: String) -> void:
	if graph["nodes"].has(rid):
		graph["nodes"][rid]["blocked"] = false

static func block_edge(graph: Dictionary, a: String, b: String) -> void:
	var adj = graph["adj"]
	var ge = graph["broken_edges"]
	if adj.has(a) and adj[a].has(b):
		ge[a + "|" + b] = adj[a][b]
		adj[a].erase(b)
		adj[b].erase(a)
	graph["broken_edges"] = ge

static func unblock_edge(graph: Dictionary, a: String, b: String) -> void:
	var adj = graph["adj"]
	var ge = graph["broken_edges"]
	var key = a + "|" + b
	if ge.has(key):
		adj[a][b] = ge[key]
		adj[b][a] = ge[key]
		ge.erase(key)
	graph["broken_edges"] = ge

static func block_all_type(graph: Dictionary, etype: String) -> void:
	# convenience for layer-isolation tests (e.g. kill every tunnel edge)
	var to_erase := []
	for e in graph["edges"]:
		if e["type"] == etype:
			to_erase.append(e)
	for e in to_erase:
		block_edge(graph, e["a"], e["b"])

# --- query helpers ----------------------------------------------------------

static func path_cost(graph: Dictionary, path: Array) -> float:
	var adj = graph["adj"]
	var c := 0.0
	for i in range(path.size() - 1):
		var a = path[i]
		var b = path[i + 1]
		if not adj[a].has(b) or graph["nodes"][b]["blocked"]:
			return -1.0
		c += adj[a][b]
	return c

static func neighbors(graph: Dictionary, rid: String) -> Array:
	return graph["adj"][rid].keys()

static func node_count(graph: Dictionary) -> int:
	return graph["nodes"].size()

# BFS reachability count of unblocked nodes from `start` (component size).
static func component_size(graph: Dictionary, start: String) -> int:
	var nodes = graph["nodes"]
	var adj = graph["adj"]
	var seen := {start: true}
	var stack := [start]
	var n := 1
	while stack.size() > 0:
		var cur = stack.pop_back()
		for nb in adj.get(cur, {}).keys():
			if nodes[nb]["blocked"] or seen.has(nb):
				continue
			seen[nb] = true
			n += 1
			stack.append(nb)
	return n

static func connected(graph: Dictionary, a: String, b: String) -> bool:
	return find_path(graph, a, b) != null

static func layer_of_room(graph: Dictionary, rid: String):
	return graph["layer_of"][rid]

static func floor_of_room(graph: Dictionary, rid: String):
	return graph["floor_of"][rid]

# --- binary min-heap (deterministic tie-break on [score, g, node]) -----------

static func _heap_push(heap: Array, item: Array) -> void:
	heap.append(item)
	_sift_up(heap, heap.size() - 1)

static func _heap_pop(heap: Array):
	var n = heap.size()
	if n == 0:
		return null
	var top = heap[0]
	var last = heap.pop_back()
	if n > 1:
		heap[0] = last
		_sift_down(heap, 0)
	return top

static func _lesser(a: Array, b: Array) -> bool:
	if a[0] != b[0]:
		return a[0] < b[0]
	if a[1] != b[1]:
		return a[1] < b[1]
	return str(a[2]) < str(b[2])

static func _sift_up(h: Array, i: int) -> void:
	while i > 0:
		var parent := (i - 1) / 2
		if _lesser(h[i], h[parent]):
			var tmp = h[i]
			h[i] = h[parent]
			h[parent] = tmp
			i = parent
		else:
			break

static func _sift_down(h: Array, i: int) -> void:
	var n = h.size()
	while true:
		var l = 2 * i + 1
		var r = 2 * i + 2
		var smallest = i
		if l < n and _lesser(h[l], h[smallest]):
			smallest = l
		if r < n and _lesser(h[r], h[smallest]):
			smallest = r
		if smallest == i:
			break
		var tmp = h[i]
		h[i] = h[smallest]
		h[smallest] = tmp
		i = smallest
