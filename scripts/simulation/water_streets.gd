extends RefCounted
## Dry streets form components first. Only useful collector bridges join banks.
const Ops=preload("res://scripts/simulation/street_layout_ops.gd")
static func apply(layout,terrain) -> void:
	var parent:Array[int]=[]
	for i in range(layout.nodes.size()): parent.append(i)
	var wet:Array=[]
	for id in range(layout.edges.size()):
		if layout.closed_edges.has(id): continue
		var edge:Vector2=layout.edges[id]
		var a:int=int(edge.x)
		var b:int=int(edge.y)
		var path:=Ops._layout_edge_path(layout,id)
		var crosses:=false
		for i in range(1,path.size()):
			var steps:int=maxi(1,ceili(path[i-1].distance_to(path[i])/.010))
			for step in range(steps+1):
				if terrain.water_at(path[i-1].lerp(path[i],float(step)/steps)): crosses=true; break
			if crosses: break
		if crosses:
			wet.append({"id":id,"a":a,"b":b,"length":layout.lengths[id]})
		else: parent[_root(parent,a)]=_root(parent,b)
	# The external arterial network is already connected; avoid redundant bridges.
	if not layout.arterial_nodes.is_empty():
		for node in layout.arterial_nodes: parent[_root(parent,node)]=_root(parent,layout.arterial_nodes[0])
	wet.sort_custom(func(a,b):return a.length<b.length)
	for crossing in wet:
		var id:int=crossing.id
		if layout.classes[id]=="Collector" and _root(parent,crossing.a)!=_root(parent,crossing.b) and not terrain.water_at(layout.nodes[crossing.a]) and not terrain.water_at(layout.nodes[crossing.b]):
			parent[_root(parent,crossing.a)]=_root(parent,crossing.b)
			layout.grade_separated_edges[id]="Bridge"
		else: _close(layout,id)
	if not layout.arterial_nodes.is_empty():
		var connected:int=_root(parent,layout.arterial_nodes[0])
		for id in range(layout.edges.size()):
			if _root(parent,int(layout.edges[id].x))!=connected: _close(layout,id)
	# Cutting a river through a block can leave a dry fragment on the far bank.
	# Keep it open if no connected surface street can provide real frontage.
	for block in layout.blocks:
		if not block.get("water_cut",false) or block.park: continue
		if not _has_frontage(layout,block.polygon):
			block.park=true
			block["park_kind"]="Natural"
			block["water_isolated"]=true
	# Core paths must not include any of the discarded water crossings.
	layout.core_paths=[]
	Ops._build_core_paths(layout)

static func _root(parent:Array[int],id:int) -> int:
	while parent[id]!=id: id=parent[id]
	return id

static func _close(layout,id:int) -> void:
	if layout.closed_edges.has(id): return
	layout.closed_edges[id]=true
	if layout.classes[id]!="Arterial" and layout.phases[id]>0:
		layout.phase_costs[layout.phases[id]-1]-=roundi(layout.lengths[id]*preload("res://scripts/simulation/road_link_data.gd").construction_cost(layout.classes[id]))
		layout.phase_upkeep[layout.phases[id]-1]-=layout.lengths[id]*preload("res://scripts/simulation/road_link_data.gd").upkeep(layout.classes[id])

static func _has_frontage(layout,polygon:PackedVector2Array) -> bool:
	var bounds:=Rect2(polygon[0],Vector2.ZERO)
	for point in polygon: bounds=bounds.expand(point)
	bounds=bounds.grow(.025)
	for id in range(layout.edges.size()):
		if layout.closed_edges.has(id) or layout.grade_separated_edges.has(id): continue
		var path:=Ops._layout_edge_path(layout,id)
		for j in range(1,path.size()):
			var a:Vector2=path[j-1]
			var b:Vector2=path[j]
			if not Rect2(a,Vector2.ZERO).expand(b).intersects(bounds): continue
			for i in range(polygon.size()):
				var p:Vector2=polygon[i]
				var q:Vector2=polygon[(i+1)%polygon.size()]
				if p.distance_to(Geometry2D.get_closest_point_to_segment(p,a,b))<.025 or a.distance_to(Geometry2D.get_closest_point_to_segment(a,p,q))<.025 or Geometry2D.segment_intersects_segment(a,b,p,q)!=null: return true
	return false
