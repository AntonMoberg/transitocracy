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

static func parks(layout, seed_value: int, city_id: int) -> void:
	var blocks: Dictionary = {}
	var total := 0.0
	for id in range(layout.blocks.size()):
		var block: Dictionary = layout.blocks[id]
		if block.park or block.get("demolished", false): continue
		total += block.area_ha
		blocks[id] = {"polygon": block.polygon, "bounds": preload("res://scripts/simulation/state_geography.gd")._bounds(block.polygon)}
	if blocks.is_empty(): return
	var value: int = posmod(hash("%d:park:%d:%s" % [seed_value, city_id, layout.key]), 10000)
	var axis: Vector2 = layout.grid_axis.normalized() if layout.grid_axis.length_squared() > .5 else Vector2.RIGHT
	if value % 2 == 0: axis = axis.orthogonal()
	var hint: Vector2 = layout.bounds.get_center() + Vector2(sin(value), cos(value)) * layout.bounds.size * .15
	var spacing: float = maxf(.08, minf(layout.grid_column_spacing_km, layout.grid_row_spacing_km))
	var frontier: Dictionary = {}
	var chosen: Dictionary = {}
	var area := 0.0
	# Grow one elongated, connected park instead of ranking scattered lots.
	# Water cuts can produce separate dry faces, which start a second pocket.
	while area < total * .10 and chosen.size() < blocks.size():
		var next := -1
		var best := INF
		for id in (blocks.keys() if frontier.is_empty() else frontier.keys()):
			if chosen.has(id): continue
			var delta: Vector2 = blocks[id].bounds.get_center() - hint
			var score: float = pow(delta.dot(axis) / (spacing * 3.0), 2) + pow(delta.dot(axis.orthogonal()) / spacing, 2)
			if score < best: best = score; next = id
		if next < 0: break
		chosen[next] = true
		frontier.erase(next)
		var block: Dictionary = layout.blocks[next]
		block.park = true
		block["park_kind"] = "Municipal"
		area += block.area_ha
		for id in blocks:
			if chosen.has(id) or frontier.has(id) or not blocks[next].bounds.grow(.003).intersects(blocks[id].bounds): continue
			if _shared_side(blocks[next].polygon, blocks[id].polygon): frontier[id] = true
	# Small natural pockets remain separate from maintained municipal parks.
	for block in layout.blocks:
		if not block.park and posmod(hash("open:%d:%d" % [seed_value, block.seed]), 31) == 0:
			block.park = true
			block["park_kind"] = "Natural"
	var streets = preload("res://scripts/simulation/park_streets.gd")
	streets.apply_layout(layout, streets.plan(layout, streets.index_blocks([layout], [3])))


static func _shared_side(first: PackedVector2Array, second: PackedVector2Array) -> bool:
	for i in range(first.size()):
		var a: Vector2 = first[i]
		var delta: Vector2 = first[(i + 1) % first.size()] - a
		if delta.length() < .01: continue
		var axis := delta.normalized()
		for j in range(second.size()):
			var p: Vector2 = second[j] - a
			var q: Vector2 = second[(j + 1) % second.size()] - a
			if absf(p.cross(axis)) > .003 or absf(q.cross(axis)) > .003: continue
			if minf(delta.length(), maxf(p.dot(axis), q.dot(axis))) - maxf(0, minf(p.dot(axis), q.dot(axis))) > .01: return true
	return false
