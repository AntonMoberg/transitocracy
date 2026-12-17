extends Control
## Small line icons for the Transit drawer's buttons, drawn to the control's
## size: the modes (bus, tram, metro), the tasks (place stops, new line) and
## how metro is built (tunnel, viaduct). Teal on a pressed button, else grey.

const GameHUD = preload("res://scripts/ui/game_hud.gd")

const BUS := "bus"
const TRAM := "tram"
const METRO := "metro"
const STOP := "stop"
const LINE := "line"
const REMOVE := "remove"
const WAY := "way"
const TUNNEL := "tunnel"
const VIADUCT := "viaduct"

var kind := ""


func _init(new_kind: String = "") -> void:
	kind = new_kind
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	custom_minimum_size = Vector2(28, 24)


func _ready() -> void:
	# Its button redraws when pressed or released, signal or not.
	var button: BaseButton = _button()
	if button != null:
		button.draw.connect(queue_redraw)


func _button() -> BaseButton:
	var node: Node = get_parent()
	while node != null and not (node is BaseButton):
		node = node.get_parent()
	return node as BaseButton


func _pressed() -> bool:
	var button: BaseButton = _button()
	return button != null and button.button_pressed


func _draw() -> void:
	var c: Color = GameHUD.ACCENT if _pressed() else GameHUD.INK
	# Drawn on a 28 x 24 grid, scaled to fit and centred.
	var s: float = minf(size.x / 28.0, size.y / 24.0)
	draw_set_transform((size - Vector2(28, 24) * s) * 0.5, 0.0, Vector2(s, s))
	match kind:
		BUS:
			draw_rect(Rect2(3, 5, 22, 13), c, false, 1.8)
			for x in [6.0, 12.0, 18.0]:
				draw_rect(Rect2(x, 8, 4, 4), c)
			draw_line(Vector2(3, 14), Vector2(25, 14), c, 1.2)
			draw_circle(Vector2(8, 19.5), 2.4, c)
			draw_circle(Vector2(20, 19.5), 2.4, c)
		TRAM:
			# Pantograph, two sections, rails.
			draw_polyline(PackedVector2Array([Vector2(10, 6), Vector2(14, 2), Vector2(18, 6)]), c, 1.4, true)
			draw_line(Vector2(11, 2), Vector2(17, 2), c, 1.4)
			draw_rect(Rect2(2, 6, 24, 12), c, false, 1.8)
			draw_line(Vector2(14, 6), Vector2(14, 18), c, 1.2)
			for x in [5.0, 9.0, 16.0, 20.0]:
				draw_rect(Rect2(x, 9, 3, 4), c)
			draw_line(Vector2(1, 21), Vector2(27, 21), c, 1.4)
			for x in [7.0, 21.0]:
				draw_circle(Vector2(x, 19.5), 1.6, c)
		METRO:
			# A train's front in a tunnel mouth.
			draw_arc(Vector2(14, 13), 11.0, PI, TAU, 20, c, 1.6, true)
			draw_line(Vector2(3, 13), Vector2(3, 22), c, 1.6)
			draw_line(Vector2(25, 13), Vector2(25, 22), c, 1.6)
			draw_rect(Rect2(8, 7, 12, 12), c, false, 1.6)
			draw_rect(Rect2(10, 9, 8, 4), c)
			draw_circle(Vector2(11, 16), 1.1, c)
			draw_circle(Vector2(17, 16), 1.1, c)
			draw_line(Vector2(8, 22), Vector2(20, 22), c, 1.4)
		STOP:
			# A stop sign on its pole.
			draw_line(Vector2(14, 11), Vector2(14, 23), c, 1.8)
			draw_circle(Vector2(14, 7), 5.5, c)
			draw_circle(Vector2(14, 7), 2.6, Color.WHITE)
			draw_line(Vector2(10, 23), Vector2(18, 23), c, 1.6)
		WAY:
			# A track of its own between two fences.
			for x in [3.0, 25.0]:
				draw_line(Vector2(x, 3), Vector2(x, 22), c, 1.4)
				for y in [6.0, 12.0, 18.0]:
					draw_line(Vector2(x - 1.5, y), Vector2(x + 1.5, y), c, 1.4)
			for x in [10.5, 17.5]:
				draw_line(Vector2(x, 2), Vector2(x, 23), c, 1.8)
			for y in [5.0, 10.0, 15.0, 20.0]:
				draw_line(Vector2(8, y), Vector2(20, y), c, 1.4)
		REMOVE:
			# A stop sign struck through.
			draw_line(Vector2(11, 11), Vector2(11, 23), c, 1.8)
			draw_circle(Vector2(11, 7), 5.5, c)
			draw_circle(Vector2(11, 7), 2.6, Color.WHITE)
			draw_line(Vector2(7, 23), Vector2(15, 23), c, 1.6)
			draw_line(Vector2(17, 13), Vector2(25, 21), c, 2.4)
			draw_line(Vector2(25, 13), Vector2(17, 21), c, 2.4)
		LINE:
			# Stops joined by a line.
			var path := PackedVector2Array([Vector2(4, 19), Vector2(11, 9), Vector2(18, 15), Vector2(24, 5)])
			draw_polyline(path, c, 2.2, true)
			for point in [path[0], path[3]]:
				draw_circle(point, 3.0, c)
				draw_circle(point, 1.4, Color.WHITE)
			for point in [path[1], path[2]]:
				draw_circle(point, 2.0, Color.WHITE)
				draw_arc(point, 2.0, 0.0, TAU, 12, c, 1.2, true)
		TUNNEL:
			draw_line(Vector2(1, 8), Vector2(27, 8), Color(c, 0.5), 1.2)
			draw_arc(Vector2(14, 21), 9.0, PI, TAU, 18, c, 1.8, true)
			draw_line(Vector2(5, 21), Vector2(23, 21), c, 1.6)
			for x in [3.0, 9.0, 19.0, 25.0]:
				draw_line(Vector2(x, 3), Vector2(x - 2, 6), Color(c, 0.5), 1.0)
		VIADUCT:
			draw_line(Vector2(1, 7), Vector2(27, 7), c, 2.4)
			for x in [5.0, 14.0, 23.0]:
				draw_line(Vector2(x, 8), Vector2(x, 21), c, 2.0)
			draw_line(Vector2(1, 22), Vector2(27, 22), Color(c, 0.5), 1.2)
	draw_set_transform(Vector2.ZERO)
