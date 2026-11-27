extends Node2D
# M17 HUD overlay — the *presentation* half. Pure consumer of UIState.build():
# the deterministic projection (HP/inventory/comms/map/dialogue/quest/progress/
# vehicle panels + input resolution) all lives in UIState and is headlessly
# verified. This node only paints it and routes Godot input through
# UIState.resolve_key (semantic action via the keymap, never chr()). No RNG, no
# world mutation — it draws rects and calls queue_redraw, so it drops into the
# scene graph whenever a display is available (in a headed build it should sit on
# a fixed layer above the camera so it does not scroll). Real font/sprite art is
# P2; here each panel is a labeled bar whose length encodes the projected ratio.

const UISTATE = preload("res://scripts/core/UIState.gd")

var _hud := {}
var _world := {}

# Feed the raw world state each frame; returns the projected HUD dict.
func refresh(world: Dictionary) -> Dictionary:
	_world = world
	_hud = UISTATE.build(world)
	queue_redraw()
	return _hud

# Headline bars for the active panel: each is a filled rect whose width encodes
# the projected ratio. Colors signal state (hp red when down, inventory yellow
# when overweight, vehicle red under 25% durability).
func _draw():
	if _hud.is_empty():
		return
	var panel := str(_hud.get("selected_panel", "status"))
	draw_rect(Rect2(8.0, 8.0, 336.0, 120.0), Color(0.0, 0.0, 0.0, 0.55), true)
	draw_rect(Rect2(8.0, 8.0, 336.0, 16.0), _panel_accent(panel), true)
	var y := 32.0
	for row in _panel_rows(panel):
		draw_rect(Rect2(16.0, y, 320.0, 12.0), Color(0.15, 0.15, 0.15, 0.9), true)
		draw_rect(Rect2(16.0, y, 320.0 * float(row.get("ratio", 0.0)), 12.0), row.get("color", Color(0.3, 0.7, 0.3)), true)
		y += 18.0

# Each row: a ratio + a color. Bars only where a live value exists.
func _panel_rows(panel: String) -> Array:
	var out: Array = []
	match panel:
		"status":
			var st = _hud.get("status", {})
			if st.has("hp"): out.append({"ratio": float(st.get("hp_ratio", 0.0)), "color": Color(0.8, 0.25, 0.25)})
		"inventory":
			var iv = _hud.get("inventory", {})
			if iv.has("load_ratio"):
				out.append({"ratio": clampf(float(iv.get("load_ratio", 0.0)), 0.0, 1.0),
					"color": Color(0.85, 0.75, 0.2) if bool(iv.get("overweight", false)) else Color(0.3, 0.7, 0.3)})
		"progress":
			var pr = _hud.get("progress", {})
			if pr.get("kind") == "search" and pr.get("search", {}).has("ratio"):
				out.append({"ratio": float(pr["search"]["ratio"]), "color": Color(0.3, 0.6, 0.9)})
			if pr.get("kind") == "hack" and pr.get("hack", {}).has("ratio"):
				out.append({"ratio": float(pr["hack"]["ratio"]), "color": Color(0.9, 0.5, 0.3)})
		"vehicle":
			var vp = _hud.get("vehicle", {})
			if bool(vp.get("in_vehicle", false)):
				out.append({"ratio": clampf(float(vp.get("durability_ratio", 1.0)), 0.0, 1.0),
					"color": Color(0.8, 0.25, 0.25) if vp.get("durability_ratio", 1.0) < 0.25 else Color(0.3, 0.7, 0.3)})
	return out

func _panel_accent(panel: String) -> Color:
	match panel:
		"status": return Color(0.8, 0.25, 0.25)
		"inventory": return Color(0.85, 0.75, 0.2)
		"comms": return Color(0.3, 0.6, 0.9)
		"map": return Color(0.4, 0.7, 0.4)
		"quest": return Color(0.6, 0.4, 0.8)
		"dialogue": return Color(0.3, 0.75, 0.75)
		"progress": return Color(0.9, 0.5, 0.3)
		"vehicle": return Color(0.7, 0.5, 0.2)
		_: return Color(0.5, 0.5, 0.5)

# Route Godot key events through the keymap (semantic action), then drive the
# menu cursor or switch the active panel. Movement/confirm/cancel all resolve
# via UIState.resolve_key — never compared as chr(keycode).
func _unhandled_input(event) -> void:
	if not (event is InputEventKey) or not bool(event.get("pressed", false)):
		return
	var action := UISTATE.resolve_key(event.keycode)
	# open dialogue: arrow keys move the option cursor
	var dlg = _hud.get("dialogue", {})
	if bool(dlg.get("active", false)) and action in ["up", "down", "left", "right"]:
		var opts = dlg.get("options", [])
		if not opts.is_empty():
			var ni := UISTATE.menu_nav(opts, int(dlg.get("cursor", 0)), action)
			if ni != int(dlg.get("cursor", 0)):
				_set_cursor(ni)
				queue_redraw()
	# action keys switch the focused panel
	var _PANEL_MAP := {"inventory": "inventory", "map": "map", "comms": "comms", "questlog": "quest"}
	if _PANEL_MAP.has(action):
		_world["active_panel"] = _PANEL_MAP[action]
		_hud = UISTATE.build(_world)
		queue_redraw()
	# confirm/cancel close menus
	if action in ["confirm", "cancel"]:
		_world["active_panel"] = "status"
		_hud = UISTATE.build(_world)
		queue_redraw()

func _set_cursor(ni: int) -> void:
	if not _world.has("dialogue") or not (_world["dialogue"] is Dictionary):
		_world["dialogue"] = {}
	var d = _world["dialogue"].duplicate(true)
	d["cursor"] = ni
	_world["dialogue"] = d
