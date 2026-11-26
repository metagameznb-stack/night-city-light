# tests/NarrativeTest.gd — M15 narrative framework: event log, true-context
# compactor, the LLM validation gate, rate limiting, and the orchestrator
# (§15, §2.3, §13). Pure functions => byte-identical across processes.
#
# The through-line this suite proves: the LLM only ever PROPOSES; the engine
# validates and is the sole authority that writes state. A hallucinated lead
# (dead/dead/nonexistent target, future cause) is rejected; a real one binds.
static func verify() -> Dictionary:
	var stats := {"passed": 0, "failed": 0, "details": []}
	var TOP = func(msg, cond):
		if cond:
			stats["passed"] += 1
		else:
			stats["failed"] += 1
			stats["details"].append("FAIL: " + msg)

	var Topo = load("res://scripts/core/Topology.gd")
	var N = load("res://scripts/core/NPCs.gd")
	var A = load("res://scripts/core/Awareness.gd")
	var C = load("res://scripts/core/Crime.gd")
	var Q = load("res://scripts/core/Quests.gd")
	var Clock = load("res://scripts/core/GameClock.gd")
	var E = load("res://scripts/core/EventLog.gd")
	var Cc = load("res://scripts/core/ContextCompactor.gd")
	var R = load("res://scripts/core/RateLimiter.gd")
	var L = load("res://scripts/core/NarrativeLLM.gd")
	var Nq = load("res://scripts/core/NarrativeQuest.gd")
	var Nar = load("res://scripts/core/Narrative.gd")

	var city = Topo.create(20261124)
	var npc_state = N.create(city, 20261124)
	A.create(city, npc_state)
	C.create(city, npc_state)
	E.create(city, npc_state)
	Nar.create(city, npc_state)
	# deterministic clock: 10:00 on day 1 => ref_hour = 10
	npc_state["secs"] = Clock.create(1, 10, 0)["secs"]
	var ref_hour = E.hour(npc_state)

	# a real target (business owner role) + their block as the player's block
	var target = null
	for n in npc_state.get("roles", []) as Array:
		if bool(n.get("alive", true)) and n.get("block_id") != null:
			target = n
			break
	if target == null:
		for n in npc_state.get("npcs", []) as Array:
			if bool(n.get("alive", true)) and n.get("block_id") != null:
				target = n
				break
	var tid = str(target["id"])
	var pblock = int(target["block_id"])
	var b2 = int((city["blocks"] as Array)[1].get("id", pblock))

	# --- EVENT LOG: canonical, bounded, summarizable ---------------------------
	E.log(npc_state, "murder", {"block": pblock, "refs": {"victim": "npc_gang_1"}, "hour": 8})
	E.log(npc_state, "gunfire", {"block": pblock, "severity": 3, "hour": 9})
	E.log(npc_state, "blackout", {"block": pblock, "hour": 8})
	E.log(npc_state, "heist", {"block": b2, "severity": 4, "hour": 9})
	var block_sum = E.block_summary(npc_state, pblock, 48, ref_hour)
	TOP.call("event log records severe events on the block", block_sum["total"] == 3)
	TOP.call("event log severity is bounded 0..4", block_sum["highest"] <= 4)
	TOP.call("event log is deterministic (same seq -> same summary)",
		JSON.stringify(block_sum) == JSON.stringify(E.block_summary(npc_state, pblock, 48, ref_hour)))
	# recent filters to the span window: events are at hours 8-9, ref is 10, so a
	# 0-hour window [10,10] excludes every logged event on the block.
	TOP.call("recent filters to the span window (0-hour span excludes past events)",
		E.recent(npc_state, pblock, 0, ref_hour).size() == 0)
	# bounded: logging more than MAX_EVENTS drops the oldest
	for i in 300:
		E.log(npc_state, "vandalism", {"block": pblock, "severity": 1, "hour": 7})
	var evlog = npc_state["events"]
	TOP.call("event log is bounded (caps stored events, drops oldest)",
		int(evlog["log"].size()) <= E.MAX_EVENTS)

	# --- COMPACTOR: only TRUE facts, nothing fabricated ------------------------
	var ctx = Cc.compact(city, npc_state, tid, pblock, {"span_hours": 48})
	TOP.call("compactor carries the real target id", str(ctx["target"]["id"]) == tid)
	TOP.call("compactor block is true (exists in city)", _exists(city, int(ctx["geography"]["block"])))
	TOP.call("compactor neighbours are all real blocks", _all_real(city, ctx["geography"]["neighbors"]))
	TOP.call("compactor landmarks reference real blocks",
		(ctx["geography"]["landmarks"] as Array).size() == 0 or
		_all_real(city, _lm_blocks(ctx["geography"]["landmarks"])))
	TOP.call("compactor reports the true recent event count (not invented)",
		int(ctx["events"]["local"]["total"]) == E.block_summary(npc_state, pblock, 48, ref_hour)["total"])
	TOP.call("compactor marks unknown player rep as null (no fabrication)",
		ctx["player"]["rep"] == null or typeof(ctx["player"]["rep"]) == TYPE_FLOAT)
	TOP.call("compactor is deterministic (same world -> same JSON)",
		JSON.stringify(ctx) == JSON.stringify(Cc.compact(city, npc_state, tid, pblock, {"span_hours": 48})))
	var ctx2 = Cc.compact(Topo.create(111), N.create(Topo.create(111), 111), tid, pblock, {"span_hours": 48})
	# same tid but a different world => different target identity, proving facts are real, not canned
	TOP.call("compactor differs between worlds (facts are world-derived, not hardcoded)",
		JSON.stringify(ctx) != JSON.stringify(ctx2))

	# --- GATE: accepts real leads, rejects hallucinations ----------------------
	var good = L._stub(ctx, npc_state, "make_money")
	var gv = Nq.validate(city, npc_state, good, tid, ref_hour)
	TOP.call("gate accepts a real (stub) candidate", gv["valid"])
	# dead target
	var dead = _clone(good)
	dead["objective"] = {"type": "locate", "target_ref": tid, "target_kind": "npc",
		"block_id": pblock, "location": pblock}
	NK_kill(npc_state, tid)
	var gvd = Nq.validate(city, npc_state, dead, tid, ref_hour)
	TOP.call("gate rejects a dead target", not gvd["valid"])
	NK_resurrect(npc_state, tid)
	# nonexistent block
	var badblock = _clone(good)
	badblock["objective"] = {"type": "investigate", "target_ref": 987654, "target_kind": "block",
		"block_id": 987654, "location": 987654}
	TOP.call("gate rejects a nonexistent target block", not Nq.validate(city, npc_state, badblock, tid, ref_hour)["valid"])
	# future cause (chronology)
	var future = _clone(good)
	future["preface_events"] = [{"type": "murder", "block": pblock, "hour": ref_hour + 5}]
	TOP.call("gate rejects a future cause (chronology)", not Nq.validate(city, npc_state, future, tid, ref_hour)["valid"])
	# bad vocabulary
	var vocab = _clone(good)
	vocab["objective"]["type"] = "frobnicate"
	TOP.call("gate rejects unknown vocabulary", not Nq.validate(city, npc_state, vocab, tid, ref_hour)["valid"])

	# --- ORCHESTRATOR: only the engine writes state ---------------------------
	var before = (npc_state.get("quests", []) as Array).size()
	var off = Nar.offer(city, npc_state, tid, pblock, "make_money", ref_hour)
	TOP.call("offer() returns an accepted quest", off["offered"] and off["quest"] != null)
	TOP.call("accepted quest is appended to authoritative state",
		(npc_state.get("quests", []) as Array).size() == before + 1)
	# narrative flavour is metadata, never authority: re-validating the written quest holds
	var gv2 = Nq.validate(city, npc_state, off["quest"], tid, ref_hour)
	TOP.call("written quest re-validates against world truth", gv2["valid"])

	# --- GATE NEUTRALIZES A HALLUCINATING LLM (callable backend) --------------
	# The orchestrator only ever BINDS candidates through the engine; here we prove
	# that even when a real (callable) LLM proposes a hallucinated lead, bind()
	# (the authority) rejects it before any state is written.
	var ghost = func(context, activity):
		return {"origin": "world", "activity": activity,
			"objective": {"type": "locate", "target_ref": "npc_DOES_NOT_EXIST", "target_kind": "npc",
				"block_id": pblock, "location": pblock},
			"locator": {"known_location": "the precinct"},
			"clues": [{"type": "alternative", "subject_ref": null,
				"sites": [{"kind": "alternative", "block_id": pblock, "ref": null}]}],
			"narrative": {"hook": "I swear I saw a ghost npc."}}
	# A real callable backend that proposes a hallucinated lead.
	var fake = L.propose(city, npc_state, tid, pblock, "make_money",
		{"backend": "callable", "llm": ghost})["candidate"]
	var gres = Nq.bind(city, npc_state, fake, "hallucinator", ref_hour)
	TOP.call("gate rejects an LLM hallucination (nonexistent target)",
		not gres["valid"] and "target npc does not exist or is dead" in gres["reasons"])
	var after_ghost = (npc_state.get("quests", []) as Array).size()
	TOP.call("rejected hallucination wrote no quest state", after_ghost == before + 1)

	# --- RATE LIMITING: prevents the swarm ------------------------------------
	# same giver, same hour -> cooldown throttles the second offer
	var twice = Nar.offer(city, npc_state, tid, pblock, "make_money", ref_hour)
	TOP.call("rate limiter: a giver cannot re-offer within the cooldown", not twice["offered"])
	# fill the per-block cap with many distinct givers; extras are throttled
	var filled = 0
	for i in 40:
		var gid = "role_owner_" + str(pblock) + "_" + str(i)
		var rr = Nar.offer(city, npc_state, gid, pblock, "curiosity", ref_hour + i)
		if rr["offered"]:
			filled += 1
	TOP.call("rate limiter: per-block concurrent offer is capped",
		filled <= 2)

	# --- SUGGEST: world drives the idle player without swarming ---------------
	var suggestions = Nar.suggest(city, npc_state, pblock, ref_hour + 100, {"max_offers": 1})
	TOP.call("suggest() returns at most max_offers", (suggestions as Array).size() <= 1)
	TOP.call("suggest() offered quests are all valid",
		_all_offered_valid(suggestions, city, npc_state, tid, ref_hour + 100))

	return {"passed": stats["passed"], "failed": stats["failed"], "details": stats["details"]}

# --- test helpers (module-private names kept short) --------------------------

static func _exists(city: Dictionary, bid: int) -> bool:
	for b in city.get("blocks", []) as Array:
		if int(b.get("id")) == bid:
			return true
	return false

static func _all_real(city: Dictionary, list: Array) -> bool:
	for x in list:
		if not _exists(city, int(x)):
			return false
	return true

static func _lm_blocks(lms: Array) -> Array:
	var out: Array = []
	for lm in lms:
		out.append(int(lm.get("block")))
	return out

static func _clone(q: Dictionary) -> Dictionary:
	return q.duplicate(true)

# Kill / resurrect a target in place so the gate's aliveness check has something
# to reject/accept. (NPCs.gd has its own kill(); these are local shims.)
static func NK_kill(npc_state: Dictionary, id: String) -> void:
	for n in npc_state.get("npcs", []) as Array:
		if str(n.get("id")) == id:
			n["alive"] = false
	for r in npc_state.get("roles", []) as Array:
		if str(r.get("id")) == id:
			r["alive"] = false

static func NK_resurrect(npc_state: Dictionary, id: String) -> void:
	for n in npc_state.get("npcs", []) as Array:
		if str(n.get("id")) == id:
			n["alive"] = true
	for r in npc_state.get("roles", []) as Array:
		if str(r.get("id")) == id:
			r["alive"] = true

static func _all_offered_valid(suggestions: Array, city, npc_state, giver, hour) -> bool:
	var Nq = load("res://scripts/core/NarrativeQuest.gd")
	for s in suggestions:
		var q = s.get("quest") as Dictionary
		if q == null or not Nq.validate(city, npc_state, q, giver, hour)["valid"]:
			return false
	return true
