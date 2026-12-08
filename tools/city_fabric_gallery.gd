extends SceneTree
const Generator=preload("res://scripts/simulation/region_generator.gd")
const Network=preload("res://scripts/simulation/road_network_generator.gd")
const Map=preload("res://scripts/ui/region_map.gd")
var failure:=false
func _initialize() -> void: call_deferred("_run")
func _run() -> void:
	Engine.max_fps=120
	root.mode=Window.MODE_WINDOWED; root.always_on_top=true
	root.size=Vector2i(1600,1000); root.content_scale_size=root.size
	root.content_scale_mode=Window.CONTENT_SCALE_MODE_VIEWPORT
	root.grab_focus()
	DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
	var seed_value:=1730
	for argument in OS.get_cmdline_user_args():
		if argument.begins_with("seed="): seed_value=int(argument.trim_prefix("seed="))
	var region=Generator.generate_large_region(seed_value,256)
	if OS.get_cmdline_user_args().has("--regional"): Network.generate(region)
	else: Network._build_city_streets(region)
	if not region.generation_errors.is_empty(): push_error(str(region.generation_errors)); quit(1); return
	preload("res://scripts/simulation/road_land.gd").initialize(region)
	preload("res://scripts/simulation/building_inventory.gd").initialize(region)
	var map:=Map.new(); root.add_child(map); map.size=Vector2(1600,1000); map.set_region(region)
	await _capture(map,"bay_mainland")
	var center:Vector2=region.cities[0].center_km
	map.zoom=130.0/map._map_scale(); map.pan=-(center-map._world_center())*130
	await _capture(map,"mixed_starter_city")
	var found:=false
	for n in region.neighborhoods:
		if n.street_layout==null: continue
		for river in region.terrain.rivers:
			for i in range(1,river.points.size()):
				var point:=Geometry2D.get_closest_point_to_segment(n.street_layout.bounds.get_center(),river.points[i-1],river.points[i])
				if not n.street_layout.bounds.has_point(point): continue
				map.zoom=400.0/map._map_scale(); map.pan=-(point-map._world_center())*400
				await _capture(map,"waterfront_district")
				found=true; break
			if found: break
		if found: break
	if OS.get_cmdline_user_args().has("--navigation"): await _navigation(map,region)
	if OS.get_cmdline_user_args().has("--regional"):
		var ramp_found:=false
		for feature in map.chunk_renderer.source.features:
			if not str(feature.identity).begins_with("ramp:"): continue
			var node_id:int=int(str(feature.identity).split(":")[1])
			var point:Vector2=region.road_nodes[node_id].position_km
			map.zoom=2000.0/map._map_scale(); map.pan=-(point-map._world_center())*2000
			await _capture(map,"highway_interchange")
			ramp_found=true; break
		if not ramp_found: push_error("Regional gallery found no actual interchange ramps"); failure=true
	map.queue_free(); await process_frame
	quit(1 if failure else 0)
func _capture(map,label:String) -> void:
	root.grab_focus()
	map._sync_view()
	if not await _settle(map,60000):
		push_error("Gallery did not settle: "+label); failure=true
	await process_frame; await RenderingServer.frame_post_draw
	var path:="user://"+label+".png"
	root.get_texture().get_image().save_png(path)
	print(ProjectSettings.globalize_path(path))

func _settle(map,timeout:int) -> bool:
	var start:int=Time.get_ticks_msec()
	var tick:int=map.chunk_renderer.tick_id
	var layers:Dictionary={}
	var cold:bool=map.chunk_renderer.source.is_empty()
	var early_water:Dictionary={}
	# process_frame fires before nodes process the camera change. Wait until
	# it reaches the renderer before testing the previous view's settled state.
	while map.chunk_renderer.tick_id<tick+3: await process_frame
	while not map.chunk_renderer.is_settled() and Time.get_ticks_msec()-start<timeout:
		await process_frame
		var renderer=map.chunk_renderer
		if renderer.source.is_empty(): continue
		if renderer.source.get("base_only",false) and not renderer.snapshot.is_empty():
			for id in renderer.chunks:
				if id.begins_with("water:") and not renderer.chunks[id].nodes.is_empty():
					early_water[id]=renderer.chunks[id].nodes[0].get_instance_id()
		for layer in ["water","structures","roads","buildings"]:
			if layers.has(layer): continue
			var coverage:Dictionary=renderer._coverage(Vector3i.ZERO,layer)
			if coverage.complete and coverage.ids.any(func(id):return int(id.split(":")[1])==renderer.target_level):
				layers[layer]=Time.get_ticks_msec()-start
	print("Gallery visible layers ms=",layers)
	if cold:
		if early_water.is_empty(): push_error("Water waited for the full building snapshot"); failure=true
		for id in early_water:
			if not map.chunk_renderer.chunks.has(id) or map.chunk_renderer.chunks[id].nodes[0].get_instance_id()!=early_water[id]:
				push_error("Final snapshot rebuilt unchanged early river geometry"); failure=true
	print("Gallery settle ms=",Time.get_ticks_msec()-start)
	return map.chunk_renderer.is_settled()

func _navigation(map,region) -> void:
	var renderer=map.chunk_renderer
	root.size=Vector2i(2048,1100); root.content_scale_size=root.size; map.size=Vector2(root.size)
	for i in range(12):
		var city_id:int=region.starting_city_ids[i%4]
		var n=region.neighborhoods[region.cities[city_id].neighborhood_ids[0]]
		var point:Vector2=n.street_layout.bounds.get_center()
		var ppk:float=[800.0,3200.0,8000.0][i%3]
		map.zoom=ppk/map._map_scale(); map.pan=-(point-map._world_center())*ppk
		map._sync_view()
		var started:=Time.get_ticks_msec()
		var tick:int=renderer.tick_id
		while renderer.tick_id<tick+3: await process_frame
		while not _ready_visible(renderer,"roads") and Time.get_ticks_msec()-started<1500: await process_frame
		var by_layer:Dictionary={}
		for job in renderer.requests.values(): by_layer[job.layer]=int(by_layer.get(job.layer,0))+1
		var road_ms:int=Time.get_ticks_msec()-started
		var ready:bool=_ready_visible(renderer,"roads")
		print("Navigation city=%d ppk=%d roads=%d ms ready=%s cached_tiles=%d cache=%.1f MiB"%[city_id,ppk,road_ms,ready,renderer.chunks.size(),renderer.cache_bytes/1048576.0])
		if not ready:
			print("Stalled queue: epoch=",renderer.epoch," source=",renderer.source.get("epoch",-1)," workers=",renderer.workers," uploads=",renderer.uploads.size()," pending=",by_layer)
			push_error("Visible streets failed to refine within 1.5 seconds during navigation")
			failure=true
			return
		for frame in range(30): await process_frame

	await _capture(map,"street_navigation")
func _ready_visible(renderer,layer:String) -> bool:
	var width:float=renderer.source.bounds.size.x/pow(2.0,renderer.target_level)
	var first:=Vector2i((renderer.visible_world.position-renderer.source.bounds.position)/width)
	var last:=Vector2i((renderer.visible_world.end-renderer.source.bounds.position)/width)
	for y in range(first.y,last.y+1):
		for x in range(first.x,last.x+1):
			var key:=Vector3i(renderer.target_level,x,y)
			if not renderer.Geometry.tile_rect(renderer.source.bounds,key).intersects(renderer.visible_world): continue
			var id:String=renderer._chunk_id(key,layer)
			if not renderer.chunks.has(id) or not renderer.chunks[id].wanted or renderer.chunks[id].epoch!=renderer.epoch: return false
	return true
