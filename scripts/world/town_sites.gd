extends RefCounted
## Town sites: how attractive a point is to found a town (flat land, a
## sheltered harbour, a river, a valley or farmland) and whether a town's
## founding core fits there.


## Radius of a town core with this many founding districts.
static func core_radius(count: int) -> float:
	return 5.5 if count>=10 else (4.2 if count>=5 else (3.2 if count>=2 else 2.2))


static func harbor_score(coast: PackedVector2Array, index: int, inward: Vector2) -> float:
	if index<4 or index+4>=coast.size(): return 0.0
	var chord: Vector2=coast[index+4]-coast[index-4]
	var depth: float=(coast[index]-(coast[index+4]+coast[index-4])*.5).dot(inward)
	return clampf(depth/maxf(1,chord.length())*4,0,1)


static func score(region, point: Vector2, key: String, harbor: float) -> Dictionary:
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


static func core_fits(region, site: Dictionary, radius: float) -> bool:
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
