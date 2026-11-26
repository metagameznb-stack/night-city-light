# core/FactionStrategy.gd — territorial control, contests, faction memory (§12.3 P1)
#
# How factions gain and lose control of blocks over time. The fourth frontier of
# §8: influence no longer just *attenuates* with distance (Topology) — it is
# contested, expands, retreats, is eroded by crime, sustained by morale, shaped by
# neighbourhood reputation, and disturbed by the player.
#
# Built on the existing authoritative layers so systems interact through shared
# state (§13, "territorial influence"), not scripted outcomes:
#   Topology.influence  -> distance-attenuated baseline presence per (faction, block)
#   Awareness           -> per-(faction,block) group MORALE scales a faction's hold
#   Crime               -> unresolved crime pressure erodes official control, lifts gangs
#   NPC businesses      -> neighbourhood reputation/grievance of a faction
#   the player          -> direct interference with a block
#
# Deterministic (§2.1): an independent "faction" sub-seed; every driver is a pure
# function of (world state, tick). A scripted tick sequence is byte-identical across
# processes (see tests/FactionStrategyTest.gd). The control matrix is the only
# mutable territorial state; everything else (memory, prestige, held/contested) is
# derived metadata recomputed each tick.
#
#   var F = load("res://scripts/core/FactionStrategy.gd")
#   var st = F.create(city, npc_state, awareness_state, crime_state)
#   F.set_reputation(st, "police", 42, 0.6)    # block 42 likes the police
#   F.interfere(st, "gang_0", 7, 0.25, "player killed a cop")
#   F.advance_ticks(st, 30)                       # factions expand / retreat / fight
#   F.controller(st, 42)                          # -> "police"  (who holds the block)
extends RefCounted

const HELD := 0.30        # a faction "holds" a block when control >= this
const CONTEST := 0.30     # 2+ factions at/over this on one block -> contested
const EXPAND_SRC := 0.60  # control high enough to push outward
const RETREAT := 0.12     # control low enough to evaporate
const PACING := 3         # each faction acts once every PACING ticks (interleaved)

const EXPAND_AMT := 0.08
const EXPAND_DROP := 0.015
const CONT_WIN := 0.03
const CONT_LOSE := 0.12
const HOME_BONUS := 0.03     # per-tick reinforcement of a faction's own HQ stronghold
const HOME_WIN_GAP := 0.20   # challenger gap that triggers a decisive expulsion
const CONTEST_RATE := 3  # territory wars resolve on this cadence, not every tick
const EXPAND_EMPTY := 0.10   # target must be near-empty (all factions) to expand into
const REP_RATE := 0.04    # per tick, reputation ([-1,1]) shifts control
const CRIME_PENALTY := 0.03  # official control lost per unit of crime pressure
const CRIME_BONUS := 0.02    # gang control gained per unit of crime pressure (when unpoliced)
const MORALE_FLOOR := 0.5
const MORALE_CEIL := 1.0

const OFFICIAL := ["police", "corp"]

# --- entropy -----------------------------------------------------------------

static func _sb() -> Object:
	return load("res://scripts/core/SeedBank.gd")

static func _topo() -> Object:
	return load("res://scripts/core/Topology.gd")

# --- lifecycle ---------------------------------------------------------------

static func create(city: Dictionary, npc_state: Dictionary, awareness_state = null, crime_state = null) -> Dictionary:
	var master = npc_state.get("seed", city["meta"]["seed"])
	# §2.1 independent sub-seed: changing faction strategy must not reshuffle
	# geography / npcs / crime / awareness.
	var seed = _sb().derive(master, "faction")
	var ctrl := {}
	for b in city["blocks"]:
		var bid = b["id"]
		var row := {}
		for f in city["factions"]:
			row[f["id"]] = _topo().influence(city, f["id"], bid)   # baseline presence (§8)
		ctrl[bid] = row
	var memory := {}
	for f in city["factions"]:
		var fid = f["id"]
		memory[fid] = {"contests": 0, "player_events": [], "blocks_held": [], "lost": {}, "gained": {}}
	var ids := []
	for f in city["factions"]:
		ids.append(f["id"])
	var st := {"seed": seed, "city": city, "factions": ids,
		"control": ctrl, "reputation": {}, "memory": memory, "held": {}, "contested": {},
		"assets": {}, "prestige": {}, "ticks": 0, "awareness": awareness_state, "crime": crime_state}
	# A rival holds only ground contiguous with its own HQ (§12.3): baseline
	# influence must never strand a faction in far pockets it never advanced into.
	_enforce_contiguity(st)
	return st

# --- pure queries ------------------------------------------------------------

static func control(st: Dictionary, fac: String, bid) -> float:
	var row = st["control"].get(bid, {})
	return row.get(fac, 0.0)

static func _blocks(st: Dictionary) -> Array:
	var out := []
	for b in st["city"]["blocks"]:
		out.append(b["id"])
	return out

static func _factions(st: Dictionary) -> Array:
	return st["factions"]

# Who holds the block: the faction with the highest control over HELD, else null.
static func controller(st: Dictionary, bid) -> Variant:
	var best_fac := ""
	var best := 0.0
	var seen := false
	for fac in st["factions"]:
		var c = control(st, fac, bid)
		if not seen or c > best:
			seen = true
			best = c
			best_fac = fac
	return best_fac if (seen and best >= HELD) else null

# True when 2+ factions both hold the block (§12.3: contested territory).
static func contested(st: Dictionary, bid) -> bool:
	var n := 0
	for fac in st["factions"]:
		if control(st, fac, bid) >= CONTEST:
			n += 1
	return n >= 2

# Blocks a faction currently holds (control >= HELD), deterministic order.
static func faction_blocks(st: Dictionary, fac: String) -> Array:
	var out := []
	for bid in _blocks(st):
		if control(st, fac, bid) >= HELD:
			out.append(bid)
	return out

static func prestige(st: Dictionary, fac: String) -> int:
	return faction_blocks(st, fac).size()

# Reputation of a faction in a block's neighbourhood ([-1,1]); default neutral 0.
# Wired to M10/M11 business grievance and the LLM compactor's "player standing".
static func standing(st: Dictionary, fac: String, bid) -> float:
	var row = st["reputation"].get(fac, {})
	return row.get(bid, 0.0)

# --- driver: neighbourhood reputation (§12.3) --------------------------------

static func set_reputation(st: Dictionary, fac: String, bid, value: float) -> void:
	var row = st["reputation"].get(fac, {})
	row[bid] = clampf(float(value), -1.0, 1.0)
	st["reputation"][fac] = row

# --- driver: player interference (§12.3: "player interference") --------------

# A player action directly shifts a faction's control of a block, e.g. killing
# members, helping the faction, or seizing ground. Recorded in faction memory so
# it is visible to the narrative compactor (§15) and persists as a consequence.
static func interfere(st: Dictionary, fac: String, bid, delta: float, reason: String = "") -> float:
	var row = st["control"].get(bid, {})
	row[fac] = clampf(row.get(fac, 0.0) + float(delta), 0.0, 1.2)
	st["control"][bid] = row
	if reason != "":
		st["memory"][fac]["player_events"].append({"block": bid, "delta": delta, "reason": reason})
	return row[fac]

# --- driver: public order / crime pressure (§12.3) ---------------------------

# Unresolved crime severity on a block (§8: witnessed/unreported crimes are public
# order). Reads the live Crime sub-state; 0 if no crime layer was passed in.
static func crime_pressure(st: Dictionary, bid) -> float:
	var cs = st.get("crime")
	if cs == null or not cs.get("crimes"):
		return 0.0
	var tot := 0.0
	for c in cs["crimes"]:
		if not c.get("resolved", false) and c.get("block_id") == bid:
			tot += float(c.get("severity", 1))
	return tot

# --- driver: faction morale (Awareness, §4.3) --------------------------------

static func _morale_factor(st: Dictionary, fac: String, bid) -> float:
	var aw = st.get("awareness")
	if aw == null or not aw.has("groups") or aw["groups"].is_empty():
		return 1.0
	var A = load("res://scripts/core/Awareness.gd")
	var gid = fac + "_" + str(bid)
	var g = aw["groups"].get(gid, {})
	if g.is_empty():
		return 1.0
	var m = A.morale_state(aw, gid)
	match m:
		"steady": return 1.0
		"shaken": return 0.85
		"collapsing": return 0.60
		"rout": return 0.40
	return 1.0

# --- simulation --------------------------------------------------------------

# Run N strategy ticks. Each tick: each faction (paced, interleaved) retreats from
# weak ground, drifts control by reputation/crime/morale, and expands from strong
#holds; then contested blocks are resolved (territory war, §12.3). Deterministic.
static func advance_ticks(st: Dictionary, n: int) -> Dictionary:
	for t in range(1, n + 1):
		st["ticks"] = t
		for i in st["factions"].size():
			var fac = st["factions"][i]
			if (t + i) % PACING != 0:
				continue
			_tick_faction(st, fac, t, i)
		if t % CONTEST_RATE == 0:
			_resolve_contests(st)
		# §12.3: never let a faction hold ground it did not advance to contiguously.
		_enforce_contiguity(st)
		_recompute_metadata(st)
	return st

static func _tick_faction(st: Dictionary, fac: String, t: int, i: int) -> void:
	# drift + home-field + retreat for every block this faction touches
	for bid in _blocks(st):
		var c = control(st, fac, bid)
		if c <= 0.0:
			continue
		# reputation / crime / morale drift (§12.3, §8, §4.3)
		c += standing(st, fac, bid) * REP_RATE
		var pressure = crime_pressure(st, bid)
		if fac in OFFICIAL:
			c -= pressure * CRIME_PENALTY
		elif fac.begins_with("gang_"):
			# gangs exploit crime only where official presence is weak (§8)
			if control(st, "police", bid) < HELD and control(st, "corp", bid) < HELD:
				c += pressure * CRIME_BONUS
		# morale scales a faction's own hold (§4.3: demoralised forces lose ground)
		c *= clampf(_morale_factor(st, fac, bid) * 0.4 + 0.6, MORALE_FLOOR, MORALE_CEIL)
		# home-field: a faction's own HQ is a stronghold, reinforced each tick
		if _hq_block(st, fac) == bid:
			c += HOME_BONUS
		# retreat: thin presence evaporates
		if c < RETREAT:
			c = maxf(c * 0.5, 0.0)
		st["control"][bid][fac] = clampf(c, 0.0, 1.2)
	# expand outward from strongholds into genuinely empty ground (§12.3)
	for bid in _blocks(st):
		if control(st, fac, bid) < EXPAND_SRC:
			continue
		var tgt = _expand_target(st, fac, bid, t, i)
		if tgt == -1:
			continue
		st["control"][tgt][fac] = clampf(control(st, fac, tgt) + EXPAND_AMT, 0.0, 1.2)
		st["control"][bid][fac] = clampf(control(st, fac, bid) - EXPAND_DROP, 0.0, 1.2)

# Deterministic expansion target: the empty neighbour closest to the faction's
# HQ (near-empty for EVERYONE), chosen by tick+faction phase. -1 if none.
static func _expand_target(st: Dictionary, fac: String, bid, t: int, i: int) -> int:
	var nb = _topo().hub_neighbors(st["city"], bid)
	if nb.is_empty():
		return -1
	var scored := []
	for nbid in nb:
		if _not_empty(st, nbid):
			continue
		scored.append([_dist2(st, _hq_block(st, fac), nbid), int(nbid)])
	scored = _sort_pairs(scored)
	if scored.is_empty():
		return -1
	return int(scored[(t + i) % scored.size()][1])

# A block is "empty" for expansion when no faction holds it meaningfully (§12.3:
# expansion fills ungoverned ground, not contested turf).
static func _not_empty(st: Dictionary, bid) -> bool:
	for fac in st["factions"]:
		if control(st, fac, bid) >= EXPAND_EMPTY:
			return true
	return false

static func _sort_pairs(arr: Array) -> Array:
	# insertion sort by [dist asc, bid asc] — dependency-free + deterministic
	var k = 0
	while k < arr.size():
		var j = k
		while j > 0 and (arr[j - 1][0] > arr[j][0] or (arr[j - 1][0] == arr[j][0] and arr[j - 1][1] > arr[j][1])):
			var tmp = arr[j - 1]
			arr[j - 1] = arr[j]
			arr[j] = tmp
			j -= 1
		k += 1
	return arr

static func _dist2(st: Dictionary, a: int, b: int) -> float:
	var ca = _topo().block_center(a)
	var cb = _topo().block_center(b)
	var dx = ca[0] - cb[0]
	var dy = ca[1] - cb[1]
	return dx * dx + dy * dy

static func _hq_block(st: Dictionary, fac: String) -> int:
	for f in st["city"]["factions"]:
		if f["id"] == fac:
			return f.get("block_id", 0)
	return 0

# Contiguous territory: the held core (reachable from HQ through blocks the
# faction holds) plus one outer ring — the neighbours where expansion lands
# (§12.3 — a rival can only be on a block adjacent to its own held ground, not
# seeded in a far pocket by distance-attenuated influence). Deterministic set.
static func _contiguous_territory(st: Dictionary, fac: String) -> Dictionary:
	var conn := {}
	var stack: Array = []
	for b in st["city"]["blocks"]:
		if str(b.get("hq", "")) == fac:
			stack.append(b["id"])
	# grow the held core through blocks the faction holds (>= HELD)
	while not stack.is_empty():
		var cur = stack.pop_back()
		if conn.has(cur):
			continue
		conn[cur] = true
		for nb in _topo().hub_neighbors(st["city"], cur):
			if not conn.has(nb) and control(st, fac, nb) >= HELD:
				stack.append(nb)
	# one outer ring: every neighbour of the core is in-play (frontier expansion)
	var full := conn.duplicate()
	for bid in conn:
		for nb in _topo().hub_neighbors(st["city"], bid):
			full[nb] = true
	return full

# Wipe any control a faction has on a block it does not hold contiguously with
# its HQ (§12.3). Run every tick (and at create) so the control matrix upholds
# the invariant before metadata is derived from it.
static func _enforce_contiguity(st: Dictionary) -> void:
	for fac in st["factions"]:
		var terr = _contiguous_territory(st, fac)
		for bid in st["control"]:
			if not terr.has(bid):
				st["control"][bid][fac] = 0.0

# --- contest resolution (§12.3: territory war) -------------------------------

static func _resolve_contests(st: Dictionary) -> void:
	for bid in _blocks(st):
		var contenders := []
		for fac in st["factions"]:
			if control(st, fac, bid) >= CONTEST:
				contenders.append(fac)
		if contenders.size() < 2:
			continue
		# home-field: a faction whose HQ sits on this block dominates it (§12.3)
		var hq_owner = _block_hq(st, bid)
		var winner = hq_owner if hq_owner in contenders else _contest_winner(st, contenders, bid)
		for loser in contenders:
			if loser == winner:
				continue
			var gap = control(st, winner, bid) - control(st, loser, bid)
			# home-field owner always displaces challengers decisively; otherwise
			# a clear leader (gap) does too (§12.3), mild nudge when evenly matched.
			var drop = CONT_LOSE if (hq_owner != null or gap >= HOME_WIN_GAP) else 0.04
			st["control"][bid][loser] = maxf(st["control"][bid][loser] - drop, 0.0)
		st["control"][bid][winner] = clampf(control(st, winner, bid) + CONT_WIN, 0.0, 1.2)
		st["memory"][winner]["contests"] += 1
		# memory: who lost / gained this block this tick
		for loser in contenders:
			if loser != winner:
				st["memory"][loser]["lost"][bid] = true
				st["memory"][winner]["gained"][bid] = true

static func _block_hq(st: Dictionary, bid) -> Variant:
	for b in st["city"]["blocks"]:
		if b["id"] == bid:
			var h = str(b.get("hq", ""))
			return h if h != "" else null
	return null

# Winner = highest control; tie -> higher morale -> longer-held -> deterministic seed.
static func _contest_winner(st: Dictionary, contenders: Array, bid) -> String:
	var best = contenders[0]
	var bc = control(st, best, bid)
	for fac in contenders:
		var c = control(st, fac, bid)
		var m = _morale_factor(st, fac, bid)
		var bm = _morale_factor(st, best, bid)
		var held_now = st["memory"][fac]["blocks_held"].size()
		var bheld = st["memory"][best]["blocks_held"].size()
		var better := false
		if c > bc:
			better = true
		elif c == bc:
			if m > bm:
				better = true
			elif m == bm and held_now > bheld:
				better = true
			elif m == bm and held_now == bheld:
				# deterministic sub-seed tiebreak
				if _fac_seed(st, fac) < _fac_seed(st, best):
					better = true
		if better:
			best = fac
			bc = c
	return best

static func _fac_seed(st: Dictionary, fac: String) -> int:
	return _sb().derive(st["seed"], "fstrat_" + fac)

# --- derived metadata (held / contested / assets / prestige) -----------------

static func _recompute_metadata(st: Dictionary) -> void:
	for bid in _blocks(st):
		st["held"][bid] = controller(st, bid)
		st["contested"][bid] = contested(st, bid)
		var ctrl = st["held"][bid]
		if ctrl != null:
			st["assets"][bid] = _capture(st, bid, ctrl)
			st["prestige"][ctrl] = prestige(st, ctrl)

# Asset capture (§12.3): the holding faction now owns the block's market / landmark
# / HQ marker. Static topology fields become faction-controlled territory.
static func _capture(st: Dictionary, bid, fac: String) -> Dictionary:
	for b in st["city"]["blocks"]:
		if b["id"] == bid:
			return {"controller": fac, "hq": b.get("hq"), "market": b.get("market", false),
				"landmark": b.get("landmark")}
	return {"controller": fac}

# --- persistence (§2.1) ------------------------------------------------------

# Deterministic snapshot of all mutable territorial state for save/load.
static func snapshot(st: Dictionary) -> Dictionary:
	return {"control": st["control"], "reputation": st["reputation"], "memory": st["memory"],
		"held": st["held"], "contested": st["contested"], "assets": st["assets"],
		"prestige": st["prestige"], "ticks": st["ticks"], "seed": st["seed"]}
