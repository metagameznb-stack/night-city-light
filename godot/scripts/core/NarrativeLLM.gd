# core/NarrativeLLM.gd — the M15 narrative engine adapter (§15, §2.3).
#
# Proposes *candidate* quests from world context. The adapter is backend-agnostic:
#   - "stub"    deterministic, no model needed (default). Builds a candidate that
#               references only REAL entities, so it always survives the gate.
#   - "template" deterministic, richer procedural flavour (hook + reasoning).
#   - "callable" a user-supplied Callable (your real LLM: OpenAI/ChatGPT/local).
#               In tests this is a MOCK that returns a FAKE lead, proving the gate
#               rejects hallucinations.
#
# propose() returns {candidate, context, backend}. It NEVER binds or writes state;
# Narrative.gd feeds candidate -> NarrativeQuest.bind() which is the authority.
#
#   var L = load("res://scripts/core/NarrativeLLM.gd")
#   var out = L.propose(city, npc_state, "fixer_3", player_block=7, "make_money")
#     -> {"candidate": {...}, "context": {...}, "backend": "stub"}
extends RefCounted

static func _gate() -> Object: return load("res://scripts/core/NarrativeQuest.gd")
static func _compactor() -> Object: return load("res://scripts/core/ContextCompactor.gd")

# --- public API --------------------------------------------------------------

static func propose(city: Dictionary, npc_state: Dictionary, target_id, player_block: int,
		activity: String, opts: Dictionary = {}) -> Dictionary:
	var backend = str(opts.get("backend", "stub"))
	var llm = opts.get("llm")  # Callable for the "callable" backend (real LLM or a test mock)
	var context = _compactor().compact(city, npc_state, target_id, player_block, opts)
	var candidate = _produce(backend, context, npc_state, str(activity), llm)
	return {"candidate": candidate, "context": context, "backend": backend}

static func _produce(backend: String, context: Dictionary, npc_state: Dictionary, activity: String, llm) -> Dictionary:
	if backend == "template":
		return _template(context, npc_state, activity)
	if backend == "callable" and typeof(llm) == TYPE_CALLABLE and llm.is_valid():
		var r = llm.call(context, activity)
		if r is Dictionary:
			return r
	# stub (and any unknown backend, or a callable that returns nothing)
	return _stub(context, npc_state, activity)

# --- deterministic backends --------------------------------------------------

# Anchor on a REAL block, then pick a REAL business/npc on it if the activity
# calls for one; otherwise an investigate anchored to the block. Always references
# entities that actually exist => the gate can never reject it.
static func _stub(context: Dictionary, npc_state: Dictionary, activity: String) -> Dictionary:
	var anchor = _anchor(context)
	var obj = _objective_for(context, npc_state, activity, anchor)
	var cand := {
		"origin": "world",
		"activity": activity,
		"objective": obj,
		"locator": {"known_location": "the precinct", "job": _job_for(activity)},
		"clues": [{"type": "alternative", "subject_ref": null,
			"sites": [{"kind": "alternative", "block_id": anchor, "ref": null}]}],
	}
	cand["narrative"] = {"hook": "word on the street.", "reasoning": activity}
	return cand

static func _template(context: Dictionary, npc_state: Dictionary, activity: String) -> Dictionary:
	var cand = _stub(context, npc_state, activity)
	var t = context.get("target", {})
	var ev = context.get("events", {}).get("local", {})
	var period = context.get("time", {}).get("period", "night")
	var band = (t.get("disposition") if t else "neutral")
	var hook = "It's a %s night, and %s could use a hand." % [period, _name(t)]
	var reasoning = "You're %s; a %s job on your block." % [band, activity]
	if int(ev.get("total", 0)) > 0:
		var top = ev.get("types", {}).keys()
		if not top.is_empty():
			reasoning = "There's been %s around here lately — someone's looking for answers." % top[0]
	# M15 addendum: if the target is a goal-giver, root the pitch in their org
	# goal + temperature-colored method, so the narrative is plausible from history.
	var tg = context.get("target_goals", []) as Array
	if not tg.is_empty():
		var g = tg[0]
		var how := "cleverly"
		if str(g.get("aggression")) == "aggressive":
			how = "forcefully"
		elif str(g.get("aggression")) == "soft":
			how = "by the book"
		reasoning = "You're %s, %s after a %s — a %s fit for this block." % [
			band, how, str(g.get("goal_id", "job")), activity]
	cand["narrative"] = {"hook": hook, "reasoning": reasoning, "tone": band}
	return cand

# --- candidate construction --------------------------------------------------

static func _anchor(context: Dictionary) -> int:
	var tb = (context.get("target", {}) as Dictionary).get("block", -1)
	var pb = (context.get("player", {}) as Dictionary).get("block", -1)
	var bid = int(tb if tb and int(tb) >= 0 else pb)
	return bid

static func _name(t: Dictionary) -> String:
	var n = str(t.get("name", "you"))
	return n if n != "null" and n != "" else "a contact"

static func _job_for(activity: String) -> String:
	var m := {"make_money":"job","get_involved":"favors","revenge":"score a set","thrill":"rush",
		"curiosity":"lead","information":"tip","survival":"protection","favor":"favors"}
	return m.get(activity, "job")

static func _objective_for(context: Dictionary, npc_state: Dictionary, activity: String, anchor: int) -> Dictionary:
	var obj := {"type": "investigate", "target_ref": anchor, "target_kind": "block",
		"block_id": anchor, "location": anchor, "fallback_location": anchor}
	if activity in ["make_money"]:
		var biz = _real_biz(npc_state, anchor)
		if biz != null:
			obj["type"] = "deliver"
			obj["target_ref"] = str(biz["id"])
			obj["target_kind"] = "biz"
			obj["item"] = str(biz.get("category", "goods"))
		return obj
	if activity in ["get_involved", "revenge", "thrill", "favor", "protection"]:
		var npc = _real_npc(npc_state, anchor)
		if npc != null:
			obj["type"] = "locate"
			obj["target_ref"] = str(npc["id"])
			obj["target_kind"] = "npc"
			obj["location"] = int(npc.get("block_id", anchor))
		return obj
	return obj

static func _real_biz(npc_state: Dictionary, block: int) -> Variant:
	for b in npc_state.get("businesses", []) as Array:
		if int(b.get("block_id", -1)) == block:
			return b
	return null

static func _real_npc(npc_state: Dictionary, block: int) -> Variant:
	for n in npc_state.get("npcs", []) as Array:
		if int(n.get("block_id", -1)) == block and bool(n.get("alive", true)):
			return n
	return null
