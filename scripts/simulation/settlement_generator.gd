extends RefCounted

const Geography = preload("res://scripts/simulation/state_geography.gd")
const Planner = preload("res://scripts/simulation/terrain_route_planner.gd")
const Boundaries = preload("res://scripts/simulation/settlement_boundaries.gd")
const Urban = preload("res://scripts/simulation/urban_street_graph.gd")
const VERSION = 4
const SAMPLE_KM = 8.0
const MAX_ROUTE_SEARCHES = 64


static func generate(region, progress=null) -> void:
	var started := Time.get_ticks_msec()
	if progress!=null: progress.report("Mapping settlement opportunities",region)
	var candidates := opportunities(region)
	if candidates.size()<region.cities.size():
		region.generation_errors.append("Not enough suitable settlement sites on this terrain.")
		return
	_prepare_catchments(region,candidates)
	var selected: Array[Dictionary] = []
	var primary: Array[int] = []
	var hubs: Array[int] = []
	var first := _choose(region,candidates,0,"Founding center")
	if first.is_empty(): region.generation_errors.append("No buildable founding center."); return
	selected.append(first)
	_reserve(candidates,first,0)
	primary.append(0)
	var second := _choose(region,candidates,1,"Founding center")
	var two: bool = _has_second_center(first,second)
	if two:
		selected.append(second)
		_reserve(candidates,second,1)
		primary.append(1)
	# Four economic centers give even a one-metropolis state regional routes.
	while selected.size()<mini(4,region.cities.size()):
		var next := _choose(region,candidates,selected.size(),"Founding center")
		if next.is_empty(): region.generation_errors.append("No suitable regional center."); return
		selected.append(next)
		_reserve(candidates,next,selected.size()-1)
	for i in range(selected.size()): hubs.append(i)
	if progress!=null: progress.report("Tracing historical trade routes",region)
	var guides := _trade_routes(region,selected)
	if guides.is_empty(): region.generation_errors.append("Founding centers have no feasible trade route."); return
	for site in candidates:
		var distance:=INF
		for guide in guides:
			var points: PackedVector2Array=guide.points
			for i in range(1,points.size()): distance=minf(distance,site.point.distance_to(Geometry2D.get_closest_point_to_segment(site.point,points[i-1],points[i])))
		site["route_distance"]=distance
	if progress!=null: progress.report("Growing settlement clusters",region)
	var inhabited: int = mini(20,region.cities.size())
	while selected.size()<inhabited:
		var pattern: String = _placement_pattern(selected.size())
		var regional_slots:=0
		for rank in range(selected.size(),inhabited):
			if _placement_pattern(rank)=="Regional town": regional_slots+=1
		# Exceptionally concentrated founding sites can need one more outpost
		# than the normal mix. Coverage takes precedence over another satellite.
		if _unserved_catchments(region,selected).size()>regional_slots: pattern="Regional town"
		var site := _choose(region,candidates,selected.size(),pattern,selected,primary)
		if site.is_empty(): region.generation_errors.append("Cannot place a connected settlement cluster."); return
		site["settlement_pattern"]=pattern
		selected.append(site)
		_reserve(candidates,site,selected.size()-1)
	if not _unserved_catchments(region,selected).is_empty():
		region.generation_errors.append("Cannot populate every suitable landscape catchment.")
		return
	# More administrative detail adds potential sites, not more initial people.
	var anchors:=_dormant_anchors(selected,primary)
	while selected.size()<region.cities.size():
		var site := _choose_dormant(region,candidates,selected.size(),anchors)
		if site.is_empty(): region.generation_errors.append("Cannot place distinct municipal sites."); return
		selected.append(site)
		_reserve(candidates,site,selected.size()-1)
	region.primary_center_ids=primary
	region.regional_center_ids=hubs
	region.historical_routes=guides
	region.starting_city_ids.clear()
	var counts: Array = starting_counts(two)
	for id in range(region.cities.size()):
		var city: Dictionary = region.cities[id]
		var site: Dictionary = selected[id]
		var count: int = counts[id] if id<4 else (3 if id<8 else 1)
		var role: String = "Metropolis" if primary.has(id) else ("Regional center" if id<4 else ("Market town" if id<8 else ("Town" if id<inhabited else "Undeveloped")))
		city.center_km=site.point
		city.site_id=site.key
		city.settlement_role=role
		city.settlement_pattern=site.get("settlement_pattern",_placement_pattern(id)) if id<inhabited else "Undeveloped"
		city.municipal_pattern=site.get("municipal_pattern","Settlement")
		city.municipal_anchor=site.get("municipal_anchor","")
		city.founding_reason=site.reason
		city.attraction_score=site.score
		city.cluster_id=_nearest_primary(site.point,selected,primary)
		city.initial_neighborhood_count=count if id<inhabited else 0
		city.core_clearance_km=site.core_radius if id<inhabited else .1
		city.density=2 if primary.has(id) else (1 if id<4 else 0)
		city.urban_policy.density=city.density
		if id<inhabited: region.starting_city_ids.append(id)
	region.settlement_plan.merge({"version":VERSION,"primary_count":primary.size(),"inhabited":inhabited,"opportunities":candidates.size()})
	if progress!=null: progress.report("Drawing settlement territories",region)
	if not Boundaries.generate(region): return
	region.settlement_plan["elapsed_ms"]=Time.get_ticks_msec()-started
	print("Settlement history: %d main cities, %d inhabited sites, %d guides in %d ms" % [primary.size(),inhabited,guides.size(),Time.get_ticks_msec()-started])


static func _has_second_center(first: Dictionary, second: Dictionary) -> bool:
	return not second.is_empty() and second.score>=first.score*.75 and first.point.distance_to(second.point)>=80


static func starting_counts(two: bool) -> Array[int]:
	var counts: Array[int]=[]
	counts.assign([48,36,12,8] if two else [48,18,12,8])
	for i in range(4): counts.append(3)
	for i in range(12): counts.append(1)
	return counts


static func _radius(count: int) -> float:
	return 5.5 if count>=10 else (4.2 if count>=5 else (3.2 if count>=2 else 2.2))


static func opportunities(region) -> Array[Dictionary]:
	var candidates: Array[Dictionary] = []
	var terrain = region.terrain
	var land = region.jurisdictions[0]
	var coast:=PackedVector2Array()
	for point in terrain.coastline:
		if coast.is_empty() or coast[-1].distance_to(point)>=3.0: coast.append(point)
	# Explicit shore samples keep narrow bays from disappearing between grid cells.
	for i in range(4,coast.size()-4,3):
		var shore: Vector2=coast[i]
		var tangent: Vector2=(coast[i+2]-coast[i-2]).normalized()
		var inward: Vector2=tangent.orthogonal()
		if not land.contains_point(shore+inward*3): inward=-inward
		var shelter: float=harbor_score(coast,i,inward)
		for distance in [7.0,11.0,17.0]:
			var point: Vector2=shore+inward*distance
			var site:=_site(region,point,"shore:%d:%d" % [i,int(distance)],shelter)
			if not site.is_empty(): candidates.append(site)
	var bounds: Rect2=land.bounds_km
	for y in range(floori(bounds.position.y/SAMPLE_KM),ceili(bounds.end.y/SAMPLE_KM)):
		for x in range(floori(bounds.position.x/SAMPLE_KM),ceili(bounds.end.x/SAMPLE_KM)):
			var jitter:=Vector2(Geography._cell_random(region.generation_seed,x,y,11)-.5,Geography._cell_random(region.generation_seed,x,y,12)-.5)*3
			var site:=_site(region,Vector2(x+.5,y+.5)*SAMPLE_KM+jitter,"land:%d:%d" % [x,y],0)
			if not site.is_empty(): candidates.append(site)
	candidates.sort_custom(func(a:Dictionary,b:Dictionary): return a.score>b.score if not is_equal_approx(a.score,b.score) else a.key<b.key)
	return candidates


static func harbor_score(coast: PackedVector2Array, index: int, inward: Vector2) -> float:
	if index<4 or index+4>=coast.size(): return 0.0
	var chord: Vector2=coast[index+4]-coast[index-4]
	var depth: float=(coast[index]-(coast[index+4]+coast[index-4])*.5).dot(inward)
	return clampf(depth/maxf(1,chord.length())*4,0,1)


static func _site(region, point: Vector2, key: String, harbor: float) -> Dictionary:
	var terrain=region.terrain
	var land=region.jurisdictions[0]
	if not land.contains_point(point) or terrain.water_at(point): return {}
	var slope: float=terrain.slope_at(point)
	var height: float=terrain.elevation_at(point)
	if slope>.12 or height>950: return {}
	var flat: float=clampf(1-slope/.12,0,1)
	var valley:=0.0
	for direction in [Vector2.RIGHT,Vector2.DOWN]:
		var cross_height: float=(terrain.elevation_at(point+direction*12)+terrain.elevation_at(point-direction*12))*.5
		valley=maxf(valley,clampf((cross_height-height)/350,0,1))
	var river_distance:=INF
	var nearby: Dictionary={}
	var cell:=Vector2i(floori(point.x/2),floori(point.y/2))
	for dy in range(-3,4):
		for dx in range(-3,4):
			for address in terrain.river_segment_cells.get(cell+Vector2i(dx,dy),[]): nearby[address]=true
	for address in nearby:
		var line: PackedVector2Array=terrain.rivers[address.x].points
		river_distance=minf(river_distance,point.distance_to(Geometry2D.get_closest_point_to_segment(point,line[address.y-1],line[address.y])))
	var water: float=exp(-river_distance/4)
	var farm: float=flat*(1-smoothstep(200,650,height))
	var reason: String="Natural harbor" if harbor>.15 else ("River crossing" if water>.25 else ("Valley junction" if valley>.25 else "Agricultural lowland"))
	var score: float=.40*flat+.32*harbor+.16*water+.12*maxf(farm,valley)
	return {"point":point,"key":key,"score":score,"reason":reason,"slope":slope,"height":height}


static func _fits(region, site: Dictionary, radius: float) -> bool:
	var cache: Dictionary=site.get("core_fits",{})
	if cache.has(radius): return cache[radius]
	var fits: bool=site.height<=650 and site.slope<=.07
	# Protect the entire starting core, while allowing a river or coast nearby.
	if fits:
		for i in range(16):
			var point: Vector2=site.point+Vector2.from_angle(i*TAU/16)*radius
			if not region.jurisdictions[0].contains_point(point) or region.terrain.water_at(point) or region.terrain.slope_at(point)>.17:
				fits=false
				break
	cache[radius]=fits
	site["core_fits"]=cache
	return fits


static func _prepare_catchments(region, candidates: Array[Dictionary]) -> void:
	var bounds: Rect2=region.jurisdictions[0].bounds_km
	var divisions:=Vector2i(4,3) if bounds.size.x>=bounds.size.y else Vector2i(3,4)
	var cells: Dictionary={}
	for site in candidates:
		var normalized: Vector2=(site.point-bounds.position)/bounds.size
		var cell:=Vector2i(clampi(int(normalized.x*divisions.x),0,divisions.x-1),clampi(int(normalized.y*divisions.y),0,divisions.y-1))
		site["catchment"]=cell
		if not cells.has(cell): cells[cell]={"grid":cell,"viable_sites":0,"center":Vector2.ZERO,"samples":0}
		var patch: Dictionary=cells[cell]
		# Land-grid samples represent area; extra harbor samples must not make
		# a tiny cove count as an entire habitable catchment.
		if not String(site.key).begins_with("land:") or site.height>650 or site.slope>.07: continue
		patch.center+=site.point
		patch.samples+=1
		if patch.viable_sites<8 and _fits(region,site,_radius(1)): patch.viable_sites+=1
	var viable: Array[Dictionary]=[]
	for patch in cells.values():
		if patch.viable_sites<8: continue
		patch.center/=float(patch.samples)
		viable.append(patch)
	region.settlement_plan["catchment_divisions"]=divisions
	region.settlement_plan["catchments"]=viable


static func _placement_pattern(rank: int) -> String:
	if rank<4: return "Founding center"
	if rank in [4,5,8,9]: return "Satellite"
	if rank in [10,11]: return "Route town"
	return "Regional town"


static func _unserved_catchments(region, selected: Array[Dictionary]) -> Dictionary:
	var unserved: Dictionary={}
	for patch in region.settlement_plan.catchments: unserved[patch.grid]=true
	for site in selected: unserved.erase(site.catchment)
	return unserved


static func _choose(region, candidates: Array[Dictionary], rank: int, pattern: String, selected: Array[Dictionary]=[], primary: Array[int]=[]) -> Dictionary:
	var best: Dictionary={}
	var score := -INF
	var best_priority: int=-1
	var counts:=starting_counts(true)
	var count: int=counts[rank]
	var radius: float=Urban.starting_radius(region,rank,count)
	var bounds: Rect2=region.jurisdictions[0].bounds_km
	var catchment_km: float=clampf(minf(bounds.size.x,bounds.size.y)*.28,60,120)
	var unserved: Dictionary={}
	var patch_centers: Dictionary={}
	if pattern=="Regional town":
		unserved=_unserved_catchments(region,selected)
		for patch in region.settlement_plan.catchments:
			patch_centers[patch.grid]=patch.center
	for site in candidates:
		var nearest: float=site.get("nearest",INF)
		if nearest<4 or float(site.get("clearance",INF))<radius+2: continue
		if rank<4 and rank>0 and nearest<80: continue
		var cluster_distance:=INF
		for id in primary: cluster_distance=minf(cluster_distance,site.point.distance_to(selected[id].point))
		if pattern=="Satellite" and (cluster_distance<10 or cluster_distance>40): continue
		var route_distance: float=site.get("route_distance",INF)
		var value: float=site.score
		var priority: int=int(unserved.has(site.catchment)) if pattern=="Regional town" else 0
		if priority<best_priority: continue
		if rank>1 and rank<4: value*=.5+.5*(1-exp(-nearest/100))
		elif pattern=="Regional town":
			# An unserved habitable catchment takes precedence over every
			# already occupied one. Within it, favor natural settlement sites
			# serving the interior instead of repeatedly selecting remote corners.
			value*=.20+.80*(1-exp(-nearest/catchment_km))
			value*=.35+.65*(1-exp(-route_distance/(catchment_km*.5)))
			if patch_centers.has(site.catchment):
				value*=.35+.65*exp(-site.point.distance_to(patch_centers[site.catchment])/catchment_km)
		elif rank>=4: value*=.35+.65*exp(-route_distance/12)
		if priority==best_priority and value<=score: continue
		if not _fits(region,site,radius): continue
		score=value
		best_priority=priority
		best=site
	if not best.is_empty(): best["core_radius"]=radius
	return best


static func _reserve(candidates: Array[Dictionary], selected: Dictionary, rank: int) -> void:
	var radius: float=selected.get("core_radius",.1) if rank<20 else .1
	for site in candidates:
		var distance: float=site.point.distance_to(selected.point)
		site["nearest"]=minf(float(site.get("nearest",INF)),distance)
		site["clearance"]=minf(float(site.get("clearance",INF)),distance-radius)


static func _dormant_anchors(selected: Array[Dictionary], primary: Array[int]) -> Array[Dictionary]:
	var anchors: Array[Dictionary]=[]
	for i in range(mini(8,selected.size())): anchors.append(selected[i])
	# Dormant clusters also belong to outlying harbors, crossings and towns.
	var regional: Array[Dictionary]=selected.slice(mini(8,selected.size()))
	regional.sort_custom(func(a:Dictionary,b:Dictionary): return a.score>b.score)
	anchors.append_array(regional.slice(0,mini(4,regional.size())))
	for _repeat in range(2):
		for id in primary: anchors.append(selected[id])
	for i in range(primary.size(),mini(4,selected.size())): anchors.append(selected[i])
	return anchors


static func _choose_dormant(region, candidates: Array[Dictionary], rank: int, anchors: Array[Dictionary]) -> Dictionary:
	var average_spacing: float=sqrt(Geography.polygon_area(region.jurisdictions[0].polygon_km)/region.cities.size())
	var minimum_spacing: float=clampf(average_spacing*.4,4,35)
	var cluster_radius: float=clampf(average_spacing*1.5,28,55)
	var cluster: bool=(rank-20)%5==4 and not anchors.is_empty()
	var anchor: Dictionary=anchors[((rank-20)/5)%anchors.size()] if cluster else {}
	var best: Dictionary={}
	var best_score: float=-INF
	for site in candidates:
		var nearest: float=site.get("nearest",INF)
		if nearest<minimum_spacing or float(site.get("clearance",INF))<2.1: continue
		if site.height>650 or site.slope>.07: continue
		var value: float=nearest*nearest*(.75+.25*site.score)
		if cluster:
			var distance: float=site.point.distance_to(anchor.point)
			if distance>cluster_radius: continue
			value=site.score*exp(-distance/cluster_radius)
		if value<=best_score or not _fits(region,site,3.0): continue
		best=site
		best_score=value
	if best.is_empty() and cluster:
		return _choose_dormant(region,candidates,rank,[])
	if not best.is_empty():
		best["municipal_pattern"]="Hub cluster" if cluster else "Regional coverage"
		best["municipal_anchor"]=anchor.key if cluster else ""
	return best

static func _trade_routes(region, sites: Array[Dictionary]) -> Array[Dictionary]:
	var planner=Planner.new(region,8.0)
	var candidates: Array[Dictionary]=[]
	var searches:=0
	for a in range(sites.size()):
		for b in range(a+1,sites.size()):
			if searches>=MAX_ROUTE_SEARCHES: break
			searches+=1
			var trace: Dictionary=planner.plan_corridor(sites[a].point,sites[b].point)
			if not trace.is_empty(): candidates.append({"from_city":a,"to_city":b,"points":trace.points,"cost":trace.cost})
	candidates.sort_custom(func(a:Dictionary,b:Dictionary): return a.cost<b.cost)
	var parents: Array[int]=[]
	for i in range(sites.size()): parents.append(i)
	var routes: Array[Dictionary]=[]
	var loops: Array[Dictionary]=[]
	for candidate in candidates:
		var a: int=candidate.from_city
		var b: int=candidate.to_city
		while parents[a]!=a: a=parents[a]
		while parents[b]!=b: b=parents[b]
		if a==b: loops.append(candidate); continue
		parents[a]=b
		routes.append(candidate)
	region.settlement_plan["route_searches"]=searches
	if routes.size()!=sites.size()-1:
		return []
	# One alternate route gives the old network redundancy without turning
	# every pair of centers into another overlapping regional road.
	if not loops.is_empty(): routes.append(loops[0])
	return routes


static func _nearest_primary(point: Vector2, sites: Array[Dictionary], primary: Array[int]) -> int:
	var chosen: int=primary[0]
	for id in primary:
		if point.distance_squared_to(sites[id].point)<point.distance_squared_to(sites[chosen].point): chosen=id
	return chosen
