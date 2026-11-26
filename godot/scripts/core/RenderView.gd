extends Node2D
# M16 render node — the *presentation* half. It is a pure consumer of
# Renderer.renderables(): the deterministic logic (draw range, streaming, camera
# cull, layer cull, screen projection) all lives in Renderer and is headlessly
# verified. This node just paints the primitives it's given. No RNG, no world
# mutation, no display access inside a pure function — it only calls queue_redraw
# and draws rects, so it can be dropped into the scene graph whenever a display
# is available. The game feeds it each frame after the streaming engine updates.

const RENDERER = preload("res://scripts/core/Renderer.gd")
const TOPO = preload("res://scripts/core/Topology.gd")

var _city
var _stream := {}
var _floors := {}
var _active_layer := 1
var _view_radius := 2.0 * TOPO.BLOCK_SIZE
var _player_wx := 0.0
var _player_wy := 0.0

# Call every frame from the engine after update() has moved the stream.
func refresh(city: Dictionary, player_wx: float, player_wy: float,
		stream: Dictionary, floors: Dictionary, active_layer: int, view_radius: float) -> int:
	_city = city
	_player_wx = player_wx
	_player_wy = player_wy
	_stream = stream
	_floors = floors
	_active_layer = active_layer
	_view_radius = view_radius
	queue_redraw()
	return _prim_count()

func _prim_count() -> int:
	var loaded := (_stream.get("loaded", []) as Array)
	var rv: Array = RENDERER.renderables(_city, _player_wx, _player_wy, loaded, _floors,
		_active_layer, _view_radius)
	return rv.size()

func _draw():
	var rv: Array = RENDERER.renderables(_city, _player_wx, _player_wy,
		(_stream.get("loaded", []) as Array), _floors, _active_layer, _view_radius)
	# higher y first so nearer (lower) blocks paint over farther ones
	rv.sort_custom(func(a, b): return float(a["y"]) > float(b["y"]))
	var half := _view_radius
	for prim in rv:
		var rect := Rect2(float(prim["x"]) - half, float(prim["y"]) - half, half * 2.0, half * 2.0)
		draw_rect(rect, _zone_color(str(prim["zone"])), true)

# economical stylized fill by zoning (expand to sprites/textures at P2)
func _zone_color(zone: String) -> Color:
	match zone:
		"commercial": return Color(0.78, 0.70, 0.40)
		"industrial": return Color(0.50, 0.52, 0.58)
		"residential": return Color(0.40, 0.62, 0.42)
		"mixed_use": return Color(0.62, 0.56, 0.66)
		"open_lands": return Color(0.36, 0.46, 0.30)
		_: return Color(0.46, 0.46, 0.50)
