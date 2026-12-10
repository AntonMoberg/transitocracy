extends SceneTree
## Diagnoses infill of a strip between the town's north edge and a new road:
## proposals, their patterns and frontage, leftover land, seam streets, and
## how far each district has grown after N days. Arguments: -- days=N depth=KM

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Planner = preload("res://scripts/simulation/development_planner.gd")
const Areas = preload("res://scripts/simulation/development_areas.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const InfillSmoke = preload("res://tests/infill_growth_smoke.gd")
const DayCalculator = preload("res://scripts/simulation/multiscale_day_calculator.gd")
const Shot = preload("res://tools/growth_sequence_shot.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var days := 90
	var depth := 0.3
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("days="):
			days = int(argument.substr(5))
		elif argument.begins_with("depth="):
			depth = float(argument.substr(6))
	var built: Dictionary = Setup.build(8752568, 0.1)
	var region = built.region
	region.dev_mode = true
	var city: int = region.start_city_id
	var town: Rect2 = InfillSmoke._built_bounds(region, city)
	var frame: Rect2 = Shot.new()._strip(region, town, depth)
	var strip_area := 0.0
	for area in Areas.compute(region, city):
		if area.qualifies and Geography._bounds(area.polygon).intersects(frame):
			strip_area += area.area_km2
			print("Area %.3f km2, frontage %s" % [area.area_km2, area.frontage])
	for candidate in region.development_candidates:
		if candidate.has("area_piece") and frame.grow(0.05).has_point(candidate.center_km):
			print("Site %s at %s" % [candidate.get("key", "?"), candidate.center_km])
	var flow = built.flow
	var state = built.traffic_state
	for day in range(days):
		var result: Dictionary = DayCalculator.advance_day(region, region.current_day_key + 1, flow, state)
		region = result.region
		flow = result.flow
		state = result.traffic_state
	var covered := 0.0
	for n in region.neighborhoods:
		if n.initially_developed or n.street_layout == null or not frame.grow(0.05).has_point(n.position_km):
			continue
		var layout = n.street_layout
		var plan = n.development_plan
		var blocks_area := 0.0
		var sizes: Array = []
		for block in layout.blocks:
			if block.get("demolished", false):
				continue
			blocks_area += Geography.polygon_area(block.polygon)
			var box: Rect2 = Geography._bounds(block.polygon)
			sizes.append("%dx%d" % [roundi(box.size.x * 1000), roundi(box.size.y * 1000)])
		covered += Geography.polygon_area(layout.polygon)
		var counts := {"Planned": 0, "Constructing": 0, "Complete": 0}
		var open_planned := 0
		for b in n.buildings:
			counts[b.state] = int(counts.get(b.state, 0)) + 1
			if b.state == "Planned" and b.phase <= plan.completed_phase:
				open_planned += 1
		print("District %d %s: step %d/%d (building %d), %d blocks (%.3f km2 of layout %.3f), closed streets %d, buildings %s, waiting on open streets %d" % [n.id, layout.interior_style, plan.completed_phase, layout.phase_count(), plan.constructing_phase, layout.blocks.size(), blocks_area, Geography.polygon_area(layout.polygon), layout.closed_edges.size(), counts, open_planned])
		print("  block sizes (m): %s" % [", ".join(sizes)])
		var outside := 0.0
		for block in layout.blocks:
			var inside := 0.0
			for part in Geometry2D.intersect_polygons(block.polygon, layout.polygon):
				inside += Geography.polygon_area(part)
			outside += Geography.polygon_area(block.polygon) - inside
		var overlap := 0.0
		for i in range(layout.blocks.size()):
			for j in range(i + 1, layout.blocks.size()):
				if layout.blocks[i].get("demolished", false) or layout.blocks[j].get("demolished", false):
					continue
				for part in Geometry2D.intersect_polygons(layout.blocks[i].polygon, layout.blocks[j].polygon):
					overlap += Geography.polygon_area(part)
		var demolished := 0
		var demolished_area := 0.0
		for block in layout.blocks:
			if block.get("demolished", false):
				demolished += 1
				demolished_area += Geography.polygon_area(block.polygon)
				var box: Rect2 = Geography._bounds(block.polygon)
				var near := ""
				for link in region.road_links:
					if link.managed_neighborhood_id >= 0 or link.points.size() < 2:
						continue
					for k in range(1, link.points.size()):
						var c: Vector2 = box.get_center()
						var d: float = c.distance_to(Geometry2D.get_closest_point_to_segment(c, link.points[k - 1], link.points[k]))
						if d < maxf(box.size.x, box.size.y) * 0.6:
							near += " %s#%d(%.0fm)" % [link.road_class, link.id, d * 1000.0]
				print("    demolished %dx%d m at %s near%s" % [roundi(box.size.x * 1000), roundi(box.size.y * 1000), box.get_center(), near])
		print("  demolished %d blocks, %.3f km2" % [demolished, demolished_area])
		print("  blocks outside the layout %.3f km2, overlapping each other %.3f km2, layout polygon %d points" % [outside, overlap, layout.polygon.size()])
	print("Strip area %.3f km2, districts cover %.3f km2" % [strip_area, covered])
	quit(0)
