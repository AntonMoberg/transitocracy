extends SceneTree
## Founded towns' district edges: arterial stretches running inside a
## district (the district spills over the road), sliver blocks, and the
## start town's people and homes. Arguments: -- seeds=A,B,C

const Setup = preload("res://scripts/simulation/region_setup.gd")
const Geography = preload("res://scripts/simulation/state_geography.gd")
const Patterns = preload("res://scripts/simulation/street_patterns.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")


func _initialize() -> void:
	call_deferred("_run")


func _run() -> void:
	var seeds: Array = [1729, 7, 42]
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seeds="):
			seeds = Array(argument.substr(6).split(",")).map(func(text): return int(text))
	for seed_value in seeds:
		var region = Setup.build(seed_value, 0.1).region
		var start: int = region.start_city_id
		var people := 0
		var area := 0.0
		var homes := 0
		var buildings := 0
		for n in region.neighborhoods:
			if n.city_id == start:
				people += n.population
				homes += n.housing_capacity
				buildings += n.buildings.size()
				if n.street_layout != null:
					area += Geography.polygon_area(n.street_layout.polygon)
		print("seed %d: start town %s, %d districts, %d people, %.2f km2, %d homes, %d buildings" % [seed_value, region.cities[start].name, region.cities[start].neighborhood_ids.size(), people, area, homes, buildings])
		for n in region.neighborhoods:
			if n.street_layout == null:
				continue
			var polygon: PackedVector2Array = n.street_layout.polygon
			var box: Rect2 = Geography._bounds(polygon)
			var inside_km := 0.0
			var culprits: Dictionary = {}
			for link in region.road_links:
				if link.road_class not in [Roads.ARTERIAL, Roads.COLLECTOR] or link.points.size() < 2 or link.managed_neighborhood_id >= 0:
					continue
				if not Geography._bounds(link.points).intersects(box):
					continue
				for index in range(1, link.points.size()):
					var a: Vector2 = link.points[index - 1]
					var b: Vector2 = link.points[index]
					var steps: int = maxi(1, ceili(a.distance_to(b) / 0.01))
					for step in range(steps):
						var point: Vector2 = a.lerp(b, (step + 0.5) / steps)
						if Geometry2D.is_point_in_polygon(point, polygon) and _ring_distance(point, polygon) > 0.012:
							inside_km += a.distance_to(b) / steps
							culprits[link.id] = "%s at %s" % [link.road_class, point]
			var slivers := 0
			for block in n.street_layout.blocks:
				if not block.park and not block.get("demolished", false) and Patterns._depth(block.polygon) < 0.035 and Geography.polygon_area(block.polygon) > 0.0015:
					slivers += 1
			if inside_km > 0.05 or slivers > 0:
				print("  district %d (city %d): road inside %.2f km, %d sliver blocks" % [n.id, n.city_id, inside_km, slivers])
				for id in culprits.keys().slice(0, 4):
					print("    link %d %s" % [id, culprits[id]])
	quit(0)


static func _ring_distance(point: Vector2, polygon: PackedVector2Array) -> float:
	var best := INF
	for index in range(polygon.size()):
		best = minf(best, point.distance_to(Geometry2D.get_closest_point_to_segment(point, polygon[index], polygon[(index + 1) % polygon.size()])))
	return best
