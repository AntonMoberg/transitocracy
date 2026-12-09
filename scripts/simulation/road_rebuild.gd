extends RefCounted

const RegionSnapshot = preload("res://scripts/simulation/region_snapshot.gd")
const DevelopmentPlanner = preload("res://scripts/simulation/development_planner.gd")
const AccessibilityCalculator = preload("res://scripts/simulation/accessibility_calculator.gd")
const TripFlowCalculator = preload("res://scripts/simulation/trip_flow_calculator.gd")
const MultiScaleTraffic = preload("res://scripts/simulation/multiscale_traffic.gd")
const CalendarClock = preload("res://scripts/simulation/calendar_clock.gd")
const NeighborhoodDynamics = preload("res://scripts/simulation/neighborhood_dynamics.gd")
const FlowProfile = preload("res://scripts/simulation/flow_profile.gd")


static func build(source_region, previous_state, unix_seconds: int, changed_city_ids: Array[int] = [], previous_flow = null, new_district_only: bool = false, owned:bool=false, refresh_suggestions:bool=true, roads_unchanged:bool=false) -> Dictionary:
	var started: int = Time.get_ticks_usec()
	var stages_us: Dictionary = {}
	var region = source_region if owned else RegionSnapshot.copy_region(source_region)
	stages_us["copy"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	if refresh_suggestions: DevelopmentPlanner.refresh_candidates(region, changed_city_ids)
	preload("res://scripts/simulation/development_areas.gd").pending_road_plots(region) # for the map
	stages_us["candidates"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	var reuse_flow: bool = new_district_only and _can_reuse_empty_district_flow(region, previous_state, previous_flow, unix_seconds)
	if not reuse_flow and not roads_unchanged:
		region.city_od_candidates.clear()
		AccessibilityCalculator.recalculate(region)
	NeighborhoodDynamics.refresh_desirability(region)
	stages_us["accessibility"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	var flow
	if reuse_flow:
		if not region.is_large_scale:
			var old_count: int = region.travel_times.size()
			region.travel_times = TripFlowCalculator.extend_matrix(region.travel_times, region.neighborhoods.size(), 1000000.0)
			for i in range(old_count, region.neighborhoods.size()):
				region.travel_times[i][i] = region.neighborhoods[i].access_minutes * 2.0
		flow = TripFlowCalculator.extend_for_empty_districts(previous_flow, region)
	else:
		flow = TripFlowCalculator.build(region)
		TripFlowCalculator.populate_day(flow, region.generation_seed, unix_seconds, CalendarClock.is_weekend_unix(unix_seconds))
	stages_us["flow"] = Time.get_ticks_usec() - started
	started = Time.get_ticks_usec()
	var traffic_state = MultiScaleTraffic.new_day(region, flow, unix_seconds, previous_state, reuse_flow)
	stages_us["traffic"] = Time.get_ticks_usec() - started
	return {"region": region, "flow": flow, "traffic_state": traffic_state, "errors": region.validation_errors(), "stages_us": stages_us, "reused_flow": reuse_flow}

static func edit(source_region, previous_state, unix_seconds:int, previous_flow, request:Dictionary) -> Dictionary:
	# Copy and mutate on the worker. The UI keeps the old world until the
	# complete transaction (including traffic/access) can be published.
	var start:=Time.get_ticks_usec()
	var region=RegionSnapshot.copy_region(source_region)
	var copied:=Time.get_ticks_usec()-start
	start=Time.get_ticks_usec()
	var outcome:Dictionary
	var cities:Array[int]=[]
	var new_district:=false
	if request.kind=="parks":
		outcome=load("res://scripts/simulation/municipal_parks.gd").commit(region,request.preview)
	elif request.kind=="road_segments":
		outcome=_build_segments(region,request.segments,request.day_key)
	elif request.kind=="join_city":
		outcome=load("res://scripts/world/city_unlocks.gd").join(region,int(request.city_id))
		if outcome.get("ok",false): cities.append(int(request.city_id))
	elif request.kind=="explore":
		outcome=load("res://scripts/world/city_unlocks.gd").explore(region,int(request.city_id))
		if outcome.get("ok",false):
			cities.append(int(request.city_id))
			cities.append_array(outcome.discovered)
	elif request.kind=="approvals":
		var approved:=0
		var reason:=""
		new_district=true
		for key in request["keys"]:
			var id:int=int(region.development_candidate_keys.get(key,-1))
			if id<0: continue
			var trial:Dictionary=DevelopmentPlanner.set_approval(region,id,true)
			if trial.get("ok",false):
				approved+=1
				new_district=new_district and trial.get("new_neighborhood",false)
				var city:int=region.development_candidates[id].city_id
				if not cities.has(city): cities.append(city)
			else: reason=trial.get("reason","")
		outcome={"ok":approved>0,"reason":reason,"approved":approved}
	elif request.kind=="approval":
		var id: int = int(region.development_candidate_keys.get(request.key, -1)) if request.has("key") else int(request.candidate_id)
		outcome=DevelopmentPlanner.set_approval(region,id,request.approved,request.allocation,request.shares,request.density,request.get("prepared", {}))
		if outcome.get("ok",false): cities.append(int(region.development_candidates[id].city_id))
		new_district=outcome.get("new_neighborhood",false)
	else:
		var planner=preload("res://scripts/simulation/road_planner.gd")
		outcome=planner.demolish(region,request.preview.target_link_id) if request.preview.get("kind","")==planner.DEMOLISH else planner.commit(region,request.preview,request.day_key)
	if not outcome.get("ok",false): return {"edit_failed":true,"edit_outcome":outcome,"reason":outcome.get("reason","Edit failed."),"edit_kind":request.kind}
	var edit_us:=Time.get_ticks_usec()-start
	var is_approval: bool = request.kind in ["approval", "approvals"]
	var result:=build(region,previous_state,unix_seconds,cities,previous_flow,new_district,true,not is_approval and request.kind!="parks",request.kind=="parks")
	result.stages_us["copy"]=copied
	result.stages_us["edit"]=edit_us
	result["edit_kind"]=request.kind
	result["edit_outcome"]=outcome
	result.stages_us["used_preparation"] = int(outcome.get("stages_us", {}).get("prepared", 0))
	result["refresh_cities"]=cities if is_approval else []
	return result


static func _can_reuse_empty_district_flow(region, previous_state, previous_flow, unix_seconds: int) -> bool:
	if previous_state == null or previous_flow == null or previous_flow.is_compact != region.is_large_scale:
		return false
	if previous_flow.active_day_key != floori(float(unix_seconds) / 86400.0) or previous_flow.active_weekend != CalendarClock.is_weekend_unix(unix_seconds):
		return false
	var old_count: int = previous_flow.compact_origin_daily.get(FlowProfile.WORK, PackedFloat32Array()).size() if region.is_large_scale else previous_flow.daily_work_od.size()
	if old_count >= region.neighborhoods.size() or region.accessibility.size() != region.neighborhoods.size() or (region.is_large_scale and region.neighborhood_accessible.size() != region.neighborhoods.size()) or region.neighborhood_development_connected.size() != region.neighborhoods.size():
		return false
	if region.is_large_scale:
		for purpose in [FlowProfile.WORK, FlowProfile.COMMERCIAL, FlowProfile.SOCIAL]:
			if previous_flow.compact_origin_daily.get(purpose, PackedFloat32Array()).size() != old_count or previous_flow.compact_destination_daily.get(purpose, PackedFloat32Array()).size() != old_count:
				return false
	for neighborhood_id in range(old_count, region.neighborhoods.size()):
		var neighborhood = region.neighborhoods[neighborhood_id]
		if neighborhood.households != 0 or neighborhood.jobs != 0 or neighborhood.population != 0 or neighborhood.shopping_attraction != 0.0 or region.neighborhood_development_connected[neighborhood_id] != 0 or (region.is_large_scale and region.neighborhood_accessible[neighborhood_id] != 0):
			return false
	if previous_state.link_ids.size() != region.road_links.size() or (region.is_large_scale and region.city_travel_times.size() != region.cities.size()):
		return false
	for link_index in range(region.road_links.size()):
		if previous_state.link_ids[link_index] != region.road_links[link_index].id:
			return false
	return true


## Segments drawn with the road tool, in click order. Each joins the junction
## or road under its ends, including ends of segments queued just before it.
static func _build_segments(region,segments:Array,day_key:int) -> Dictionary:
	var planner=preload("res://scripts/simulation/road_planner.gd")
	var built:=0
	var cost:=0
	var failures:=[]
	for segment in segments:
		var from:int=_node_at(region,segment.start)
		var to:int=_node_at(region,segment.end)
		var preview:Dictionary=planner.link_preview(region,from,to,segment.road_class,segment.guides,day_key,segment.mode,segment.end,{},segment.start)
		var result:Dictionary=planner.commit(region,preview,day_key) if preview.get("ok",false) else preview
		if result.get("ok",false):
			built+=1
			cost+=int(preview.cost)
		else:
			failures.append({"segment":segment,"reason":result.get("reason","This road cannot be built here.")})
	var reason:String=failures[0].reason if not failures.is_empty() else ""
	return {"ok":built>0,"reason":reason,"built":built,"cost":cost,"failures":failures}


static func _node_at(region,point:Vector2) -> int:
	for node in region.road_nodes:
		if not node.is_urban_street and node.position_km.distance_to(point)<0.002: return node.id
	return -1
