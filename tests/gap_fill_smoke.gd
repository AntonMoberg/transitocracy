extends SceneTree
## Gaps between districts: found inside the town, bounded by districts and
## main roads; filled as parks (municipal: desirability), plazas or parking;
## open land and built land are refused.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Fill = preload("res://scripts/simulation/gap_fill.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var region = Setup.build(8752568, 0.1).region
	region.dev_mode = true
	var city: int = region.start_city_id
	var center: Vector2 = region.cities[city].center_km
	var built: Vector2 = region.neighborhoods[region.cities[city].neighborhood_ids[0]].street_layout.blocks[0].polygon[0].lerp(region.neighborhoods[region.cities[city].neighborhood_ids[0]].street_layout.blocks[0].polygon[2], 0.5)
	if Fill.find(region, city, built).has("polygon"):
		errors.append("Built land was offered as a gap")
	if Fill.find(region, city, center + Vector2(6.0, 6.0)).has("polygon"):
		errors.append("Open country was offered as a gap")
	# Search the town for gaps.
	var gaps: Array = []
	var seen: Array = []
	var slowest := 0.0
	for y in range(-20, 21):
		for x in range(-20, 21):
			var point: Vector2 = center + Vector2(x, y) * 0.06
			if seen.any(func(polygon) -> bool: return Geometry2D.is_point_in_polygon(point, polygon)):
				continue
			var started: int = Time.get_ticks_usec()
			var gap: Dictionary = Fill.find(region, city, point)
			slowest = maxf(slowest, (Time.get_ticks_usec() - started) / 1000.0)
			if gap.has("polygon"):
				seen.append(gap.polygon)
				gaps.append({"point": point, "gap": gap})
	print("%d gaps in the town (slowest search %.1f ms): %s" % [gaps.size(), slowest, gaps.map(func(g) -> String: return "%.0f m²" % (g.gap.area_km2 * 1000000.0))])
	if gaps.is_empty():
		return _finish(["No gap found between the founded districts"])
	if slowest > 60.0:
		errors.append("Finding a gap took %.0f ms" % slowest)
	var before: int = region.neighborhoods.size()
	var kinds: Array = Fill.ORDER
	for index in range(mini(gaps.size(), 3)):
		var kind: String = kinds[index % kinds.size()]
		var outcome: Dictionary = Fill.apply(region, city, gaps[index].point, kind)
		if not outcome.get("ok", false):
			errors.append("Filling a gap with %s failed: %s" % [kind, outcome.get("reason", "")])
			continue
		var filled = region.neighborhoods[outcome.neighborhood_id]
		print("Filled %s (%s): %.0f m², $%d" % [filled.name, kind, filled.street_layout.blocks[0].area_ha * 10000.0, outcome.cost])
		if filled.population != 0 or filled.street_layout.edges.size() != 0 or not filled.street_layout.blocks[0].park:
			errors.append("A filled gap must be an empty block without streets")
		if Fill.find(region, city, gaps[index].point).has("polygon"):
			errors.append("A filled gap is still offered")
	if region.neighborhoods.size() == before:
		errors.append("Nothing was filled")
	# A filled park counts as a municipal park.
	var bonuses: Dictionary = load("res://scripts/simulation/municipal_parks.gd").bonuses(region)
	preload("res://tests/infill_growth_smoke.gd").rebuild(region)
	if not region.validation_errors().is_empty():
		errors.append("The region is invalid after filling: %s" % region.validation_errors())
	print("Park bonuses now reach %d districts" % bonuses.size())
	_finish(errors)


func _finish(found) -> void:
	if found.is_empty():
		print("Gap fill: PASS")
	else:
		push_error("; ".join(found))
	quit(0 if found.is_empty() else 1)
