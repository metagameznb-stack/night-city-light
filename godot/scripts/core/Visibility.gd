# core/Visibility.gd — M20: lighting & visibility field (logic only).
#
# The *equipment* (torches, night-vision, thermal optics + the visual render of
# darkness) comes later. This module is the deterministic logic that the HUD and
# the vision render node will consume once that gear exists:
#
#   * light SOURCES are read from the authoritative physics (Utilities.g) — a
#     street_light / traffic_signal is lit only while its power is supplied, so
#     cutting power goes dark exactly like Mike sketched.
#   * the AMBIENT light level at any world point = time-of-day base + the sum of
#     nearby lit sources (linear falloff).
#   * VISION MODES (day / torch / night_vision / thermal / dark) map that ambient
#     + player equipment into an EFFECTIVE VISIBILITY RADIUS.
#   * CONCEALMENT ties it back to detection: a player in the dark with no torch
#     is nearly invisible to guards & cameras; a player standing in a street light
#     (or shining a torch) is a target.
#
# Pure/deterministic (§2.1): a function of (physics g, city, vision state, hour).
# No RNG, no node, no display mutation — headlessly unit-testable and
# cross-process byte-identical. The visual draw stays in a separate node.
#
#   var V = load("res://scripts/core/Visibility.gd")
#   var srcs = V.light_sources(g, city)                       # [{id,x,y,radius,bright}]
#   var lvl  = V.ambient_at(g, city, state, 520.0, 640.0, 23) # 0..1 light at a point
#   var rad  = V.visibility_radius(state, lvl)                # world units the player sees
#   var mode = V.vision_mode(state, lvl)                       # "day"/"torch"/...
#   var fld  = V.compute_field(g, city, state, 23, xmin,xmax,ymin,ymax,step)
#
extends RefCounted

static func _topo() -> Object: return load("res://scripts/core/Topology.gd")
static func _util() -> Object: return load("res://scripts/core/Utilities.gd")

# --- tunables (balance, P1) --------------------------------------------------
const STREET_LIGHT_RADIUS := 32.0      # reliable light radius of a lit street lamp
const TRAFFIC_RADIUS      := 26.0      # reliable light radius of a lit signal
const SOURCE_BRIGHT := 1.0             # peak ambient a lit source contributes at its centre
const LIGHT_FALLOFF := 2.0             # exponent on the (1 - d/r) falloff curve

# time-of-day ambient bands: [hour, ambient 0..1]. Interpolated linearly.
const _AMBIENT_HOURS := [0.0, 5.0, 7.0, 19.0, 21.0, 24.0]
const _AMBIENT_VAL   := [0.02, 0.10, 0.75, 0.75, 0.10, 0.02]

# vision thresholds (ambient 0..1).
const DAY_AMBIENT   := 0.30   # ambient at/above this: bare eyes are fine ("day")
const LOW_AMBIENT   := 0.20   # ambient at/below this: you genuinely need optics

# effective visibility radii per mode (world units).
const DAY_RADIUS    := 110.0   # across ~one block in daylight
const TORCH_RADIUS  := 44.0    # bright bubble around the player
const NVG_RADIUS    := 66.0    # electronics amplify the dark (floor even in black)
const THERMAL_RADIUS := 50.0   # heat contrast; smaller but pierces near-total dark
const DARK_EYE_RADIUS := 6.0   # bare eyes in real darkness — staggering-blind

# detection
const CAM_BASE_RADIUS := 30.0
const CAM_SEE_THRESHOLD := 0.28  # clarity above this => the camera registers the player

# --- vision state ------------------------------------------------------------
# `state` is the player's optics/equipment. Equipment-later friendly: flags default
# off; `default_vision()` gives a bare-eyed civilian; `with_torch()` etc. grant gear.
static func default_vision() -> Dictionary:
	return {"torch": false, "night_vision": false, "thermal": false,
		"has_torch": false, "has_night_vision": false, "has_thermal": false}

static func with_torch(state: Dictionary) -> Dictionary:
	state["torch"] = true; state["has_torch"] = true; return state
static func with_night_vision(state: Dictionary) -> Dictionary:
	state["night_vision"] = true; state["has_night_vision"] = true; return state
static func with_thermal(state: Dictionary) -> Dictionary:
	state["thermal"] = true; state["has_thermal"] = true; return state

# --- light sources -----------------------------------------------------------
# Which device ids emit light, and their base radius. Read straight from physics.
static func _light_device(k: String) -> bool:
	return k == "street_light" or k == "traffic_signal"

static func _source_radius(g: Dictionary, c: Dictionary) -> float:
	var base = STREET_LIGHT_RADIUS if c["device"] == "street_light" else TRAFFIC_RADIUS
	# richer blocks spend more on their street lighting — a small, deterministic bump
	return base * (0.75 + 0.35 * float(c.get("wealth", 0.5)))

# every currently-LIT light source in the physics graph: {id, x, y, radius, brightness}
static func light_sources(g: Dictionary, city: Dictionary = {}) -> Array:
	var out: Array = []
	var by = g["comp_by_id"]
	for cid in g["device_ids"]:
		if not by.has(cid):
			continue
		var c = by[cid]
		if c.get("kind", "") != "device" or not _light_device(c["device"]):
			continue
		# lit iff powered (device_state "on") — outage => "dark" => no light
		if _util().device_state(g, cid) != "on":
			continue
		out.append({"id": cid, "x": float(c.get("x", 0.0)), "y": float(c.get("y", 0.0)),
			"radius": _source_radius(g, c), "brightness": SOURCE_BRIGHT, "device": c["device"],
			"block": int(c.get("block", -1))})
	return out

# --- ambient -----------------------------------------------------------------
# base daylight (0..1) for a given hour-of-day [0,24).
static func ambient_at_hour(hour: float) -> float:
	var h = fmod(hour, 24.0)
	for i in range(_AMBIENT_HOURS.size() - 1):
		var a = _AMBIENT_HOURS[i]
		var b = _AMBIENT_HOURS[i + 1]
		if h >= a and h <= b:
			var t = (h - a) / (b - a) if b > a else 0.0
			return lerp(_AMBIENT_VAL[i], _AMBIENT_VAL[i + 1], t)
	return _AMBIENT_VAL[0]

# total light level (0..1, may exceed 1 under bright clusters) at a world point:
# time-of-day base + contributions from every lit source (linear falloff).
static func ambient_at(g: Dictionary, city: Dictionary, state: Dictionary,
		wx: float, wy: float, hour: float) -> float:
	var lvl = clampf(ambient_at_hour(hour), 0.0, 1.0)
	for s in light_sources(g, city):
		var dx = wx - float(s["x"])
		var dy = wy - float(s["y"])
		var d = sqrt(dx * dx + dy * dy)
		var r = float(s["radius"])
		if d < r:
			var falloff = pow(1.0 - (d / r), LIGHT_FALLOFF)
			lvl += float(s["brightness"]) * falloff
	return lvl

# is a point illuminated by any nearby lit source (ignores time of day)?
static func in_light(g: Dictionary, city: Dictionary, wx: float, wy: float, margin: float = 1.0) -> bool:
	for s in light_sources(g, city):
		var dx = wx - float(s["x"])
		var dy = wy - float(s["y"])
		if sqrt(dx * dx + dy * dy) <= float(s["radius"]) + margin:
			return true
	return false

# --- vision mode & radius ----------------------------------------------------
static func vision_mode(state: Dictionary, ambient: float) -> String:
	if ambient >= DAY_AMBIENT:
		return "day"
	if state.get("thermal", false) and state.get("has_thermal", false):
		return "thermal"
	if state.get("night_vision", false) and state.get("has_night_vision", false):
		return "night_vision"
	if state.get("torch", false) and state.get("has_torch", false):
		return "torch"
	return "dark"

# effective how-far-the-player-can-see radius (world units) at a point.
static func visibility_radius(state: Dictionary, ambient: float, in_light: bool = false) -> float:
	var mode = vision_mode(state, ambient)
	match mode:
		"day":
			return DAY_RADIUS
		"torch":
			# a torch lights the immediate area; daylight-like ranges fade past it
			return maxf(TORCH_RADIUS, clampf(ambient / DAY_AMBIENT, 0.0, 1.0) * DAY_RADIUS * 0.5)
		"night_vision":
			# electronics amplify the dark; a floor keeps NVG ahead of a torch even
			# in blackness, with a small bonus as real ambient rises.
			var f = 0.8 + 0.2 * clampf(ambient / LOW_AMBIENT, 0.0, 1.0)
			return NVG_RADIUS * f
		"thermal":
			return THERMAL_RADIUS
		_:  # dark, bare-eyed
			return DARK_EYE_RADIUS

# a single call: {mode, radius, ambient} describing what the player sees at a point.
static func status_at(g: Dictionary, city: Dictionary, state: Dictionary,
		wx: float, wy: float, hour: float) -> Dictionary:
	var ambient = ambient_at(g, city, state, wx, wy, hour)
	var inl = in_light(g, city, wx, wy)
	return {"mode": vision_mode(state, ambient),
		"radius": visibility_radius(state, ambient, inl),
		"ambient": ambient, "in_light": inl}

# --- concealment & detection -------------------------------------------------
# concealment 0..1: 1 = fully hidden (dark, no torch, not in a lamp), 0 = fully visible.
static func concealment(state: Dictionary, ambient: float, in_light: bool = false) -> float:
	var c = (1.0 - clampf(ambient / DAY_AMBIENT, 0.0, 1.0)) * 0.7   # darkness hides
	if not state.get("torch", false):
		c += 0.15                                                     # no glow of your own
	if in_light:
		c -= 0.5                                                      # standing in a lamp = exposed
	return clampf(c, 0.0, 1.0)

# does a camera at `cam_id` detect a player standing at (px,py)? Returns
# {seen:bool, clarity:0..1, in_light:bool}. Clarity is deterministic and ready to
# feed a Skills/Awareness roll once that wiring exists (not a roll itself).
static func camera_sees(g: Dictionary, city: Dictionary, state: Dictionary,
		cam_id: String, px: float, py: float, hour: float) -> Dictionary:
	var by = g["comp_by_id"]
	if not by.has(cam_id):
		return {"seen": false, "clarity": 0.0, "in_light": false}
	var cam = by[cam_id]
	var cx = float(cam.get("x", px))
	var cy = float(cam.get("y", py))
	var dx = px - cx
	var dy = py - cy
	var dist = sqrt(dx * dx + dy * dy)
	var ambient = ambient_at(g, city, state, px, py, hour)
	var inl = in_light(g, city, px, py)
	var conc = concealment(state, ambient, inl)
	# camera quality scales with block wealth (better sensors in rich districts)
	var q = 0.6 + 0.35 * float(cam.get("wealth", 0.5))
	var cam_r = CAM_BASE_RADIUS + float(cam.get("wealth", 0.5)) * 20.0
	if dist > cam_r:
		return {"seen": false, "clarity": 0.0, "in_light": inl}
	var clarity = (1.0 - conc) * (1.0 - dist / cam_r) * q
	return {"seen": clarity >= CAM_SEE_THRESHOLD, "clarity": clarity, "in_light": inl}

# --- render field ------------------------------------------------------------
# a uniform grid of visibility STATUS dicts; the vision render node (built later)
# paints this. Pure of (g, city, state, hour, bbox, step).
static func compute_field(g: Dictionary, city: Dictionary, state: Dictionary,
		hour: float, xmin: float, xmax: float, ymin: float, ymax: float, step: float) -> Array:
	var out: Array = []
	var y = ymin
	while y <= ymax + 0.001:
		var row: Array = []
		var x = xmin
		while x <= xmax + 0.001:
			row.append(status_at(g, city, state, x, y, hour))
			x += step
		out.append(row)
		y += step
	return out

# determinism fingerprint of the lit-source set (for cross-process byte-identity).
static func fingerprint(g: Dictionary, city: Dictionary, hour: float) -> int:
	var H = load("res://scripts/core/Hashing.gd")
	var ids := []
	for s in light_sources(g, city):
		ids.append(s["id"])
	return H.fnv1a_32("vis|" + str(hour) + "|" + str(ids))
