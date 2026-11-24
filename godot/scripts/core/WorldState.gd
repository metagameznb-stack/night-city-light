# core/WorldState.gd — authoritative state store (static, functional state).
# State is a Dictionary of section -> data. write()/read() use dotted paths so
# state is addressed uniformly. snapshot() hands an isolated copy to read-only
# consumers (the narrative LLM context compactor, §2.3/§13). The engine is the
# only writer; nothing external mutates state directly.
static func create() -> Dictionary:
	return {}

static func write(state: Dictionary, path: Array, value: Variant) -> Dictionary:
	var cur := state
	for i in range(len(path) - 1):
		var k = path[i]
		if not cur.has(k) or not cur[k] is Dictionary:
			cur[k] = {}
		cur = cur[k]
	cur[path[len(path) - 1]] = value
	return state

static func read(state: Dictionary, path: Array) -> Variant:
	var cur: Variant = state
	for p in path:
		if not (cur is Dictionary) or not cur.has(p):
			return null
		cur = cur[p]
	return cur

static func has(state: Dictionary, path: Array) -> bool:
	return read(state, path) != null

static func snapshot(state: Dictionary) -> Dictionary:
	return state.duplicate(true)
