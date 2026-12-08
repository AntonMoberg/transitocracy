extends GridContainer
## Key figures for the selected area: value, a 30-day sparkline and the change.

const GameHUD = preload("res://scripts/ui/game_hud.gd")

## [key, label, format, higher_is_better]
const ROWS = [
	["population", "Population", "count", true],
	["jobs", "Jobs", "count", true],
	["car_share", "By car", "percent", false],
	["transit_share", "By transit", "percent", true],
	["active_share", "Walk / bike", "percent", true],
	["commute_minutes", "Commute", "minutes", false],
	["peak_road_use", "Peak road use", "percent", false],
]

var summaries
var _values: Dictionary = {}
var _sparks: Dictionary = {}
var _changes: Dictionary = {}


class Sparkline extends Control:
	var values := PackedFloat32Array()
	var color := Color("287b88")

	func _draw() -> void:
		if values.size() < 2:
			draw_line(Vector2(0, size.y * 0.5), Vector2(size.x, size.y * 0.5), Color(color, 0.35), 1.0)
			return
		var low: float = values[0]
		var high: float = values[0]
		for value in values:
			low = minf(low, value)
			high = maxf(high, value)
		var span: float = maxf(high - low, maxf(absf(high) * 0.02, 0.0001))
		var points := PackedVector2Array()
		for index in range(values.size()):
			points.append(Vector2(size.x * index / float(values.size() - 1), size.y - 2.0 - (size.y - 4.0) * (values[index] - low) / span))
		draw_polyline(points, color, 1.5, true)
		draw_circle(points[points.size() - 1], 2.5, color)


func _ready() -> void:
	columns = 4
	add_theme_constant_override("h_separation", 10)
	add_theme_constant_override("v_separation", 3)
	for row in ROWS:
		var label := Label.new()
		label.text = row[1]
		label.add_theme_color_override("font_color", GameHUD.MUTED)
		label.add_theme_font_size_override("font_size", 13)
		add_child(label)
		var value := Label.new()
		value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
		value.custom_minimum_size.x = 64
		value.add_theme_font_size_override("font_size", 14)
		add_child(value)
		_values[row[0]] = value
		var spark := Sparkline.new()
		spark.custom_minimum_size = Vector2(90, 18)
		spark.size_flags_vertical = Control.SIZE_SHRINK_CENTER
		spark.tooltip_text = "Last 30 days"
		add_child(spark)
		_sparks[row[0]] = spark
		var change := Label.new()
		change.custom_minimum_size.x = 52
		change.add_theme_font_size_override("font_size", 12)
		add_child(change)
		_changes[row[0]] = change


func show_area(area_id: int) -> void:
	var figures: Dictionary = summaries.figures_for(area_id) if summaries != null else {}
	visible = not figures.is_empty()
	if not visible:
		return
	for row in ROWS:
		var key: String = row[0]
		var series: PackedFloat32Array = summaries.series_for(area_id, key)
		_values[key].text = format_value(float(figures[key]), row[2])
		_sparks[key].values = series
		_sparks[key].queue_redraw()
		var change_label: Label = _changes[key]
		if series.size() >= 2:
			var delta: float = series[series.size() - 1] - series[0]
			var good: bool = (delta >= 0.0) == bool(row[3])
			change_label.text = format_change(delta, row[2])
			change_label.add_theme_color_override("font_color", GameHUD.MUTED if is_zero_approx(delta) else (Color("2f8a4f") if good else Color("c0503f")))
		else:
			change_label.text = ""


static func format_value(value: float, kind: String) -> String:
	match kind:
		"percent":
			return "%d%%" % roundi(value * 100.0)
		"minutes":
			return "%d min" % roundi(value)
	if absf(value) >= 1000000.0:
		return "%.1fM" % (value / 1000000.0)
	if absf(value) >= 10000.0:
		return "%.0fk" % (value / 1000.0)
	return "%d" % roundi(value)


static func format_change(delta: float, kind: String) -> String:
	if is_zero_approx(delta):
		return "±0"
	var prefix: String = "+" if delta > 0.0 else "−"
	match kind:
		"percent":
			return "%s%d pt" % [prefix, roundi(absf(delta) * 100.0)]
		"minutes":
			return "%s%d min" % [prefix, roundi(absf(delta))]
	return prefix + format_value(absf(delta), kind)
