extends RefCounted
## Generation-only plans: reuse physical corridors before installing new roads.
## Packets are prepared against the accepted graph; no world snapshot or mutation
## is needed until every replacement branch has passed terrain validation.
const Topology = preload("res://scripts/simulation/road_topology.gd")
const Roads = preload("res://scripts/simulation/road_link_data.gd")
const RoadPlanner = preload("res://scripts/simulation/road_planner.gd")
const SAMPLE_KM := 0.1
const MIN_SHARED_KM := 0.4


static func shared_intervals(region, points:PackedVector2Array, road_class:String, excluded_id:int=-1,service_link=null,frozen_index:Dictionary={}) -> Array:
	var available:Callable=service_availability(region,service_link) if service_link!=null else Callable()
	var runs := Topology.shared_runs(region,points,road_class,excluded_id,0.0,SAMPLE_KM,true,available,frozen_index)
	var groups:Array = []
	for run in runs:
		if not groups.is_empty():
			var previous:Dictionary = groups[-1].pieces[-1]
			var boundary := _boundary(previous,run)
			if run.first-previous.last<=SAMPLE_KM*2.1 and not boundary.is_empty():
				previous.exit=boundary.first
				run.entry=boundary.last
				groups[-1].pieces.append(run)
				groups[-1].last=run.last
				groups[-1].max_gap=maxf(groups[-1].max_gap,run.max_gap)
				continue
		groups.append({"first":run.first,"last":run.last,"max_gap":run.max_gap,"pieces":[run]})
	# A broad search radius finds candidates, not permission to merge. Short
	# repeats must be proportionately closer; separate frontage and structures
	# are protected by their source role and shared_runs' span checks.
	return groups.filter(func(group):return group.last-group.first>=MIN_SHARED_KM and group.max_gap<=minf(1.0,(group.last-group.first)*.2))


static func service_availability(region,link) -> Callable:
	var ranges:Array=_service_ranges(region,link)
	if ranges.is_empty(): return Callable()
	var cursor:Array[int]=[0]
	return func(station:float,_point:Vector2) -> bool:
		while cursor[0]<ranges.size() and station>ranges[cursor[0]].y: cursor[0]+=1
		return cursor[0]>=ranges.size() or station<ranges[cursor[0]].x


static func consolidation_runs(region,link,frozen_index:Dictionary={}) -> Array:
	var runs:Array=[]
	for interval in shared_intervals(region,link.points,link.road_class,link.id,link,frozen_index):
		var first:Dictionary=interval.pieces[0]
		var last:Dictionary=interval.pieces[-1]
		var direction:float=signf(first.exit-first.entry)
		if interval.pieces.all(func(piece):return piece.link==first.link and signf(piece.exit-piece.entry)==direction):
			# Sampling can briefly lose the tangent on a curved shared approach.
			# Use the same continuous interval as route planning and the audit.
			if absf(last.exit-first.entry)>=(interval.last-interval.first)*.7:
				runs.append({"link":first.link,"first":interval.first,"last":interval.last,"entry":first.entry,"exit":last.exit,"max_gap":interval.max_gap})
		else:
			# One consolidation edit targets one physical link. Routes spanning
			# several accepted links are handled as separate safe pieces.
			for piece in interval.pieces:
				if piece.last-piece.first>=MIN_SHARED_KM: runs.append(piece)
	for run in runs:
		# A curved road end may fail the tangent match at the exact shared
		# node. Reuse that node rather than add a connector back across it.
		if run.first<=Topology.EPS:
			var station:=_node_station(run.link,link.from_node_id)
			if station>=0 and absf(station-run.entry)<=1.0: run.entry=station
		if run.last>=link.length_km-Topology.EPS:
			var station:=_node_station(run.link,link.to_node_id)
			if station>=0 and absf(station-run.exit)<=1.0: run.exit=station
	return runs


static func _node_station(link,node_id:int) -> float:
	if link.from_node_id==node_id: return 0.0
	if link.to_node_id==node_id: return link.length_km
	return Roads.junction_station(link.junctions,node_id)


static func _boundary(first:Dictionary,last:Dictionary) -> Dictionary:
	if first.link==last.link:
		if absf(first.exit-last.entry)>SAMPLE_KM*3: return {}
		var middle:float=(first.exit+last.entry)*.5
		return {"first":middle,"last":middle}
	var nodes:Array = [{"node_id":first.link.from_node_id,"station_km":0.0},{"node_id":first.link.to_node_id,"station_km":first.link.length_km}]
	nodes.append_array(first.link.junctions)
	for node in nodes:
		if absf(node.station_km-first.exit)>SAMPLE_KM*3: continue
		var station:float = -1.0
		if node.node_id==last.link.from_node_id: station=0.0
		elif node.node_id==last.link.to_node_id: station=last.link.length_km
		else: station=Roads.junction_station(last.link.junctions,node.node_id)
		if station>=0 and absf(station-last.entry)<=SAMPLE_KM*3:
			return {"first":node.station_km,"last":station}
	return {}


static func _anchor(region,link,station:float) -> Dictionary:
	var node_id := Topology.existing_attachment(link,station)
	if node_id>=0:
		return {"node":node_id,"point":region.road_nodes[node_id].position_km,"link":link,"station":Topology.project(link.points,region.road_nodes[node_id].position_km).station}
	return {"node":-1,"point":Topology.sample(link.points,station).point,"link":link,"station":station}


static func prepare(region, first:int,last:int,road_class:String,alignment:Dictionary) -> Dictionary:
	var draft = Roads.new()
	draft.from_node_id=first
	draft.to_node_id=last
	draft.road_class=road_class
	draft.points=alignment.points
	draft.elevation_profile_m=alignment.elevations_m
	draft.terrain_spans.assign(alignment.terrain_spans)
	draft.recalculate_length()
	var cursor := 0.0
	var start:Dictionary = {"node":first,"point":draft.points[0]}
	var finish:Dictionary = {"node":last,"point":draft.points[-1]}
	var parts:Array = []
	var reused:Array = []
	for interval in shared_intervals(region,draft.points,road_class,-1,draft):
		var first_piece:Dictionary=interval.pieces[0]
		var last_piece:Dictionary=interval.pieces[-1]
		var entry:=_anchor(region,first_piece.link,first_piece.entry)
		var exit:=_anchor(region,last_piece.link,last_piece.exit)
		var prefix:=Topology.fragment(region,draft,cursor,interval.first,start.point,entry.point)
		var suffix:=Topology.fragment(region,draft,interval.last,draft.length_km,exit.point,finish.point)
		if prefix.is_empty() or suffix.is_empty(): continue
		# Avoid a geometrically zero branch between two different existing nodes.
		if prefix.length_km<=Topology.EPS and start.node>=0 and entry.node>=0 and start.node!=entry.node: continue
		if suffix.length_km<=Topology.EPS and exit.node>=0 and exit.node!=last: continue
		parts.append({"from":start,"to":entry,"alignment":prefix})
		reused.append({"entry":entry,"exit":exit,"pieces":interval.pieces,"km":interval.last-interval.first})
		cursor=interval.last
		start=exit
	if reused.is_empty():
		return {"parts":[{"from":start,"to":finish,"alignment":alignment}],"reused":[],"required_nodes":[first,last]}
	var suffix:=Topology.fragment(region,draft,cursor,draft.length_km,start.point,finish.point)
	# All packets have been checked before creating nodes or touching a corridor.
	if suffix.is_empty(): return {}
	parts.append({"from":start,"to":finish,"alignment":suffix})
	return {"parts":parts,"reused":reused,"required_nodes":[first,last]}


static func _service_ranges(region,link) -> Array:
	var ranges:Array=[]
	var layouts:=_nearby_layouts(region,link.points)
	for span in link.terrain_spans:
		if span.kind not in ["Bridge","Tunnel"]: continue
		var a:float=Topology.project(link.points,span.from).station
		var b:float=Topology.project(link.points,span.to).station
		ranges.append(Vector2(minf(a,b)-.15,maxf(a,b)+.15))
	var travelled:=0.0
	for i in range(1,link.points.size()):
		var a:Vector2=link.points[i-1]
		var b:Vector2=link.points[i]
		var distance:float=a.distance_to(b)
		var bounds:=Rect2(a,Vector2.ZERO).expand(b).grow(.001)
		for layout in layouts:
			if not layout.bounds.intersects(bounds): continue
			var count:int=maxi(1,ceili(distance/.1))
			for j in range(count+1):
				var station:float=travelled+distance*j/count
				if station<.01 or station>link.length_km-.01: continue
				var point:Vector2=a.lerp(b,float(j)/count)
				if layout.bounds.has_point(point) and Geometry2D.is_point_in_polygon(point,layout.polygon): ranges.append(Vector2(station-.15,station+.15))
		travelled+=distance
	ranges.sort_custom(func(a,b):return a.x<b.x)
	var merged:Array=[]
	for interval in ranges:
		if not merged.is_empty() and interval.x<=merged[-1].y: merged[-1].y=maxf(merged[-1].y,interval.y)
		else: merged.append(interval)
	return merged


static func _protected_service(region,link,interval:Dictionary) -> bool:
	var layouts:=_nearby_layouts(region,link.points)
	for span in link.terrain_spans:
		if span.kind not in ["Bridge","Tunnel"]: continue
		var a:float=Topology.project(link.points,span.from).station
		var b:float=Topology.project(link.points,span.to).station
		if maxf(a,b)>=interval.first and minf(a,b)<=interval.last: return true
	# An incoming historical road may serve an existing city along its path,
	# even before surface-crossing discovery has attached that frontage.
	var query:=Topology.PathQuery.new(link.points)
	for index in range(ceili(interval.first/.25),floori(interval.last/.25)+1):
		var station:float=index*.25
		if station<.01 or station>link.length_km-.01: continue
		var point:Vector2=query.sample_at(station).point
		for layout in layouts:
			if layout.bounds.has_point(point) and Geometry2D.is_point_in_polygon(point,layout.polygon): return true
	return false


static func _nearby_layouts(region,points:PackedVector2Array) -> Array:
	var bounds:=Rect2(points[0],Vector2.ZERO)
	for point in points: bounds=bounds.expand(point)
	bounds=bounds.grow(.001)
	var layouts:Array=[]
	for n in region.neighborhoods:
		if n.street_layout!=null and n.street_layout.bounds.intersects(bounds): layouts.append(n.street_layout)
	return layouts


static func materialize(region,anchor:Dictionary,preferred_node:int=-1) -> int:
	if anchor.node>=0: return anchor.node
	if preferred_node>=0 and region.road_nodes[preferred_node].position_km.distance_to(anchor.point)<=Topology.EPS:
		Topology.attach_exact(region,anchor.link,preferred_node)
		anchor.node=preferred_node
	else:
		anchor.node=Topology.attachment_node(region,anchor.link,anchor.station)
	if anchor.link.road_class==Roads.HIGHWAY:
		region.road_nodes[anchor.node].is_interchange=true
		region.road_nodes[anchor.node].interchange_owner_jurisdiction_id=anchor.link.owner_jurisdiction_id
	return anchor.node


static func audit(region,parallel:bool=true) -> Dictionary:
	var shared:Array=[]
	var backtracking:Array=[]
	var roads:Array=[]
	for link in region.road_links:
		if link.managed_neighborhood_id>=0 or link.road_class not in [Roads.ARTERIAL,Roads.COLLECTOR]: continue
		if link.length_km<2.0 and region.road_nodes[link.from_node_id].is_urban_street and region.road_nodes[link.to_node_id].is_urban_street: continue
		roads.append(link)
	var index:=Topology.Spatial.cache(region)
	var slots:Array=[]
	for link in roads: slots.append({"shared":[],"hook":false})
	var work:=func(i:int):
		var link=roads[i]
		for interval in shared_intervals(region,link.points,link.road_class,link.id,link,index):
			slots[i].shared.append({"link_id":link.id,"target_ids":interval.pieces.map(func(piece):return piece.link.id),"km":interval.last-interval.first})
		slots[i].hook=has_hook(link.points)
	if parallel and roads.size()>1:
		var task:=WorkerThreadPool.add_group_task(work,roads.size(),maxi(1,mini(8,OS.get_processor_count()-1)),false,"Regional road audit")
		WorkerThreadPool.wait_for_group_task_completion(task)
	else:
		for i in range(roads.size()): work.call(i)
	for i in range(roads.size()):
		shared.append_array(slots[i].shared)
		if slots[i].hook: backtracking.append(roads[i].id)
	return {"shared_corridors":shared,"backtracking":backtracking}


static func refine_through_junctions(region) -> int:
	var arms:=Topology.approaches(region)
	var urban:=Topology.settlement_nodes(region)
	var repaired:=0
	var changed:Dictionary={}
	for node_id in range(arms.size()):
		if arms[node_id].size()<3 or urban.has(node_id): continue
		var pair:Array=[]
		var best_score:float=-INF
		for i in range(arms[node_id].size()):
			for j in range(i+1,arms[node_id].size()):
				var a:Dictionary=arms[node_id][i]
				var b:Dictionary=arms[node_id][j]
				var same:bool=a.link==b.link or a.link.corridor_id>=0 and a.link.corridor_id==b.link.corridor_id
				var score:float=mini(Topology.rank(a.link.road_class),Topology.rank(b.link.road_class))*100.0+(50.0 if same else 0.0)-a.direction.dot(b.direction)
				if score>best_score:
					best_score=score
					pair=[a,b]
		if pair.is_empty() or pair[0].link==pair[1].link or Topology.join_error(pair)<=1.0: continue
		# Ordinary three-way rural intersections may turn sharply. Refine only
		# a known logical through route or two dominant arms above its feeders.
		var through:bool=pair[0].link.corridor_id>=0 and pair[0].link.corridor_id==pair[1].link.corridor_id
		through=through or pair[0].link.trunk_route_id>=0 and pair[0].link.trunk_route_id==pair[1].link.trunk_route_id
		var pair_rank:int=mini(Topology.rank(pair[0].link.road_class),Topology.rank(pair[1].link.road_class))
		var other_rank:=0
		for arm in arms[node_id]:
			if arm not in pair: other_rank=maxi(other_rank,Topology.rank(arm.link.road_class))
		if not through and pair_rank<=other_rank: continue
		if _repair_fixed_junction(region,node_id,pair):
			Topology.refresh_approaches(region,arms,[pair[0].link,pair[1].link])
			changed[pair[0].link.id]=pair[0].link
			changed[pair[1].link.id]=pair[1].link
			repaired+=1
	if repaired>0:
		region.road_geometry_revision+=1
		region.street_spatial_cache={}
		var affected:Dictionary=changed.duplicate()
		for link in region.road_links:
			if link.crossings.any(func(crossing):return changed.has(crossing.link_id)): affected[link.id]=link
		for link in affected.values():
			link.crossings=RoadPlanner._crossings_for_route(region,link.points,link.road_class,{},link.id)
			for crossing in link.crossings: crossing.above=link.road_class==Roads.HIGHWAY
		for link in changed.values():
			if link.road_class!=Roads.HIGHWAY: RoadPlanner._connect_surface_crossings(region,link.corridor_id)
	return repaired


static func _repair_fixed_junction(region,node_id:int,pair:Array) -> bool:
	for arm in pair:
		if arm.station>Topology.EPS and arm.station<arm.link.length_km-Topology.EPS: return false
	var joint:Vector2=region.road_nodes[node_id].position_km
	var tangent:Vector2=(pair[0].direction-pair[1].direction).normalized()
	if tangent==Vector2.ZERO: return false
	var minimum:float=maxf(Topology.minimum_radius(pair[0].link.road_class),Topology.minimum_radius(pair[1].link.road_class))
	for reach in [minimum*2,minimum*4,minimum*8,minimum*16,minimum*32]:
		for factor in [.4,.6,.8]:
			var packets:Array=[]
			for index in range(2):
				var arm:Dictionary=pair[index]
				var cut:float=minf(reach,absf(arm.other_station-arm.station)*.9)
				var station:float=arm.station+signf(arm.other_station-arm.station)*cut
				var far:=Topology.sample(arm.link.points,station)
				var direction:Vector2=far.direction*signf(arm.other_station-arm.station)
				var away:Vector2=tangent if index==0 else -tangent
				var near:Vector2=joint+away*minf(.005,cut*.01)
				var path:=PackedVector2Array([joint,near])
				if not Topology.Route._sample_player_curve(region.jurisdictions[0].polygon_km,path,near,near+away*cut*factor,far.point-direction*cut*factor,far.point,0,region.jurisdictions[0].land_query): break
				var rest:=Topology.slice(arm.link.points,station,arm.link.length_km if arm.station<Topology.EPS else 0.0)
				path.append_array(rest.slice(1))
				if arm.station>Topology.EPS: path.reverse()
				if Topology.Route.significant_curve_radius(path)<Topology.minimum_radius(arm.link.road_class)-.005: break
				var packet:=Topology.geometry_packet(region,arm.link,path)
				if packet.is_empty(): break
				packets.append(packet)
			if packets.size()!=2: continue
			Topology.apply_geometry(pair[0].link,packets[0])
			Topology.apply_geometry(pair[1].link,packets[1])
			return true
	return false


static func has_hook(points:PackedVector2Array) -> bool:
	# Detect a local approach doubling back alongside itself. A winding pass
	# with separated switchbacks is not judged by straight-line detour ratio.
	var total:float=Topology.length(points)
	if total<.8: return false
	var query:=Topology.PathQuery.new(points)
	for station_index in range(ceili(minf(total,12.0)/.25)):
		for station in [station_index*.25,total-station_index*.25]:
			var first:Dictionary=query.sample_at(station)
			for reach in [1.0,2.0,4.0]:
				if station+reach>total: continue
				var last:Dictionary=query.sample_at(station+reach)
				if first.direction.dot(last.direction)<-.7 and first.point.distance_to(last.point)<reach*.2: return true
	return false
