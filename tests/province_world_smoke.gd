extends SceneTree
## Province world fields (7b): the start lies on land near a coast, coasts
## traced before the world grows are unchanged after it grows, and tracing is
## fast enough to run on every join.

const Provinces = preload("res://scripts/world/province_grid.gd")
const WorldField = preload("res://scripts/world/world_field.gd")
const CoastTracer = preload("res://scripts/world/coast_tracer.gd")
const SEEDS := [1, 2, 3, 42, 1729, 8752568, 4337453, 77, 31337, 900001]

var errors := PackedStringArray()


func _initialize() -> void:
	var small_ms := 0.0
	var large_ms := 0.0
	var land_counts: Array[int] = []
	var hole_counts: Array[int] = []
	for seed_value in SEEDS:
		var field = WorldField.new(seed_value)
		var start: Vector2 = field.start_km
		var small: Array[Vector2i] = Provinces.ring(Vector2i.ZERO, 1)
		var large: Array[Vector2i] = Provinces.ring(Vector2i.ZERO, 2)
		var started := Time.get_ticks_usec()
		var first: Dictionary = CoastTracer.trace(field, small)
		small_ms += (Time.get_ticks_usec() - started) / 1000.0
		started = Time.get_ticks_usec()
		var grown: Dictionary = CoastTracer.trace(field, large)
		large_ms += (Time.get_ticks_usec() - started) / 1000.0
		land_counts.append(first.land.size())
		hole_counts.append(first.holes.size())
		# The start site is on land, inside a traced land loop, near a coast.
		var on_land := false
		for loop in first.land:
			on_land = on_land or Geometry2D.is_point_in_polygon(start, loop)
		if not field.is_land(start) or not on_land:
			errors.append("seed %d: the start site is not on traced land" % seed_value)
		var nearest := INF
		for coast in first.coasts:
			for point in coast:
				nearest = minf(nearest, point.distance_to(start))
		if nearest > 30.0:
			errors.append("seed %d: the start is %.0f km from the coast" % [seed_value, nearest])
		# Seams: every coast point traced in the small world lies on the grown
		# world's coast (the lattice is global and the field pure).
		var grown_points: Dictionary = {}
		for coast in grown.coasts:
			for point in coast:
				grown_points[Vector2i(roundi(point.x * 10000.0), roundi(point.y * 10000.0))] = true
		var missing := 0
		var total := 0
		var small_set: Dictionary = {}
		for grid in small:
			small_set[grid] = true
		for coast in first.coasts:
			for point in coast:
				# Next to the frontier a crossing may join a different line once
				# the unexplored side is known; the points themselves are fixed.
				var near_frontier := false
				for angle in range(8):
					near_frontier = near_frontier or not small_set.has(Provinces.at_point(seed_value, point + Vector2.from_angle(angle * PI / 4.0) * 1.5))
				if near_frontier:
					continue
				total += 1
				if not grown_points.has(Vector2i(roundi(point.x * 10000.0), roundi(point.y * 10000.0))):
					missing += 1
		if total == 0 or missing > 0:
			errors.append("seed %d: %d of %d coast points moved when the world grew" % [seed_value, missing, total])
		# Elevation is pure and sensible.
		if not is_equal_approx(field.raw_elevation(start + Vector2(3.0, 4.0)), WorldField.new(seed_value).raw_elevation(start + Vector2(3.0, 4.0))):
			errors.append("seed %d: elevation is not a pure function" % seed_value)
		var highest := 0.0
		for grid in large:
			var site: Vector2 = Provinces.site(seed_value, grid)
			highest = maxf(highest, field.raw_elevation(site))
		print("seed %d: start %s, coast %.1f km away, %d land loops, %d holes, %d coast lines; highest province site %.0f m" % [seed_value, start, nearest, first.land.size(), first.holes.size(), first.coasts.size(), highest])
	print("Tracing: %.0f ms for 7 provinces, %.0f ms for 19 (average)" % [small_ms / SEEDS.size(), large_ms / SEEDS.size()])
	if small_ms / SEEDS.size() > 1500.0:
		errors.append("Tracing 7 provinces takes %.0f ms" % (small_ms / SEEDS.size()))
	if errors.is_empty():
		print("Province world fields passed.")
	else:
		push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)
