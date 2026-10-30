extends RefCounted

const Geography = preload("res://scripts/simulation/state_geography.gd")

# A connected binary land partition can be cut at different depths to form
# municipalities, counties and regions. Administrative quotas never place cities.
static func generate(region) -> bool:
	_territory_weights(region)
	var ids: Array[int] = []
	for city in region.cities: ids.append(int(city.id))
	var tree := _divide(region,region.jurisdictions[0].polygon_km,ids)
	if tree.is_empty(): return false
	var regions: Array[Dictionary] = [tree]
	_expand(regions,region.region_ids.size(),region.generation_seed,true)
	var quotas: Array[int]=[]
	var assigned:=0
	for i in range(regions.size()):
		var requested: int=region.jurisdictions[region.region_ids[i]].child_ids.size()
		var quota: int=mini(requested,regions[i].ids.size())
		quotas.append(quota)
		assigned+=quota
	while assigned<region.county_ids.size():
		var chosen: int=-1
		var capacity: int=-1
		for i in range(regions.size()):
			var available: int=regions[i].ids.size()-quotas[i]
			if available>capacity: capacity=available; chosen=i
		if capacity<=0: break
		quotas[chosen]+=1
		assigned+=1
	# Keep the seeded uneven county quotas, rather than deriving identical
	# county counts from an otherwise balanced municipal partition tree.
	if quotas.size()>1 and quotas.all(func(value):return value==quotas[0]) and quotas[0]>1:
		for i in range(1,quotas.size()):
			if quotas[i]<regions[i].ids.size():
				quotas[0]-=1
				quotas[i]+=1
				break
	var counties: Array[Dictionary]=[]
	for i in range(regions.size()):
		var local: Array[Dictionary]=[regions[i]]
		_expand(local,quotas[i],region.generation_seed+i)
		counties.append_array(local)
	if regions.size()!=region.region_ids.size() or counties.size()!=region.county_ids.size():
		region.generation_errors.append("Settlement territories cannot satisfy administrative detail.")
		return false
	for area in region.jurisdictions:
		if area.kind in ["State","Region","County"]: area.neighborhood_ids.clear()
		if area.kind in ["Region","County"]: area.child_ids.clear()
	for index in range(regions.size()):
		var node: Dictionary = regions[index]
		var area = region.jurisdictions[region.region_ids[index]]
		area.polygon_km = node.polygon
		Geography.update_bounds(area)
		for county_node in counties:
			if not node.ids.has(county_node.ids[0]): continue
			var county_index: int = counties.find(county_node)
			var county = region.jurisdictions[region.county_ids[county_index]]
			county.parent_id = area.id
			county.polygon_km = county_node.polygon
			Geography.update_bounds(county)
			area.child_ids.append(county.id)
			for city_id in county_node.ids:
				var city: Dictionary = region.cities[city_id]
				var municipality = region.jurisdictions[city.jurisdiction_id]
				municipality.parent_id = county.id
				county.child_ids.append(municipality.id)
				city.county_id = county_index
				city.region_id = index
				for neighborhood_id in city.neighborhood_ids:
					var neighborhood = region.neighborhoods[neighborhood_id]
					neighborhood.county_id = county_index
					neighborhood.region_id = index
					county.neighborhood_ids.append(neighborhood_id)
					area.neighborhood_ids.append(neighborhood_id)
					region.jurisdictions[0].neighborhood_ids.append(neighborhood_id)
	return true


static func _territory_weights(region) -> void:
	var state=region.jurisdictions[0]
	var mean: float=Geography.polygon_area(state.polygon_km)/region.cities.size()
	for city in region.cities: city["territory_weight"]=maxf(mean*.05,pow(float(city.get("core_clearance_km",.1)),2)*3)
	# Estimate geographic catchments from land area, including mountains.
	# Dense city clusters should not get half the state just for containing
	# half the municipal records in a recursive partition.
	var step:=16.0
	for y in range(floori(state.bounds_km.position.y/step),ceili(state.bounds_km.end.y/step)):
		for x in range(floori(state.bounds_km.position.x/step),ceili(state.bounds_km.end.x/step)):
			var point:=Vector2(x+.5,y+.5)*step
			if not state.contains_point(point): continue
			var nearest:=INF
			var chosen: Dictionary={}
			for city in region.cities:
				var distance: float=point.distance_squared_to(city.center_km)
				if distance<nearest: nearest=distance; chosen=city
			chosen.territory_weight+=step*step


static func _expand(frontier: Array[Dictionary], target: int, seed_value: int, varied: bool=false) -> void:
	while frontier.size()<target:
		var chosen := -1
		var score := -INF
		for i in range(frontier.size()):
			if not frontier[i].has("children"): continue
			if varied and frontier.size()==target-1 and target>=4 and _uniform_split(frontier,i): continue
			var preference: float=.65+1.1*float(posmod(hash([seed_value,frontier[i].ids[0],frontier[i].ids.size()]),1024))/1023.0
			var value: float = sqrt(Geography.polygon_area(frontier[i].polygon))*sqrt(float(frontier[i].ids.size()))*preference
			if value>score: chosen=i; score=value
		# Exact small quotas can leave only a uniform split available.
		if chosen<0:
			for i in range(frontier.size()):
				if frontier[i].has("children"): chosen=i; break
		if chosen<0: return
		var children: Array = frontier[chosen].children
		frontier.remove_at(chosen)
		frontier.insert(chosen,children[1])
		frontier.insert(chosen,children[0])


static func _uniform_split(frontier: Array[Dictionary], index: int) -> bool:
	var sizes: Dictionary={}
	for i in range(frontier.size()):
		if i==index:
			for child in frontier[i].children: sizes[child.ids.size()]=true
		else: sizes[frontier[i].ids.size()]=true
	return sizes.size()==1


static func _divide(region, polygon: PackedVector2Array, ids: Array[int]) -> Dictionary:
	if ids.size()==1:
		var area = region.jurisdictions[region.cities[ids[0]].jurisdiction_id]
		area.polygon_km = polygon
		Geography.update_bounds(area)
		return {"polygon":polygon,"ids":ids}
	var best := {}
	var score := INF
	var total_weight:=0.0
	for id in ids: total_weight+=float(region.cities[id].territory_weight)
	var bounds := Geography._bounds(polygon)
	var reach: float = bounds.size.length()*2+10
	# Try balanced cuts first; concave coastlines occasionally need an uneven
	# split to keep both pieces connected. Never discard detached land pieces.
	for fraction in [.5,.35,.65,.2,.8,.1,.9]:
		var split_index: int = clampi(roundi(ids.size()*fraction),1,ids.size()-1)
		for direction in range(12):
			var axis := Vector2.from_angle(direction*PI/12.0)
			var ordered: Array[int] = ids.duplicate()
			ordered.sort_custom(func(a:int,b:int):
				var x: float = region.cities[a].center_km.dot(axis)
				var y: float = region.cities[b].center_km.dot(axis)
				return x<y if not is_equal_approx(x,y) else a<b)
			var low := -INF
			var high := INF
			for i in range(ordered.size()):
				var city: Dictionary = region.cities[ordered[i]]
				var projection: float = city.center_km.dot(axis)
				var radius: float = city.get("core_clearance_km",.1)
				if i<split_index: low=maxf(low,projection+radius)
				else: high=minf(high,projection-radius)
			if high-low<.005: continue
			var anchor: Vector2 = axis*((low+high)*.5)+axis.orthogonal()*bounds.get_center().dot(axis.orthogonal())
			var normal := axis.orthogonal()
			var mask := PackedVector2Array([anchor-normal*reach,anchor+normal*reach,anchor+normal*reach-axis*reach*2,anchor-normal*reach-axis*reach*2])
			var first: Array[PackedVector2Array] = Geometry2D.intersect_polygons(polygon,mask)
			var second: Array[PackedVector2Array] = Geometry2D.clip_polygons(polygon,mask)
			if first.size()!=1 or second.size()!=1: continue
			var left: Array[int] = ordered.slice(0,split_index)
			var right: Array[int] = ordered.slice(split_index)
			var left_weight:=0.0
			for id in left: left_weight+=float(region.cities[id].territory_weight)
			var target: float=left_weight/total_weight
			if not Geometry2D.is_point_in_polygon(region.cities[left[0]].center_km,first[0]):
				var swap: PackedVector2Array = first[0]; first[0]=second[0]; second[0]=swap
			if Geography.polygon_area(first[0])<.01 or Geography.polygon_area(second[0])<.01: continue
			var candidate_score: float = _cut_score(first[0],second[0],target)
			if candidate_score>=score: continue
			score=candidate_score
			best={"parts":[first[0],second[0]],"left":left,"right":right,"axis":axis,"anchor":anchor,"gap":high-low,"reach":reach,"low":low,"high":high,"target":target,"score":score}
		if not best.is_empty(): break
	if best.is_empty():
		region.generation_errors.append("Cannot divide connected land around settlement cores %s." % str(ids))
		return {}
	_balance_cut(region,polygon,best)
	_organic_cut(region,polygon,best)
	var a := _divide(region,best.parts[0],best.left)
	var b := _divide(region,best.parts[1],best.right)
	if a.is_empty() or b.is_empty(): return {}
	return {"polygon":polygon,"ids":ids,"children":[a,b]}


static func _cut_score(first: PackedVector2Array, second: PackedVector2Array, target: float) -> float:
	var area: float=Geography.polygon_area(first)
	var fraction: float=area/maxf(.001,area+Geography.polygon_area(second))
	return absf(fraction-target)*2+.002*(Geography._shape_penalty(first)+Geography._shape_penalty(second))


static func _balance_cut(region, polygon: PackedVector2Array, cut: Dictionary) -> void:
	var axis: Vector2=cut.axis
	var normal: Vector2=axis.orthogonal()
	var low: float=cut.low+cut.gap*.1
	var high: float=cut.high-cut.gap*.1
	var reach: float=cut.reach
	for _trial in range(6):
		var projection: float=(low+high)*.5
		var anchor: Vector2=cut.anchor+axis*(projection-cut.anchor.dot(axis))
		var mask:=PackedVector2Array([anchor-normal*reach,anchor+normal*reach,anchor+normal*reach-axis*reach*2,anchor-normal*reach-axis*reach*2])
		var first:=Geometry2D.intersect_polygons(polygon,mask)
		var second:=Geometry2D.clip_polygons(polygon,mask)
		if first.size()!=1 or second.size()!=1: break
		if not Geometry2D.is_point_in_polygon(region.cities[cut.left[0]].center_km,first[0]): break
		var fraction: float=Geography.polygon_area(first[0])/Geography.polygon_area(polygon)
		var score: float=_cut_score(first[0],second[0],cut.target)
		if score<cut.score:
			cut.score=score
			cut.parts=[first[0],second[0]]
			cut.anchor=anchor
		if fraction<cut.target: low=projection
		else: high=projection
	cut.gap=2*minf(cut.anchor.dot(axis)-cut.low,cut.high-cut.anchor.dot(axis))


static func _organic_cut(region, polygon: PackedVector2Array, cut: Dictionary) -> void:
	var axis: Vector2=cut.axis
	var along: Vector2=axis.orthogonal()
	var anchor: Vector2=cut.anchor
	var reach: float=cut.reach
	var bounds: Rect2=Geography._bounds(polygon)
	var wavelength: float=maxf(1.0,bounds.size.length()*.22)
	var phase: float=float(posmod(hash([region.generation_seed,cut.left[0],cut.right[0]]),1000))*.01
	# The whole curve remains inside the empty slab between protected cores.
	# Both siblings use this same contour, preserving exact coverage.
	for strength in [1.0,.5,.25]:
		var amplitude: float=minf(2.0,cut.gap*.23)*strength
		var mask:=PackedVector2Array()
		for i in range(49):
			var distance: float=lerpf(-reach,reach,float(i)/48)
			var wave: float=sin(distance/wavelength*TAU+phase)*.7+sin(distance/wavelength*PI+phase)*.3
			mask.append(anchor+along*distance+axis*wave*amplitude)
		mask.append(anchor+along*reach-axis*reach*2)
		mask.append(anchor-along*reach-axis*reach*2)
		var first:=Geometry2D.intersect_polygons(polygon,mask)
		var second:=Geometry2D.clip_polygons(polygon,mask)
		if first.size()!=1 or second.size()!=1: continue
		if not Geometry2D.is_point_in_polygon(region.cities[cut.left[0]].center_km,first[0]): continue
		if Geometry2D.triangulate_polygon(first[0]).is_empty() or Geometry2D.triangulate_polygon(second[0]).is_empty(): continue
		cut.parts=[first[0],second[0]]
		return
