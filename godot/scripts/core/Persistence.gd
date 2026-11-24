# core/Persistence.gd — base state + categorized delta log (static, functional).
# State is a Dictionary {"base": Dictionary, "deltas": Array}. Model from §2.1:
# store permanent structures/conditions and meaningful changes, not every citizen.
# Categories: GENERATED, OBSERVED, MODIFIED, QUEST_BOUND. serialize()/load_*()
# round-trip through JSON; the delta log is what makes incremental saves tiny.
enum Category { GENERATED = 0, OBSERVED = 1, MODIFIED = 2, QUEST_BOUND = 3 }

static func create() -> Dictionary:
	return {"base": {}, "deltas": []}

static func _set_path(root: Dictionary, path: Array, value: Variant) -> void:
	var cur := root
	for i in range(len(path) - 1):
		var k = path[i]
		if not cur.has(k) or not cur[k] is Dictionary:
			cur[k] = {}
		cur = cur[k]
	cur[path[len(path) - 1]] = value

static func apply(state: Dictionary, category: int, path: Array, value: Variant, day: int) -> Dictionary:
	_set_path(state["base"], path, value)
	state["deltas"].append({"category": category, "path": path, "value": value, "day": day})
	return state

static func peek_base(state: Dictionary, path: Array) -> Variant:
	var cur: Variant = state["base"]
	for p in path:
		if not (cur is Dictionary) or not cur.has(p):
			return null
		cur = cur[p]
	return cur

static func delta_count(state: Dictionary) -> int:
	return len(state["deltas"])

static func serialize(state: Dictionary) -> String:
	return JSON.stringify(state)

static func load_text(state: Dictionary, text: String) -> bool:
	var parsed = normalize(JSON.parse_string(text))
	if typeof(parsed) != TYPE_DICTIONARY:
		push_error("Persistence: invalid save data")
		return false
	state["base"] = parsed.get("base", {})
	state["deltas"] = parsed.get("deltas", [])
	return true

# JSON has no int/float distinction; parse_string returns every number as a
# float, so {"block":3} reloads as {"block":3.0} and != {block:3}. Normalize
# whole-valued floats back to ints so a reloaded world matches the in-memory
# one. Non-whole floats (real coordinates, e.g. 1.5) are preserved.
static func normalize(v: Variant) -> Variant:
	if v is Dictionary:
		var d := {}
		for k in v.keys():
			d[k] = normalize(v[k])
		return d
	elif v is Array:
		var a := []
		for x in v:
			a.append(normalize(x))
		return a
	elif typeof(v) == TYPE_FLOAT and int(v) == v:
		return int(v)
	else:
		return v

static func save(state: Dictionary, path: String) -> bool:
	var f = FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		return false
	f.store_string(serialize(state))
	f.close()
	return true

static func load_file(state: Dictionary, path: String) -> bool:
	var f = FileAccess.open(path, FileAccess.READ)
	if f == null:
		return false
	var text := f.get_as_text()
	f.close()
	return load_text(state, text)
