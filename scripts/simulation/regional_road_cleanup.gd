extends RefCounted
## Physical shared stems and crossing/rejoining loops in generated roads.
const Topology=preload("res://scripts/simulation/road_topology.gd")
const Plans=preload("res://scripts/simulation/regional_route_plan.gd")
const Terrain=preload("res://scripts/simulation/road_terrain.gd")
const Roads=preload("res://scripts/simulation/road_link_data.gd")
const Planner=preload("res://scripts/simulation/road_planner.gd")
const Spatial=preload("res://scripts/simulation/street_spatial_index.gd")
const STEM_NEAR_KM:=.35
const STEP_KM:=.1


static func refine(region) -> Dictionary:
	var changed:Dictionary={}
	var bubbles:=0
	var stems:=0
	for _pass in range(4):
		var removed:=_collapse_bubbles(region,changed)
		var moved:=_shared_stems(region,changed)
		bubbles+=removed
		stems+=moved
		if removed+moved==0: break
	if not changed.is_empty():
		region.road_geometry_revision+=1
		region.street_spatial_cache={}
		var affected:Dictionary={}
		for link in region.road_links:
			if changed.has(link.id) or link.crossings.any(func(crossing):return changed.has(crossing.link_id)): affected[link.id]=link
		for link in affected.values():
			link.crossings=Planner._crossings_for_route(region,link.points,link.road_class,{},link.id)
			for crossing in link.crossings: crossing.above=link.road_class==Roads.HIGHWAY
	return {"bubbles":bubbles,"stems":stems}


static func _chain(link) -> Array:
	var result:Array=[{"node_id":link.from_node_id,"station_km":0.0}]
	result.append_array(link.junctions)
	result.append({"node_id":link.to_node_id,"station_km":link.length_km})
	return result


static func _slice_packet(link,first:float,last:float) -> Dictionary:
	var path:=Topology.slice(link.points,first,last)
	var profile:=Terrain.slice_profile(link.points,link.elevation_profile_m,path)
	var spans:Array[Dictionary]=[]
	if profile.size()==path.size(): spans=Terrain.clip_spans(link.terrain_spans,path,profile)
	var joins:Array[Dictionary]=[]
	for junction in link.junctions:
		if junction.station_km>first+Topology.EPS and junction.station_km<last-Topology.EPS:
			joins.append({"node_id":junction.node_id,"station_km":junction.station_km-first})
	return {"points":path,"elevations_m":profile,"terrain_spans":spans,"junctions":joins,"length_km":Topology.length(path)}


static func fragment(region,link,first:float,last:float,start:Vector2,end:Vector2,trunk) -> Dictionary:
	var packet:=Topology.fragment(region,link,first,last,start,end)
	var prefix:bool=first<=Topology.EPS
	var join:Vector2=end if prefix else start
	if not packet.is_empty():
		var edited:PackedVector2Array=packet.points.duplicate()
		if prefix: edited.reverse()
		var known:Dictionary={}
		for point in link.points: known[point]=true
		var connector:=PackedVector2Array()
		for point in edited:
			connector.append(point)
			if connector.size()>1 and known.has(point): break
		if not _crosses_trunk(region,connector,trunk,join): return packet
	# Rebuild only the changed connector. Re-rounding an entire existing curve
	# can fail at unrelated short segments or at a preserved access junction.
	var copy=Roads.new()
	copy.road_class=link.road_class
	copy.points=link.points
	copy.elevation_profile_m=link.elevation_profile_m
	copy.terrain_spans.assign(link.terrain_spans)
	copy.junctions.assign(link.junctions.filter(func(item):return item.station_km>first+Topology.EPS and item.station_km<last-Topology.EPS))
	copy.recalculate_length()
	var other:float=0.0 if prefix else link.length_km
	if not copy.junctions.is_empty(): other=copy.junctions[-1].station_km if prefix else copy.junctions[0].station_km
	var branch:Dictionary={"link":copy,"station":link.length_km if prefix else 0.0,"other_station":other}
	return _retarget_packet(region,branch,join,last if prefix else first,trunk)


static func _collapse_bubbles(region,changed:Dictionary) -> int:
	var memberships:Dictionary={}
	var stations:Dictionary={}
	for link in region.road_links:
		stations[link.id]={}
		for item in _chain(link):
			stations[link.id][item.node_id]=item.station_km
			if not memberships.has(item.node_id): memberships[item.node_id]=[]
			memberships[item.node_id].append(link)
	var jobs:Array=[]
	for link in region.road_links:
		if link.managed_neighborhood_id>=0 or link.road_class==Roads.LOCAL: continue
		var chain:=_chain(link)
		var cuts:Array=[]
		for i in range(1,chain.size()):
			var first:Dictionary=chain[i-1]
			var last:Dictionary=chain[i]
			var distance:float=last.station_km-first.station_km
			if distance<Topology.EPS: continue
			var source:=Topology.slice(link.points,first.station_km,last.station_km)
			for target in memberships[first.node_id]:
				if target==link or not Topology.preferred(target,link) or not stations[target.id].has(last.node_id): continue
				var a:float=stations[target.id][first.node_id]
				var b:float=stations[target.id][last.node_id]
				if absf(b-a)>distance*1.35: continue
				if Plans._protected_service(region,link,{"first":first.station_km,"last":last.station_km}): continue
				var path:=Topology.slice(target.points,a,b)
				var query:=Topology.PathQuery.new(path)
				var near:=true
				var count:int=maxi(2,ceili(distance/.2))
				for sample_index in range(count+1):
					var point:Vector2=Topology.sample(source,distance*sample_index/count).point
					var projection:Dictionary=query.project_at(point)
					if projection.distance>1.0 or Topology.structured(target,projection.point): near=false; break
				if not near: continue
				cuts.append({"first":first,"last":last})
				break
		if not cuts.is_empty(): jobs.append({"link":link,"cuts":cuts})
	var removed:=0
	for job in jobs:
		var link=job.link
		var cursor:=0.0
		var node:int=link.from_node_id
		var replacements:Array=[]
		for cut in job.cuts:
			if cut.first.station_km-cursor>Topology.EPS:
				var packet:=_slice_packet(link,cursor,cut.first.station_km)
				var kept=Topology.clone_link(region,link,node,cut.first.node_id,packet,replacements.is_empty())
				kept.corridor_start_km=link.corridor_start_km+cursor
				replacements.append(kept)
			cursor=cut.last.station_km
			node=cut.last.node_id
		if link.length_km-cursor>Topology.EPS:
			var kept=Topology.clone_link(region,link,node,link.to_node_id,_slice_packet(link,cursor,link.length_km),replacements.is_empty())
			kept.corridor_start_km=link.corridor_start_km+cursor
			replacements.append(kept)
		region.road_links.erase(link)
		region.road_links.append_array(replacements)
		changed[link.id]=true
		for replacement in replacements: changed[replacement.id]=true
		removed+=job.cuts.size()
	if removed>0:
		region.road_geometry_revision+=1
		region.street_spatial_cache={}
	return removed


static func _shared_stems(region,changed:Dictionary) -> int:
	var arms:=Topology.approaches(region)
	var urban:=Topology.settlement_nodes(region)
	var checked:Dictionary={}
	var merged:=0
	for node_id in range(arms.size()):
		if arms[node_id].size()<3: continue
		var choices:Array=arms[node_id].duplicate()
		for branch in choices:
			var link=branch.link
			if link.managed_neighborhood_id>=0 or link.road_class==Roads.LOCAL: continue
			if branch.station>Topology.EPS and branch.station<link.length_km-Topology.EPS: continue
			for trunk in choices:
				if trunk.link==link or not Topology.preferred(trunk.link,link): continue
				var key:=Vector3i(node_id,link.id,trunk.link.id)
				if checked.has(key): continue
				checked[key]=true
				var interval:=_shared_stem(region,branch,trunk)
				if interval.is_empty(): continue
				if _move_fork(region,node_id,branch,trunk,interval,urban,changed):
					Topology.refresh_approaches(region,arms,region.road_links.filter(func(road):return changed.has(road.id)))
					merged+=1
					break
			if link.from_node_id!=node_id and link.to_node_id!=node_id: break
	return merged


static func _shared_stem(region,branch:Dictionary,trunk:Dictionary) -> Dictionary:
	var aligned_at_join:bool=branch.direction.dot(trunk.direction)>=.5
	if not aligned_at_join and not branch.link.crossings.any(func(crossing):return crossing.link_id==trunk.link.id): return {}
	var sign_a:float=signf(branch.other_station-branch.station)
	var sign_b:float=signf(trunk.other_station-trunk.station)
	var limit:float=minf(64.0,absf(branch.other_station-branch.station)-.05)
	if limit<.4: return {}
	var target_path:=Topology.slice(trunk.link.points,trunk.station,trunk.other_station)
	var target:=Topology.PathQuery.new(target_path)
	var source:=Topology.PathQuery.new(branch.link.points)
	var protected:Array=Plans._service_ranges(region,branch.link)
	var contact:Dictionary={}
	# Highway crossings are grade-separated in the graph. A road which later
	# joins that same highway should end at its first valid physical contact.
	for crossing in branch.link.crossings:
		if crossing.link_id!=trunk.link.id: continue
		var a:Dictionary=source.project_at(crossing.point)
		var b:Dictionary=target.project_at(crossing.point)
		var along:float=(a.station-branch.station)*sign_a
		if a.distance>Topology.EPS or b.distance>Topology.EPS or along<.1 or along>limit: continue
		if along>contact.get("along",0.0): contact={"along":along,"target":b.station}
	if not contact.is_empty():
		for i in range(ceili(contact.along/STEP_KM)+1):
			var point:Vector2=source.sample_at(branch.station+sign_a*minf(i*STEP_KM,contact.along)).point
			if target.project_at(point).distance>1.0 or Topology.structured(branch.link,point): contact={}; break
	if not aligned_at_join and contact.is_empty(): return {}
	var parallel:=0.0
	var candidate:Dictionary={}
	var last_target:=0.0
	for i in range(1,ceili(limit/STEP_KM)+1):
		var along:float=minf(i*STEP_KM,limit)
		var position:Dictionary=source.sample_at(branch.station+sign_a*along)
		var near:Dictionary=target.project_at(position.point)
		var in_bubble:bool=along<=contact.get("along",0.0)
		if not in_bubble and (near.distance>STEM_NEAR_KM or near.station+.15<last_target): break
		if Topology.structured(branch.link,position.point) or Topology.structured(trunk.link,near.point): break
		last_target=near.station
		var aligned:bool=(position.direction*sign_a).dot(near.direction)>=cos(deg_to_rad(20))
		if aligned: parallel+=STEP_KM
		if along<.4 or parallel<.4 and contact.is_empty(): continue
		var blocked:=false
		for interval in protected:
			if interval.y>=minf(branch.station,branch.station+sign_a*along) and interval.x<=maxf(branch.station,branch.station+sign_a*along): blocked=true; break
		if blocked: break
		candidate={"cut":branch.station+sign_a*along,"target":trunk.station+sign_b*near.station,"contact_along":contact.get("along",0.0)}
	return candidate


static func _retarget_packet(region,branch:Dictionary,target:Vector2,cut:float,trunk) -> Dictionary:
	var link=branch.link
	var sign_a:float=signf(branch.other_station-branch.station)
	var available:float=absf(branch.other_station-cut)-.01
	for reach in [0.0,.1,.25,.5,1.0,2.0,4.0,8.0]:
		if reach>available: continue
		var station:float=cut+sign_a*reach
		var far:=Topology.sample(link.points,station)
		var away:Vector2=far.direction*sign_a
		var distance:float=target.distance_to(far.point)
		var curve:=PackedVector2Array([target])
		if distance>Topology.EPS:
			var heading:Vector2=(far.point-target).normalized()
			if not Topology.Route._sample_player_curve(region.jurisdictions[0].polygon_km,curve,target,target+heading*distance*.45,far.point-away*distance*.45,far.point,0,region.jurisdictions[0].land_query): continue
		if _crosses_trunk(region,curve,trunk,target): continue
		if Topology.Route.significant_curve_radius(curve)<Topology.minimum_radius(link.road_class)-.005: continue
		var rest:=Topology.slice(link.points,station,link.length_km if sign_a>0 else 0.0)
		curve.append_array(rest.slice(1))
		if sign_a<0: curve.reverse()
		var packet:=Topology.geometry_packet(region,link,curve)
		if not packet.is_empty(): return packet
	return {}


static func _crosses_trunk(region,path:PackedVector2Array,trunk,join:Vector2) -> bool:
	for i in range(1,path.size()):
		var candidates:=Spatial.segment_candidates(region,path[i-1],path[i])
		for entry in range(0,candidates.size(),2):
			var link=region.road_links[candidates[entry]]
			if link!=trunk: continue
			var j:int=candidates[entry+1]
			var hit=Geometry2D.segment_intersects_segment(path[i-1],path[i],link.points[j-1],link.points[j])
			if hit!=null and hit.distance_to(join)>.025: return true
	return false


static func _move_fork(region,node_id:int,branch:Dictionary,trunk:Dictionary,interval:Dictionary,urban:Dictionary,changed:Dictionary) -> bool:
	var anchor:Dictionary={}
	var packet:Dictionary={}
	var sign_a:float=signf(branch.other_station-branch.station)
	var sign_b:float=signf(trunk.other_station-trunk.station)
	var along:float=absf(interval.cut-branch.station)
	var path:=Topology.slice(trunk.link.points,trunk.station,trunk.other_station)
	# A nearby side junction may leave too little room for a legal curve.
	# Back the new fork up rather than moving or dropping that access node.
	for setback in [0.0,.1,.25,.5,1.0,2.0,4.0,8.0]:
		if along-setback<maxf(.4,interval.contact_along): continue
		var cut:float=branch.station+sign_a*(along-setback)
		var near:=Topology.project(path,Topology.sample(branch.link.points,cut).point)
		anchor=Plans._anchor(region,trunk.link,trunk.station+sign_b*near.station)
		packet=_retarget_packet(region,branch,anchor.point,cut,trunk.link)
		if not packet.is_empty(): break
	if packet.is_empty(): return false
	var link=branch.link
	var original:=_slice_packet(link,0,link.length_km)
	var old_from:int=link.from_node_id
	var old_to:int=link.to_node_id
	var node_count:int=region.road_nodes.size()
	var target_joins:Array=trunk.link.junctions.duplicate(true)
	var joint:int=Topology.attachment_node(region,trunk.link,anchor.station)
	Topology.apply_geometry(link,packet)
	if branch.station<Topology.EPS: link.from_node_id=joint
	else: link.to_node_id=joint
	var remaining:Array=Topology.approaches(region)[node_id]
	var tolerance:float=.25 if remaining.any(func(arm):return arm.link.road_class==Roads.HIGHWAY) else 1.0
	if not urban.has(node_id) and remaining.size()==2 and Topology.join_error(remaining)>tolerance:
		if not Topology.repair_join(region,node_id,remaining):
			Topology.apply_geometry(link,original)
			link.from_node_id=old_from
			link.to_node_id=old_to
			trunk.link.junctions.assign(target_joins)
			region.road_nodes.resize(node_count)
			region.street_spatial_cache={}
			return false
		for arm in remaining: changed[arm.link.id]=true
	if trunk.link.road_class==Roads.HIGHWAY:
		region.road_nodes[joint].is_interchange=true
		region.road_nodes[joint].interchange_owner_jurisdiction_id=trunk.link.owner_jurisdiction_id
	changed[link.id]=true
	changed[trunk.link.id]=true
	region.road_geometry_revision+=1
	region.street_spatial_cache={}
	return true
