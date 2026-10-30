extends SceneTree

const Generator=preload("res://scripts/simulation/region_generator.gd")
const Settlements=preload("res://scripts/simulation/settlement_generator.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const Urban=preload("res://scripts/simulation/urban_street_graph.gd")
const Snapshot=preload("res://scripts/simulation/region_snapshot.gd")
var errors: Array[String]=[]

func _initialize() -> void: call_deferred("_run")

func _run() -> void:
	_check(not Settlements._has_second_center({"point":Vector2.ZERO,"score":1.0},{"point":Vector2(100,0),"score":.74}),"Weak site became a second metropolis")
	_check(not Settlements._has_second_center({"point":Vector2.ZERO,"score":1.0},{"point":Vector2(20,0),"score":1.0}),"Same catchment became a second metropolis")
	_check(Settlements._has_second_center({"point":Vector2.ZERO,"score":1.0},{"point":Vector2(100,0),"score":.8}),"Distinct strong center was rejected")
	for two in [false,true]:
		var profile:=Settlements.starting_counts(two)
		var total:=0
		for value in profile: total+=value
		_check(profile.size()==20 and total==(128 if two else 110),"Invalid one/two-center profile")
	var core_sizes: Array=range(1,16)
	core_sizes.append_array([18,36,48])
	for count in core_sizes:
		var sectors: Array[Vector2i]=Urban._starter_sectors(1729,0,count)
		_check(sectors.size()==count,"Starting-sector count %d" % count)
		var reached: Array[Vector2i]=[sectors[0]]
		var cursor:=0
		while cursor<reached.size():
			for step in [Vector2i.LEFT,Vector2i.RIGHT,Vector2i.UP,Vector2i.DOWN]:
				var next: Vector2i=reached[cursor]+step
				if sectors.has(next) and not reached.has(next): reached.append(next)
			cursor+=1
		_check(reached.size()==count,"Disconnected initial sectors")
	var bay:=PackedVector2Array()
	var straight:=PackedVector2Array()
	for i in range(9):
		bay.append(Vector2(i-4,2 if i==4 else 0))
		straight.append(Vector2(i-4,0))
	_check(Settlements.harbor_score(bay,4,Vector2.DOWN)>Settlements.harbor_score(straight,4,Vector2.DOWN),"Sheltered bay did not outrank exposed coast")
	var counts: Array=[32,256,768] if OS.get_cmdline_user_args().has("--large") else [32]
	var seed_value:=1729
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
	var centers:=PackedVector2Array()
	for count in counts:
		var started:=Time.get_ticks_msec()
		var region=Generator.generate_region(seed_value) if count==32 else Generator.generate_large_region(seed_value,count)
		if not region.generation_errors.is_empty():
			push_error(str(region.generation_errors)); quit(1); return
		_check(region.starting_city_ids.size()==20,"Expected 20 inhabited settlements")
		_check(region.primary_center_ids.size() in [1,2],"Expected one or two dominant centers")
		_check(region.regional_center_ids.size()==4,"Need regional hubs even with one metropolis")
		_check_distribution(region)
		_check_municipal_distribution(region)
		var built:=0
		for city in region.cities:
			var area=region.jurisdictions[city.jurisdiction_id]
			_check(area.contains_point(city.center_km),"Municipality excludes its settlement")
			if region.starting_city_ids.has(city.id):
				_check(city.neighborhood_ids.size()==city.initial_neighborhood_count,"Missing starting neighborhoods for %s" % city.name)
				built+=city.initial_neighborhood_count
			_check(not Geometry2D.triangulate_polygon(area.polygon_km).is_empty(),"Invalid municipal polygon")
		_check(built in [110,128],"Unexpected inhabited hierarchy")
		for area in region.jurisdictions:
			if area.kind not in ["State","Region","County"]: continue
			var covered:=0.0
			for id in area.child_ids: covered+=Geography.polygon_area(region.jurisdictions[id].polygon_km)
			_check(absf(covered-Geography.polygon_area(area.polygon_km))<1.0,"Administrative coverage has gaps")
		for i in region.starting_city_ids:
			if count==32: centers.append(region.cities[i].center_km)
			else: _check(region.cities[i].center_km==centers[i],"Detail changed a founding center")
		var copy=Snapshot.copy_region(region)
		_check(copy.historical_routes==region.historical_routes and copy.primary_center_ids==region.primary_center_ids,"Snapshot lost settlement history")
		copy.settlement_plan["version"]=-1
		_check(region.settlement_plan.version==Settlements.VERSION,"Settlement snapshot is mutable across workers")
		print("Settlement geography %d seed=%d: %d districts; %d ms; roles=" % [count,seed_value,built,Time.get_ticks_msec()-started],region.primary_center_ids)
	if not errors.is_empty(): push_error("; ".join(errors))
	quit(0 if errors.is_empty() else 1)

func _check_distribution(region) -> void:
	var patterns: Dictionary={}
	var outlying:=0
	var bounds: Rect2=region.jurisdictions[0].bounds_km
	var occupied: Dictionary={}
	var distant_km: float=clampf(minf(bounds.size.x,bounds.size.y)*.14,30,60)
	for id in region.starting_city_ids:
		var city: Dictionary=region.cities[id]
		var normalized: Vector2=(city.center_km-bounds.position)/bounds.size
		var cell:=Vector2i(clampi(int(normalized.x*4),0,3),clampi(int(normalized.y*3),0,2))
		occupied[cell]=true
		patterns[city.settlement_pattern]=int(patterns.get(city.settlement_pattern,0))+1
		var nearest_primary:=INF
		for primary_id in region.primary_center_ids:
			nearest_primary=minf(nearest_primary,city.center_km.distance_to(region.cities[primary_id].center_km))
		if city.settlement_pattern=="Satellite":
			_check(nearest_primary>=10 and nearest_primary<=40,"Satellite lost its metropolitan cluster")
		var route_distance:=INF
		for route in region.historical_routes:
			var points: PackedVector2Array=route.points
			for i in range(1,points.size()):
				route_distance=minf(route_distance,city.center_km.distance_to(Geometry2D.get_closest_point_to_segment(city.center_km,points[i-1],points[i])))
		if city.settlement_pattern=="Regional town" and route_distance>distant_km: outlying+=1
	_check(patterns.get("Satellite",0)<=4 and patterns.get("Route town",0)<=2 and patterns.get("Regional town",0)>=10,"Unbalanced settlement distribution")
	_check(region.cities[6].settlement_pattern=="Regional town" and region.cities[7].settlement_pattern=="Regional town","Larger market towns still all cluster around the main cities")
	_check(outlying>=6,"Most independent towns still hug the trunk routes")
	var missing: Array=[]
	for patch in region.settlement_plan.catchments:
		if not occupied.has(patch.grid): missing.append(patch.grid)
	_check(missing.is_empty(),"Habitable parts of the state have no settlement: %s" % str(missing))
	print("Settlement distribution: ",patterns,"; ",outlying," independent towns beyond ",snappedf(distant_km,.1)," km from trade routes")
	print("Spatial coverage: ",occupied.keys(),"; habitable catchments=",region.settlement_plan.catchments.size(),"; empty=",missing)

func _check(ok: bool, message: String) -> void:
	if not ok: errors.append(message)

func _check_municipal_distribution(region) -> void:
	var sizes: Array[float]=[]
	var covered: Dictionary={}
	var cluster_anchors: Dictionary={}
	var bounds: Rect2=region.jurisdictions[0].bounds_km
	var state_area: float=Geography.polygon_area(region.jurisdictions[0].polygon_km)
	for city in region.cities:
		var normalized: Vector2=(city.center_km-bounds.position)/bounds.size
		var cell:=Vector2i(clampi(int(normalized.x*4),0,3),clampi(int(normalized.y*3),0,2))
		covered[cell]=int(covered.get(cell,0))+1
		sizes.append(Geography.polygon_area(region.jurisdictions[city.jurisdiction_id].polygon_km))
		if city.municipal_pattern=="Hub cluster": cluster_anchors[city.municipal_anchor]=true
	sizes.sort()
	var mean: float=state_area/region.cities.size()
	print("Municipal distribution: ",covered,"; area/mean p95=",snappedf(sizes[floori((sizes.size()-1)*.95)]/mean,.01)," max=",snappedf(sizes[-1]/mean,.01),"; cluster anchors=",cluster_anchors.size())
	_check(sizes[-1]<=mean*6,"A municipality absorbed a massive share of the state")
	_check(sizes[floori((sizes.size()-1)*.95)]<=mean*2.8,"Outer municipal territories are oversized")
	if region.cities.size()>=256:
		_check(cluster_anchors.size()>=4,"Dormant-city clusters only surround one or two hubs")
		for patch in region.settlement_plan.catchments:
			var corner: Vector2=bounds.position+Vector2(patch.grid)*bounds.size/Vector2(4,3)
			var cell_bounds:=Rect2(corner,bounds.size/Vector2(4,3))
			var land:=0.0
			for piece in Geometry2D.intersect_polygons(region.jurisdictions[0].polygon_km,Geography._rectangle(cell_bounds)): land+=Geography.polygon_area(piece)
			var expected: float=region.cities.size()*land/state_area
			_check(int(covered.get(patch.grid,0))>=maxi(2,floori(expected*.35)),"Potential cities neglect a habitable part of the state")
