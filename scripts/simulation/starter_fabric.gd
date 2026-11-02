extends RefCounted
## Straight street families, diagonal boulevards and maintained green spaces.
static func configure(plan:Dictionary,seed_value:int,city_id:int) -> void:
	plan["fabric_phase"]=float(posmod(hash("fabric:%d:%d"%[seed_value,city_id]),10000))/10000.0*TAU

static func district_variant(plan:Dictionary,sector:Vector2i) -> int:
	var phase:float=plan.get("fabric_phase",0)
	var band:float=sin(sector.x*.9+phase)*cos(sector.y*.7-phase)
	if band<.25: return 0
	return 1 if sin(sector.x*.6+phase)>0 else 2

static func diagonal_pairs(region, plan:Dictionary, outlines:Array[PackedVector2Array], node_grid:Dictionary, horizontal_y:int, vertical_x:int) -> Array[Vector2i]:
	# Join two existing arterial arms across a developed quadrant. Both ends
	# are graph junctions, and the finite corridor must lie in the starter city.
	# The normal road-anchored chart builder then clips blocks/intersects streets.
	var result:Array[Vector2i]=[]
	if outlines.size()<4: return result
	var arterial_contacts:Dictionary={}
	for link in region.road_links:
		if link.road_class!="Arterial": continue
		arterial_contacts[link.from_node_id]=true
		arterial_contacts[link.to_node_id]=true
	var candidates:Array=[]
	for a in node_grid:
		if a.y!=horizontal_y or absi(a.x-vertical_x)<4 or not arterial_contacts.has(node_grid[a]): continue
		for b in node_grid:
			if b.x!=vertical_x or absi(b.y-horizontal_y)<4 or not arterial_contacts.has(node_grid[b]): continue
			var first:Vector2=region.road_nodes[node_grid[a]].position_km
			var last:Vector2=region.road_nodes[node_grid[b]].position_km
			var delta:Vector2=(last-first)
			var length:float=delta.length()
			var axis:Vector2=plan.axis
			if length<.9 or minf(absf(delta.normalized().dot(axis)),absf(delta.normalized().dot(axis.orthogonal())))<.38: continue
			candidates.append({"a":a,"b":b,"length":length,"quadrant":Vector2i(signi(a.x-vertical_x),signi(b.y-horizontal_y))})
	candidates.sort_custom(func(a,b):return a.length>b.length)
	var quadrant:=Vector2i.ZERO
	for candidate in candidates:
		if not result.is_empty() and (outlines.size()<10 or candidate.quadrant!=-quadrant): continue
		var first:Vector2=region.road_nodes[node_grid[candidate.a]].position_km
		var last:Vector2=region.road_nodes[node_grid[candidate.b]].position_km
		var supported:=true
		for i in range(1,33):
			var point:Vector2=first.lerp(last,i/33.0)
			var inside:=false
			for outline in outlines:
				# Use the real shared district boundaries, not nominal rectangles.
				if Geometry2D.is_point_in_polygon(point,outline): inside=true; break
			if not inside or not region.jurisdictions[0].contains_point(point): supported=false; break
		if not supported: continue
		result.append(Vector2i(node_grid[candidate.a],node_grid[candidate.b]))
		quadrant=candidate.quadrant
		if result.size()==2: break
	return result

static func parks(layout,seed_value:int,city_id:int) -> void:
	var total:=0.0
	var ranked:Array=[]
	for i in range(layout.blocks.size()):
		var block:Dictionary=layout.blocks[i]
		if block.park or block.get("demolished",false): continue
		total+=block.area_ha
		var point:Vector2=block.polygon[0]
		var noise:float=sin(point.x*4.3+seed_value*.01)+cos(point.y*3.7-city_id)
		ranked.append({"id":i,"score":noise})
	ranked.sort_custom(func(a,b):return a.score>b.score)
	var area:=0.0
	for candidate in ranked:
		if area>=total*.10: break
		var block:Dictionary=layout.blocks[candidate.id]
		block.park=true
		block["park_kind"]="Municipal"
		area+=block.area_ha
	# Small undeveloped pockets remain distinct from maintained municipal parks.
	for block in layout.blocks:
		if not block.park and posmod(hash("open:%d:%d"%[seed_value,block.seed]),31)==0:
			block.park=true
			block["park_kind"]="Natural"
