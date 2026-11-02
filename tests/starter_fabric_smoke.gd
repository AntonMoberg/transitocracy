extends SceneTree
const Generator=preload("res://scripts/simulation/region_generator.gd")
const Network=preload("res://scripts/simulation/road_network_generator.gd")
const Geography=preload("res://scripts/simulation/state_geography.gd")
const CityPlan=preload("res://scripts/simulation/city_street_plan.gd")
var errors:Array[String]=[]
func _initialize() -> void:
	var seed_value:=1730
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
	var region=Generator.generate_large_region(seed_value,256)
	Network._build_city_streets(region)
	_check(region.generation_errors.is_empty(),str(region.generation_errors))
	var topology=preload("res://scripts/simulation/road_topology.gd")
	for link in region.road_links:
		var gap:float=maxf(link.points[0].distance_to(region.road_nodes[link.from_node_id].position_km),link.points[-1].distance_to(region.road_nodes[link.to_node_id].position_km))
		if gap>topology.EPS:
			print("STARTER_ATTACHMENT ",link.id," ",link.road_class," owner ",link.owner_jurisdiction_id," managed ",link.managed_neighborhood_id," gap ",gap," first ",link.points[0]," expected ",region.road_nodes[link.from_node_id].position_km," last ",link.points[-1]," expected ",region.road_nodes[link.to_node_id].position_km," nodes ",link.from_node_id,"/",link.to_node_id)
		_check(gap<=topology.EPS,"Starter street detached from its graph node")
	var diagonal_districts:=0; var grid:=0
	var area:=0.0; var parks:=0.0
	var retired:=0
	var connected_park_area:=0.0
	var worst:=0.0
	var location:Dictionary={}
	for n in region.neighborhoods:
		if n.street_layout==null: continue
		var layout=n.street_layout
		for reason in layout.closed_edges.values():
			if str(reason)=="Municipal park": retired+=1
		connected_park_area+=_largest_park(layout)
		if not layout.grid_families.is_empty(): diagonal_districts+=1
		else: grid+=1
		for block in layout.blocks:
			if block.get("park_kind","")=="Municipal": parks+=block.area_ha
			if not block.park or block.get("park_kind","")=="Municipal": area+=block.area_ha
			for mask in region.terrain.water_exclusions.nearby(Geography._bounds(block.polygon)):
				for overlap in Geometry2D.intersect_polygons(block.polygon,mask):
					var size:=Geography.polygon_area(overlap)
					if size>worst: worst=size; location={"n":n.id,"block":block,"mask":mask,"overlap":overlap}
					_check(size<.0000001,"Starter block covers a reserved bank")
	if worst>.0000001: print("WATER_OVERLAP ",worst," ",var_to_str(location))
	var diagonal_links:=0
	for city_id in region.starting_city_ids:
		var plan:Dictionary=region.cities[city_id].street_plan
		var axis:Vector2=plan.axis
		for address in [Vector2i(-9,3),Vector2i(2,-7),Vector2i(17,20)]:
			var first:Vector2=CityPlan.junction(region,city_id,address,plan)
			var last:Vector2=CityPlan.junction(region,city_id,address+Vector2i.RIGHT,plan)
			_check(absf((last-first).normalized().cross(axis))<.001,"Regular city rows are still warped")
		for link in region.road_links:
			if link.road_class!="Arterial" or link.owner_jurisdiction_id!=region.city_jurisdiction_ids[city_id]: continue
			var direction:Vector2=(link.points[-1]-link.points[0]).normalized()
			if minf(absf(direction.dot(axis)),absf(direction.dot(axis.orthogonal())))<.35: continue
			diagonal_links+=1
			for point in link.points:
				_check(point.distance_to(Geometry2D.get_closest_point_to_segment(point,link.points[0],link.points[-1]))<.001,"Diagonal boulevard is not straight")
			for node_id in [link.from_node_id,link.to_node_id]:
				_check(region.road_links.any(func(other):return other!=link and node_id in [other.from_node_id,other.to_node_id]),"Diagonal boulevard has a disconnected end")
	_check(diagonal_districts>0 and grid>10 and diagonal_links>=2,"Starter cities need real diagonal arterials and road-anchored grids")
	_check(parks/area>=.09 and parks/area<=.15,"Municipal park share is outside the intended range")
	_check(retired>128,"Generated parks kept too much of the ordinary local grid")
	_check(connected_park_area/parks>.70,"Generated parkland is still fragmented into scattered lots")
	print("Connected park share ",snappedf(connected_park_area/parks*100,.1),"%, retired local segments ",retired)
	print("Straight starter fabric: ",diagonal_links," diagonal arterial pieces, ",diagonal_districts," road-anchored districts, ",grid," regular districts, municipal parks ",snappedf(parks/area*100,.1),"%")
	if not errors.is_empty(): push_error(str(errors))
	quit(0 if errors.is_empty() else 1)
func _check(ok:bool,message:String) -> void:
	if not ok and not errors.has(message): errors.append(message)

func _largest_park(layout) -> float:
	var pieces:Array[PackedVector2Array]=[]
	for block in layout.blocks:
		if block.get("park_kind","")!="Municipal": continue
		var polygon:PackedVector2Array=block.polygon
		var index:=0
		while index<pieces.size():
			var joined:=Geometry2D.merge_polygons(polygon,pieces[index])
			if joined.size()==1:
				polygon=joined[0]; pieces.remove_at(index); index=0
			else: index+=1
		pieces.append(polygon)
	var area:=0.0
	for piece in pieces: area=maxf(area,Geography.polygon_area(piece)*100)
	return area
