extends Control
## A line drawn as on a transit map, top to bottom: its stops as rings on a
## bar of the line's colour, each with its name, its platform, the other
## lines that call there (dots in their colours: a change of line) and the
## distance to the next stop. A loop's bar runs on past the last stop back to
## the first. Hovering a stop tells `hovered`; its × takes it out of the line.

const GameHUD = preload("res://scripts/ui/game_hud.gd")

signal remove_requested(index: int)
signal hovered(index: int)

const ROW := 24.0
const BAR_X := 14.0
const TEXT_X := 30.0
const CROSS := 16.0
const DETAIL_W := 130.0

## [{name, detail, transfers: Array[Color], next_km (to the next stop; -1 none)}]
var stops: Array = []
var color := Color("26363c")
var loop := false
var removable := true
var hover_index := -1


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	tooltip_text = " " # so _get_tooltip is asked


func show_line(new_stops: Array, new_color: Color, new_loop: bool) -> void:
	stops = new_stops
	color = new_color
	loop = new_loop
	hover_index = -1
	custom_minimum_size.y = ROW * (stops.size() + (0.6 if loop else 0.0)) + 6.0
	visible = not stops.is_empty()
	queue_redraw()


func _row_y(index: int) -> float:
	return 3.0 + ROW * (index + 0.5)


func _draw() -> void:
	if stops.is_empty():
		return
	var font: Font = get_theme_default_font()
	var top: float = _row_y(0)
	var bottom: float = _row_y(stops.size() - 1) + (ROW * 0.6 if loop else 0.0)
	draw_line(Vector2(BAR_X, top), Vector2(BAR_X, bottom), color, 6.0)
	if loop:
		# Back round to the first stop.
		draw_line(Vector2(BAR_X, bottom), Vector2(BAR_X - 8.0, bottom), color, 6.0)
		draw_line(Vector2(BAR_X - 8.0, bottom + 3.0), Vector2(BAR_X - 8.0, top), Color(color, 0.45), 3.0)
	for index in range(stops.size()):
		var stop: Dictionary = stops[index]
		var y: float = _row_y(index)
		if index == hover_index:
			draw_rect(Rect2(0.0, y - ROW * 0.5, size.x, ROW), Color(GameHUD.ACCENT, 0.1))
		var transfers: Array = stop.get("transfers", [])
		draw_circle(Vector2(BAR_X, y), 6.5 if transfers.is_empty() else 7.5, Color.WHITE)
		draw_arc(Vector2(BAR_X, y), 6.5 if transfers.is_empty() else 7.5, 0.0, TAU, 20, GameHUD.INK if not transfers.is_empty() else color, 2.0)
		var x: float = TEXT_X
		var name_room: float = maxf(40.0, size.x - TEXT_X - DETAIL_W - 30.0 - transfers.size() * 10.0)
		draw_string(font, Vector2(x, y + 5.0), String(stop.name), HORIZONTAL_ALIGNMENT_LEFT, name_room, 14, GameHUD.INK)
		x += minf(font.get_string_size(String(stop.name), HORIZONTAL_ALIGNMENT_LEFT, -1, 14).x, name_room) + 6.0
		for other in transfers:
			draw_circle(Vector2(x + 4.0, y), 4.0, other)
			x += 10.0
		var detail: String = String(stop.get("detail", ""))
		var next_km: float = float(stop.get("next_km", -1.0))
		if next_km >= 0.0:
			detail += ("  " if not detail.is_empty() else "") + ("↓ %d m" % roundi(next_km * 1000.0) if next_km < 1.0 else "↓ %.1f km" % next_km)
		var right: float = size.x - (CROSS + 4.0 if removable else 0.0)
		draw_string(font, Vector2(right - DETAIL_W - 4.0, y + 4.0), detail, HORIZONTAL_ALIGNMENT_RIGHT, DETAIL_W, 11, GameHUD.MUTED)
		if removable and index == hover_index:
			var mid := Vector2(size.x - CROSS * 0.5 - 2.0, y)
			draw_line(mid + Vector2(-4, -4), mid + Vector2(4, 4), GameHUD.INK, 1.6)
			draw_line(mid + Vector2(-4, 4), mid + Vector2(4, -4), GameHUD.INK, 1.6)


func _index_at(position: Vector2) -> int:
	var index: int = floori((position.y - 3.0) / ROW)
	return index if index >= 0 and index < stops.size() else -1


func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		var index: int = _index_at(event.position)
		if index != hover_index:
			hover_index = index
			hovered.emit(index)
			queue_redraw()
	elif event is InputEventMouseButton and event.pressed and event.button_index == MOUSE_BUTTON_LEFT:
		var index: int = _index_at(event.position)
		if removable and index >= 0 and event.position.x >= size.x - CROSS - 4.0:
			remove_requested.emit(index)
			accept_event()


func _notification(what: int) -> void:
	if what == NOTIFICATION_MOUSE_EXIT and hover_index >= 0:
		hover_index = -1
		hovered.emit(-1)
		queue_redraw()
	elif what == NOTIFICATION_RESIZED:
		queue_redraw()


func _get_tooltip(position: Vector2) -> String:
	var index: int = _index_at(position)
	if index < 0:
		return ""
	if removable and position.x >= size.x - CROSS - 4.0:
		return "Take %s out of the line" % stops[index].name
	return String(stops[index].get("tip", ""))
