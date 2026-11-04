extends SceneTree
const Shape=preload("res://scripts/simulation/mainland_shape.gd")
const Shore=preload("res://scripts/simulation/shore_query.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
func _initialize() -> void:
	# A narrow inlet can lie between any two point samples on a long chord.
	var inlet:=PackedVector2Array([Vector2(0,0),Vector2(40,0),Vector2(40,40),Vector2(20.01,40),Vector2(20.01,5),Vector2(20,5),Vector2(20,40),Vector2(0,40)])
	var inlet_query=preload("res://scripts/simulation/land_query.gd").new(inlet)
	for pair in [[Vector2(1,20),Vector2(39,20),false],[Vector2(1,2),Vector2(39,2),true],[Vector2(0,0),Vector2(40,0),true],[Vector2(8,2),Vector2(8,39),true],[Vector2(1,1),Vector2(39,39),false]]:
		if inlet_query.segment_on_land(pair[0],pair[1])!=pair[2] or inlet_query.segment_on_land(pair[1],pair[0])!=pair[2]:
			push_error("Indexed chord missed inlet or boundary"); quit(1); return
	for seed_value in range(30):
		var shape:=Shape.generate(seed_value)
		var polygon:PackedVector2Array=shape.polygon
		if polygon!=Shape.generate(seed_value).polygon or absf(Geography.polygon_area(polygon)-400000)>2.0 or polygon.size()>4096 or Geometry2D.triangulate_polygon(polygon).is_empty():
			push_error("Invalid mainland %d (%d vertices)"%[seed_value,polygon.size()]); quit(1); return
		var query:=Shore.new(shape.shorelines)
		var land=preload("res://scripts/simulation/land_query.gd").new(polygon)
		var bounds:=Geography._bounds(polygon)
		for sample in range(12):
			var point:=bounds.position+bounds.size*Vector2(float(sample)/11,float(posmod(sample*7,12))/11)
			var nearest:=INF
			for i in range(1,polygon.size()): nearest=minf(nearest,point.distance_squared_to(Geometry2D.get_closest_point_to_segment(point,polygon[i-1],polygon[i])))
			if absf(query.closest(point).distance_squared_to(point)-nearest)>.01:
				push_error("Nearest shore query missed a folded coastline"); quit(1); return
		var rng:=RandomNumberGenerator.new()
		rng.seed=seed_value
		for sample in range(1000):
			var point:=bounds.position+bounds.size*Vector2(rng.randf(),rng.randf())
			if land.contains(point)!=preload("res://scripts/simulation/jurisdiction_data.gd").polygon_contains_point(point,polygon):
				push_error("Land index disagrees with precise mainland containment (%d, %s)"%[seed_value,point]); quit(1); return
		for sample in range(100):
			var first:=bounds.position+bounds.size*Vector2(rng.randf(),rng.randf())
			var last:=bounds.position+bounds.size*Vector2(rng.randf(),rng.randf())
			if land.segment_on_land(first,last)!=Geography.segment_on_land(polygon,first,last):
				push_error("Indexed segment disagrees with exhaustive coast check (%d, %s to %s)"%[seed_value,first,last]); quit(1); return
	print("Mainland families, determinism, bounded outlines and folded shore queries: PASS")
	quit()
