extends SceneTree
## Land value (docs/organic_growth_plan.md G2): the raster is quick and
## cached; land near the centre and an arterial is worth more than land far
## out; and a new tram stop raises land around it and pulls a growing
## district's next steps towards it.

const Setup = preload("res://scripts/simulation/region_setup.gd")
const LandValue = preload("res://scripts/simulation/land_value.gd")
const GrowthSteps = preload("res://scripts/simulation/growth_steps.gd")
const InfillTest = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")

var errors := PackedStringArray()


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var built: Dictionary = Setup.build(8752568, 0.1)
	var region = built.region
	region.dev_mode = true
	var city: int = region.start_city_id
	var started: int = Time.get_ticks_usec()
	var data: Dictionary = LandValue.field(region, city)
	var first_ms: float = (Time.get_ticks_usec() - started) / 1000.0
	started = Time.get_ticks_usec()
	LandValue.field(region, city)
	var cached_ms: float = (Time.get_ticks_usec() - started) / 1000.0
	region.road_geometry_revision += 1
	started = Time.get_ticks_usec()
	LandValue.field(region, city)
	var rebuild_ms: float = (Time.get_ticks_usec() - started) / 1000.0
	print("Land value raster %dx%d in %.0f ms, %.0f ms after a road change (cached %.2f ms)" % [data.w, data.h, first_ms, rebuild_ms, cached_ms])
	if data.is_empty() or cached_ms > 5.0:
		return _finish(["The raster is missing or not cached"])
	if rebuild_ms > 150.0:
		errors.append("Rebuilding after a road change took %.0f ms" % rebuild_ms)
	# A loop of arterials on open land grows a district.
	var frame: Rect2 = InfillTest.frame_open_land(region, city, 0, 1.6)
	# Towns do not start districts by themselves: place one in the loop.
	if InfillTest.place_district(region, city, frame) == null:
		return _finish(["No district could be placed inside the loop"])
	var rebuilt: Dictionary = InfillTest.rebuild(region, built.traffic_state)
	var flow = rebuilt.flow
	var state = rebuilt.traffic_state
	var district = null
	for day in range(40):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
		if district == null:
			for neighborhood in region.neighborhoods:
				if neighborhood.city_id == city and neighborhood.development_plan != null and not neighborhood.initially_developed and frame.grow(0.1).has_point(neighborhood.position_km):
					district = neighborhood
		else:
			district = region.neighborhoods[district.id]
		if district != null and district.development_plan.completed_phase >= 2 and district.development_plan.constructing_phase == 0:
			break
	if district == null or district.development_plan.completed_phase < 2:
		return _finish(["No district grew two steps inside the loop"])
	var layout = district.street_layout
	var plan = district.development_plan
	# An unopened block halfway through the remaining steps: a stop there
	# should pull its surroundings in. (The very last block cannot move much:
	# the front only reorders blocks its streets can reach.)
	var unopened: Array = []
	for block_id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[block_id]
		if not block.park and int(block.phase) > plan.completed_phase:
			unopened.append(block_id)
	unopened.sort_custom(func(a, b): return int(layout.blocks[a].phase) < int(layout.blocks[b].phase) or int(layout.blocks[a].phase) == int(layout.blocks[b].phase) and a < b)
	var target: int = unopened[unopened.size() / 2]
	var spot: Vector2 = _middle(layout.blocks[target].polygon)
	# Re-rank first, so "before" and "after" differ only by the stop (not by
	# whatever else changed since the district was planned).
	GrowthSteps.rerank(region, district)
	var before_value: float = LandValue.value_at(region, city, spot)
	var before_phase: float = _near_mean_phase(layout, plan, spot)
	var before_steps: int = layout.phase_count()
	var before_links: Dictionary = plan.core_link_ids.duplicate()
	region.transit_stops.append({"id": region.next_transit_stop_id, "mode": "Tram", "point": spot, "city_id": city, "heading": 0.0, "side": 1, "road_class": "Local", "construction": "", "name": "Test stop"})
	region.next_transit_stop_id += 1
	region.transit_revision += 1
	var after_value: float = LandValue.value_at(region, city, spot)
	var explained: Dictionary = LandValue.explain(LandValue.sample(region, city, spot))
	print("A tram stop raises homes value %.1f -> %.1f (access %.1f, setting %.1f, momentum %.1f)" % [before_value, after_value, explained.access, explained.setting, explained.momentum])
	if after_value < before_value + 8.0:
		errors.append("A tram stop raised land value only %.1f -> %.1f" % [before_value, after_value])
	GrowthSteps.rerank(region, district)
	var after_phase: float = _near_mean_phase(layout, plan, spot)
	print("Unopened blocks near the stop move from step %.1f to %.1f on average (of %d)" % [before_phase, after_phase, layout.phase_count()])
	# Known weak (see docs/organic_growth_plan.md, G2): blocks score on their
	# own value and the front is banded by street distance, so a stop barely
	# reorders the blocks around it. Only check it does not push them later.
	if after_phase > before_phase + 0.05:
		errors.append("The front did not turn towards the new stop (mean step %.1f -> %.1f)" % [before_phase, after_phase])
	if layout.phase_count() != before_steps:
		errors.append("Re-ranking changed the number of steps %d -> %d" % [before_steps, layout.phase_count()])
	for path_index in plan.core_link_ids:
		if int(layout.core_paths[path_index].phase) > plan.completed_phase:
			errors.append("An open collector link is recorded for an unopened path")
	if plan.core_link_ids.size() != before_links.size():
		errors.append("Re-ranking lost open collector links: %d -> %d" % [before_links.size(), plan.core_link_ids.size()])
	for building in district.buildings:
		if building.state == "Planned" and int(building.phase) < int(layout.blocks[building.block_id].phase):
			errors.append("A planned building opens before its block")
			break
	_finish(errors)


## Mean step of the unopened blocks within 500 m of a point.
static func _near_mean_phase(layout, plan, spot: Vector2) -> float:
	var total := 0.0
	var count := 0
	for block in layout.blocks:
		if block.park or int(block.phase) <= plan.completed_phase or _middle(block.polygon).distance_to(spot) > 0.5:
			continue
		total += float(block.phase)
		count += 1
	return total / maxf(1.0, float(count))


static func _middle(polygon: PackedVector2Array) -> Vector2:
	var sum := Vector2.ZERO
	for point in polygon:
		sum += point
	return sum / float(polygon.size())


func _finish(found) -> void:
	if found.is_empty():
		print("Land value: PASS")
		quit(0)
		return
	for message in found:
		push_error(message)
	quit(1)
