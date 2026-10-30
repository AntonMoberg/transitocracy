extends SceneTree
const Setup=preload("res://scripts/simulation/region_setup.gd")
const Graph=preload("res://scripts/simulation/road_graph.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
var errors: Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	var count:=32
	var seed_value:=42
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("cities="): count=int(argument.trim_prefix("cities="))
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
	var started:=Time.get_ticks_msec()
	var result: Dictionary=Setup.build(seed_value,count,.1)
	var region=result.region
	errors.append_array(result.errors)
	if not errors.is_empty(): push_error(str(errors)); quit(1); return
	var sizes: Dictionary={}
	var primary_population:=0
	var largest_other:=0
	var least_primary:=2147483647
	var actual:=0
	var highway_distances: Dictionary={}
	var outlying:=0
	var distant_km: float=clampf(minf(region.jurisdictions[0].bounds_km.size.x,region.jurisdictions[0].bounds_km.size.y)*.10,30,50)
	var roots: Array[int]=[region.city_hub_node_ids[region.primary_center_ids[0]]]
	var connected:=Graph._nodes_connected_to(region,roots)
	for city_id in region.starting_city_ids:
		var city: Dictionary=region.cities[city_id]
		var highway_distance:=INF
		for road in region.road_links:
			if road.road_class!="Highway": continue
			for i in range(1,road.points.size()):
				highway_distance=minf(highway_distance,city.center_km.distance_to(Geometry2D.get_closest_point_to_segment(city.center_km,road.points[i-1],road.points[i])))
		highway_distances[city_id]=snappedf(highway_distance,.1)
		if city.settlement_pattern=="Regional town" and highway_distance>distant_km: outlying+=1
		var built:=0
		var population:=0
		var built_area:=0.0
		for id in city.neighborhood_ids:
			var neighborhood=region.neighborhoods[id]
			if neighborhood.initially_developed:
				built+=1
				_check(neighborhood.street_layout!=null,"Initial neighborhood has no streets")
				_check(not neighborhood.buildings.is_empty(),"Initial neighborhood has no buildings")
				built_area+=Geography.polygon_area(neighborhood.street_layout.polygon)
				var district_connected:=false
				for node in neighborhood.access_node_ids:
					if connected[node]!=0: district_connected=true
				_check(district_connected,"Initial neighborhood cannot reach the regional network")
			population+=neighborhood.population
		actual+=built
		_check(built==city.initial_neighborhood_count,"City core was truncated")
		_check(connected[region.city_hub_node_ids[city_id]]!=0,"Inhabited town is disconnected")
		_check(region.city_highway_access_node_ids[city_id]>=0,"Town cannot reach shared highway access")
		sizes[city_id]=[city.settlement_role,built,population,snappedf(built_area,.1)]
		if region.primary_center_ids.has(city_id): _check(built_area>=built*.9,"Main city built-up footprint is too small")
		if region.primary_center_ids.has(city_id): primary_population+=population; least_primary=mini(least_primary,population)
		else: largest_other=maxi(largest_other,population)
	_check(least_primary>largest_other,"Dominant cities do not dominate actual population")
	_check(actual in [110,128],"Unexpected city hierarchy")
	_check(outlying>=6,"Too few towns outside the finished highway corridor")
	_check(region.get_region_totals().population>100000,"Legacy population cap still applies")
	_check(region.historical_routes.any(func(route):return route.get("installed",false)),"Historical routes never became physical roads")
	for n in region.neighborhoods:
		if n.street_layout==null: _check(n.housing_capacity==0 and n.job_capacity==0,"Dormant municipal land inflated completed capacity")
	print("Settlement world: cities=%d seed=%d districts=%d totals=%s time_ms=%d roles=%s" % [count,seed_value,actual,str(region.get_region_totals()),Time.get_ticks_msec()-started,str(sizes)])
	print("Actual highway distance by city: ",highway_distances)
	if OS.get_cmdline_user_args().has("--overview"): await _capture_overview(region,seed_value)
	if not errors.is_empty(): push_error(str(errors))
	quit(0 if errors.is_empty() else 1)

func _capture_overview(region, seed_value: int) -> void:
	if DisplayServer.get_name()=="headless":
		_check(false,"Settlement overview requires a graphical renderer")
		return
	root.size=Vector2i(1920,1080)
	var map=preload("res://scripts/ui/region_map.gd").new()
	root.add_child(map)
	map.size=Vector2(1920,1080)
	map.set_region(region)
	var deadline:=Time.get_ticks_msec()+30000
	while not map.chunk_renderer.is_settled() and Time.get_ticks_msec()<deadline:
		await process_frame
		await create_timer(.005).timeout
	_check(map.chunk_renderer.is_settled(),"Settlement overview did not finish rendering")
	map._ensure_jurisdiction_labels()
	var visible:=0
	for id in region.starting_city_ids:
		var city: Dictionary=region.cities[id]
		if city.settlement_pattern=="Regional town" and map.jurisdiction_label_rects.has(city.jurisdiction_id): visible+=1
	_check(visible>=8,"Outlying towns are missing from the overview labels")
	await process_frame
	await RenderingServer.frame_post_draw
	var path: String="user://settlement_overview_%d.png" % seed_value
	_check(root.get_texture().get_image().save_png(path)==OK,"Could not save settlement overview")
	print("Settlement overview: ",path,"; visible independent towns=",visible)

func _check(ok: bool, message: String) -> void:
	if not ok: errors.append(message)
